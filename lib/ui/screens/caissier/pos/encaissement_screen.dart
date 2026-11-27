import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mombongo/models/client.dart';
import 'package:mombongo/models/devise_model.dart';
import 'package:mombongo/services/cart_service.dart';
import 'package:mombongo/services/app_currency_preference.dart';
import 'package:mombongo/services/service_locator.dart';
import 'package:mombongo/services/api_exception.dart';
import 'package:mombongo/models/moko_fee_estimate.dart';
import 'package:mombongo/ui/screens/caissier/pos/vente_validee_screen.dart';
import 'package:mombongo/ui/theme/pos_colors.dart';
import 'package:mombongo/ui/widgets/pos/client_picker_sheet.dart';
import 'package:mombongo/ui/widgets/pos/pos_cart_actions.dart';
import 'package:mombongo/ui/widgets/pos/pos_qty_stepper.dart';
import 'package:mombongo/utils/api_error_message.dart';
import 'package:mombongo/utils/google_fonts_compat.dart';
import 'package:mombongo/utils/invoice_receipt_helper.dart';
import 'package:mombongo/utils/pos_money.dart';
import 'package:provider/provider.dart';

/// Encaissement en un seul écran : lignes du panier, client, mode de
/// paiement, montant reçu, monnaie à rendre ou acompte.
///
/// Retourne `true` (via la page « Vente validée ») quand une vente a été
/// enregistrée, pour que le catalogue recharge les stocks.
class EncaissementScreen extends StatefulWidget {
  const EncaissementScreen({super.key, this.onGoHome});

  /// Retour à l'onglet Accueil depuis l'écran « Vente validée ».
  final VoidCallback? onGoHome;

  @override
  State<EncaissementScreen> createState() => _EncaissementScreenState();
}

class _EncaissementScreenState extends State<EncaissementScreen> {
  /// Modes de paiement : valeurs envoyées à l'API (inchangées) + libellés.
  static const List<(String, String)> _paymentMethods = [
    ('Espèces', 'Espèces'),
    ('Mobile Money', 'Mobile'),
    ('Carte Bancaire', 'Carte'),
    ('Chèque', 'Chèque'),
  ];

  static const int _typeTransactionAcompte = 1;
  static const int _typeTransactionComplet = 3;

  final TextEditingController _receivedController = TextEditingController();
  final TextEditingController _payerPhoneController = TextEditingController();
  late final String _invoiceNumber;
  late PosPaymentMoney _paymentMoney;
  late final PosPaymentMoney _catalogMoney;
  double? _cdfRate;
  bool _loadingRate = false;
  int _estimateRequest = 0;

  Client? _client;
  bool _pickingClient = false;
  final Set<String> _operatorsWithoutAccount = {};
  String _method = 'Espèces';
  String _mokoOperator = 'mpesa';
  MokoFeeEstimate? _mokoEstimate;
  bool _estimatingMokoFees = false;
  String? _mokoEstimateError;
  bool _waitingMokoConfirmation = false;

  /// true tant que le montant reçu suit automatiquement le total.
  bool _exactAmount = true;
  bool _processing = false;

  @override
  void initState() {
    super.initState();
    _invoiceNumber = _generateInvoiceNumber();
    _cdfRate = PosPaymentMoney.cachedCdfRate;
    final preferred = AppCurrencyPreference.readCode(locator.databaseService);
    _catalogMoney = PosPaymentMoney(preferred, PosMoney.rate);
    _paymentMoney = _catalogMoney;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncExactAmount());
  }

  Future<double?> _loadCdfRate() async {
    double? findRate(List<Devise> devises) {
      for (final code in ['CDF', 'FC', 'USD']) {
        for (final devise in devises) {
          if (devise.code.trim().toUpperCase() != code) continue;
          final rate = PosPaymentMoney.parseCdfRate(devise.tauxActuel);
          if (rate != null) return rate;
        }
      }
      return null;
    }

    final user = locator.authRepository.currentUser;
    final idSite = int.tryParse(user?.idSite ?? '') ?? 0;
    if (idSite > 0) {
      final site = await locator.apiService.getDevisesBySite(idSite);
      final rate = findRate(site.devises);
      if (rate != null) return rate;
    }
    final idSociete = int.tryParse(user?.idSociete ?? '') ?? 0;
    if (idSociete <= 0) return null;
    return findRate(
      await locator.apiService.getDevisesBySociete(idSociete, true),
    );
  }

  @override
  void dispose() {
    _receivedController.dispose();
    _payerPhoneController.dispose();
    super.dispose();
  }

  String _generateInvoiceNumber() {
    final now = DateTime.now();
    final date =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final random = Random().nextInt(9000) + 1000;
    return 'FAC-$date-${now.microsecondsSinceEpoch}-$random';
  }

  CartService get _cart => context.read<CartService>();

  double get _totalDisplay => _paymentMoney.toDisplay(_cart.total);

  double get _receivedDisplay {
    final amount = PosMoney.parseDisplay(_receivedController.text);
    return amount != null && amount.isFinite ? _paymentMoney.round(amount) : 0;
  }

  /// Recale le montant reçu sur le total (montant exact).
  void _syncExactAmount() {
    if (!mounted || !_exactAmount) return;
    final text = _paymentMoney.inputText(_totalDisplay);
    if (_receivedController.text != text) {
      _receivedController.text = text;
    }
    setState(() {});
  }

  void _setReceived(double display, {bool exact = false}) {
    setState(() {
      _exactAmount = exact;
      _receivedController.text = _paymentMoney.inputText(display);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshMokoEstimateFromReceived();
    });
  }

  void _changeQuantity(CartItem item, int delta) {
    PosCartActions.change(context, _cart, item.article, delta);
    if (_cart.isEmpty) {
      Navigator.of(context).pop(false);
      return;
    }
    // Le montant exact suit le nouveau total après la mise à jour du panier.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncExactAmount());
  }

  Future<void> _pickClient() async {
    if (_pickingClient || _processing) return;
    setState(() => _pickingClient = true);
    try {
      final pick = await showClientPickerSheet(
        context,
        current: _client,
        requireClient: _receivedDisplay < _totalDisplay,
      );
      if (pick == null || !mounted) return;
      setState(() {
        final payer = _payerPhoneController.text.trim();
        final previousPhone = _client?.telephone ?? '';
        if (payer.isEmpty ||
            _normalizeMokoPhone(payer) == _normalizeMokoPhone(previousPhone)) {
          _payerPhoneController.text = pick.client?.telephone ?? '';
        }
        _client = pick.client;
      });
    } finally {
      if (mounted) setState(() => _pickingClient = false);
    }
  }

  bool get _isMokoMobile => _method == 'Mobile Money';
  bool get _isMokoCard => _method == 'Carte Bancaire';
  bool get _isElectronic => _isMokoMobile || _isMokoCard;

  String _normalizeMokoPhone(String value) {
    var digits = value.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.startsWith('00')) {
      digits = digits.substring(2);
    }
    if (digits.startsWith('0')) {
      digits = '243${digits.substring(1)}';
    } else if (!digits.startsWith('243') && digits.length == 9) {
      digits = '243$digits';
    }
    return digits;
  }

  String? _validateMokoPhone(String phone) {
    if (phone.length < 10) {
      return 'Le numéro du payeur est incomplet.';
    }
    if (!phone.startsWith('243')) {
      return 'Utilisez un numéro congolais au format 243XXXXXXXXX.';
    }
    return null;
  }

  Future<MokoFeeEstimate?> _estimateMokoFees(double amount) async {
    if (!_isMokoMobile && !_isMokoCard) return null;

    final request = ++_estimateRequest;
    final method = _isMokoCard ? 'card' : _mokoOperator;
    final currency = _paymentMoney.code;
    setState(() {
      _mokoEstimate = null;
      _estimatingMokoFees = amount > 0;
      _mokoEstimateError = null;
    });
    if (amount <= 0) return null;

    try {
      final estimate = await locator.apiService.estimerFraisMoko(
        amount: amount,
        method: method,
        currency: currency,
      );
      if (!mounted || request != _estimateRequest) return null;
      if (estimate.devise.isNotEmpty &&
          estimate.devise.toUpperCase() != currency) {
        throw const FormatException(
          'Devise inattendue dans l’estimation des frais.',
        );
      }
      setState(() {
        _mokoEstimate = estimate;
        _estimatingMokoFees = false;
      });
      return estimate;
    } catch (e) {
      if (!mounted || request != _estimateRequest) return null;
      setState(() {
        _mokoEstimate = null;
        _estimatingMokoFees = false;
        _mokoEstimateError = apiErrorUserMessage(e);
      });
      return null;
    }
  }

  void _refreshMokoEstimateFromReceived() {
    if (_isElectronic && !_processing) {
      _estimateMokoFees(min(_receivedDisplay, _totalDisplay));
    }
  }

  Future<void> _changePaymentCurrency(String code) async {
    if (_processing || _loadingRate || code == _paymentMoney.code) return;
    if (_cdfRate == null) {
      setState(() => _loadingRate = true);
      try {
        _cdfRate = await _loadCdfRate();
      } finally {
        if (mounted) setState(() => _loadingRate = false);
      }
      if (!mounted || _processing) return;
      if (_cdfRate == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Taux USD/CDF indisponible. Vérifiez le taux du site, puis réessayez.',
            ),
          ),
        );
        return;
      }
    }
    final receivedBase = _paymentMoney.toBase(_receivedDisplay);
    final target = _catalogMoney.convertTo(code, _cdfRate!);
    if (_cart.total > 0 && target.toDisplay(_cart.total) == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Le total est trop faible dans cette devise.'),
        ),
      );
      return;
    }
    _paymentMoney = target;
    _setReceived(
      _exactAmount ? _totalDisplay : _paymentMoney.toDisplay(receivedBase),
      exact: _exactAmount,
    );
  }

  void _changePaymentMethod(String method) {
    setState(() => _method = method);
    final clientPhone = _client?.telephone;
    if (method == 'Mobile Money' &&
        _payerPhoneController.text.isEmpty &&
        clientPhone != null &&
        clientPhone.isNotEmpty) {
      _payerPhoneController.text = clientPhone;
    }
    if (method == 'Carte Bancaire') {
      _mokoEstimate = null;
      _mokoEstimateError = null;
    }
    _refreshMokoEstimateFromReceived();
  }

  Future<void> _confirmClearCart() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Vider le panier ?'),
        content: const Text('Tous les articles seront retirés de la vente.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: PosColors.terracotta),
            child: const Text('Vider'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      _cart.clear();
      Navigator.of(context).pop(false);
    }
  }

  Future<void> _validate() async {
    if (_processing || _pickingClient) return;
    final cart = _cart;
    if (cart.isEmpty) {
      Navigator.of(context).pop(false);
      return;
    }

    final totalBase = cart.total;
    final totalDisplay = _paymentMoney.toDisplay(totalBase);
    final receivedDisplay = _receivedDisplay;
    final isPartial = receivedDisplay < totalDisplay;

    if (isPartial && _client == null) {
      await _pickClient();
      return;
    }

    if (_isMokoCard) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Le paiement par carte reste à valider en sandbox avant activation.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (_isMokoMobile && _payerPhoneController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Veuillez saisir le numéro du payeur Mobile Money.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_isMokoMobile) {
      final normalizedPhone = _normalizeMokoPhone(_payerPhoneController.text);
      final phoneError = _validateMokoPhone(normalizedPhone);
      if (phoneError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(phoneError), backgroundColor: Colors.red),
        );
        return;
      }
      _payerPhoneController.text = normalizedPhone;
    }

    final paidDisplay = min(receivedDisplay, totalDisplay);
    final paidBase = isPartial ? _paymentMoney.toBase(paidDisplay) : totalBase;
    final changeDisplay = isPartial || _isElectronic
        ? 0.0
        : receivedDisplay - totalDisplay;

    setState(() => _processing = true);
    try {
      await collectOptionalServiceDescriptions(context, cart);
      if (!mounted) return;

      if (_isMokoMobile) {
        final estimate = await _estimateMokoFees(paidDisplay);
        if (!mounted) return;
        if (estimate == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _mokoEstimateError ?? 'Impossible d’estimer les frais Moko.',
              ),
              backgroundColor: Colors.red,
            ),
          );
          return;
        }
        setState(() => _waitingMokoConfirmation = true);
      }
      final accountingRate = _isElectronic ? _paymentMoney.rate : 1.0;
      final user = locator.authRepository.currentUser;
      final addressParts = user?.adresseSite.split(',') ?? [];
      String part(int i) =>
          addressParts.length > i ? addressParts[i].trim() : 'Inconnue';
      final client = _client;
      final payerPhone = _isMokoMobile
          ? _normalizeMokoPhone(_payerPhoneController.text)
          : (client?.telephone ?? '');

      final saleData = <String, dynamic>{
        if (client != null) 'idClient': client.id,
        'nom': client?.nom ?? 'Client',
        'prenom': client?.prenom ?? 'Anonyme',
        'genre': client?.genre ?? 'M',
        'email': client?.email ?? '',
        'telephone': payerPhone,
        'dateNaissance':
            client?.dateNaissance?.toIso8601String() ??
            DateTime.now()
                .subtract(const Duration(days: 365 * 25))
                .toIso8601String(),
        'idSite': int.tryParse(user?.idSite ?? '1') ?? 1,
        'pieceIdentite': client?.pieceIdentite ?? '',
        'province': part(0),
        'ville': part(1),
        'commune': part(2),
        'quartier': '',
        'avenue': '',
        'numero': '',
        'idUtilisateur': int.tryParse(user?.idUtilisateur ?? '1') ?? 1,
        'dateCommande': DateTime.now().toIso8601String(),
        'statutCommande': isPartial ? 'EN ATTENTE' : 'VALIDEE',
        'datePaiement': DateTime.now().toIso8601String(),
        'modePaiement': _method,
        if (_isElectronic) 'method': _isMokoCard ? 'card' : _mokoOperator,
        if (_isElectronic) 'devisePaiement': _paymentMoney.code,
        'montant': _isElectronic ? paidDisplay : paidBase,
        'referencePaiement': _invoiceNumber,
        'statutPaiement': isPartial ? 'PARTIEL' : 'COMPLETED',
        'libellePaiement': isPartial
            ? 'Acompte pour la facture $_invoiceNumber'
            : 'Paiement pour la facture $_invoiceNumber',
        'typeTransaction': isPartial
            ? _typeTransactionAcompte
            : _typeTransactionComplet,
        'catalogueId': 0,
        'lignesCommandes': cart.items
            .map(
              (item) => {
                'idStock': item.article.idStock,
                'quantite': item.quantity,
                'prixUnitaire':
                    item.unitPrice *
                    accountingRate /
                    (1 + item.article.tva / 100),
                'tva': item.article.tva,
                'remise': item.totalDiscount * accountingRate,
              },
            )
            .toList(),
      };

      if (kDebugMode) {
        debugPrint('Encaissement : ${jsonEncode(saleData['lignesCommandes'])}');
      }

      final result = await locator.venteRepository.enregistrerVente(
        saleData,
        accountingRate: accountingRate,
      );
      locator.syncService.refreshPending();

      // Copie des lignes pour le reçu, puis panier vidé.
      final items = snapshotCartItemsForReceipt(cart);
      cart.clearAfterPayment();
      if (!mounted) return;

      HapticFeedback.mediumImpact();
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => VenteValideeScreen(
            items: items,
            client: client,
            saleResponse: result.response,
            reference: result.reference.isNotEmpty
                ? result.reference
                : _invoiceNumber,
            isOffline: result.isOffline,
            paymentConfirmationUnavailable:
                result.paymentConfirmationUnavailable,
            paymentMethod: _method,
            paymentMoney: _paymentMoney,
            totalBase: totalBase,
            paidBase: paidBase,
            receivedDisplay: _isElectronic ? paidDisplay : receivedDisplay,
            changeDisplay: changeDisplay,
            isPartial: isPartial,
            onGoHome: widget.onGoHome,
          ),
        ),
        result: true,
      );
    } catch (e) {
      debugPrint('Encaissement : échec de la vente ($e)');
      if (!mounted) return;
      if (_isMokoMobile && isPaymentAccountUnavailable(e)) {
        setState(() => _operatorsWithoutAccount.add(_mokoOperator));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Opérateur indisponible pour ce site.')),
        );
        return;
      }
      final isUnverifiedMokoPayment =
          _isMokoMobile &&
          e is ApiException &&
          (e.statusCode == 408 || e.statusCode == 502);
      final baseMessage = isUnverifiedMokoPayment
          ? 'Confirmation impossible : le résultat du débit n’est pas disponible. '
                'Ne renvoyez pas ce ticket.'
          : _isElectronic && isOfflineOrNetworkError(e)
          ? 'La connexion a échoué et le résultat de l’envoi est inconnu. '
                'Ne renvoyez pas ce ticket avant contrôle.'
          : apiErrorUserMessage(e);
      final errorDetails = e is ApiException ? e.details : null;
      final payInReference = errorDetails == null
          ? null
          : errorDetails['referencePayIn']?.toString();
      final message = [
        baseMessage,
        'Ticket: $_invoiceNumber',
        if (payInReference != null && payInReference.isNotEmpty)
          'PayIn: $payInReference',
      ].join('\n');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) {
        setState(() {
          _processing = false;
          _waitingMokoConfirmation = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = context.watch<CartService>();
    final totalDisplay = _paymentMoney.toDisplay(cart.total);
    final received = _receivedDisplay;
    final isPartial = received < totalDisplay;
    final change = received - totalDisplay;

    return PopScope(
      canPop: !_processing,
      child: Scaffold(
        backgroundColor: PosColors.background,
        appBar: AppBar(
          backgroundColor: PosColors.surface,
          foregroundColor: PosColors.ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleSpacing: 0,
          title: Text(
            'Encaissement',
            style: GoogleFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: PosColors.ink,
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'Vider le panier',
              onPressed: _processing ? null : _confirmClearCart,
              icon: const Icon(Icons.delete_outline),
            ),
            const SizedBox(width: 4),
          ],
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(height: 1, color: PosColors.line),
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: [
            _ClientTile(
              client: _client,
              requiredForDeposit: isPartial,
              onTap: _processing ? null : _pickClient,
            ),
            const SizedBox(height: 12),
            _buildLines(cart),
            const SizedBox(height: 14),
            _buildTotals(cart),
            const SizedBox(height: 16),
            _sectionTitle('Mode de paiement'),
            const SizedBox(height: 8),
            _buildMethods(),
            const SizedBox(height: 12),
            _sectionTitle('Devise de paiement'),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: AppCurrencyPreference.usdCode,
                  label: Text('USD'),
                ),
                ButtonSegment(
                  value: AppCurrencyPreference.cdfCode,
                  label: Text('CDF (FC)'),
                ),
              ],
              selected: {_paymentMoney.code},
              onSelectionChanged: _processing || _loadingRate
                  ? null
                  : (selection) => _changePaymentCurrency(selection.single),
            ),
            if (_loadingRate) const LinearProgressIndicator(),
            const SizedBox(height: 16),
            if (_isElectronic) ...[
              _buildMokoDetails(),
              const SizedBox(height: 16),
            ],
            _buildReceived(totalDisplay, isPartial, change),
          ],
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Container(
            decoration: const BoxDecoration(
              color: PosColors.surface,
              border: Border(top: BorderSide(color: PosColors.line)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: SizedBox(
              height: 56,
              child: ElevatedButton(
                onPressed: _processing || _pickingClient || cart.isEmpty
                    ? null
                    : _validate,
                style: ElevatedButton.styleFrom(
                  backgroundColor: isPartial
                      ? PosColors.terracotta
                      : PosColors.green,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: PosColors.line,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: _processing
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: Colors.white,
                            ),
                          ),
                          if (_waitingMokoConfirmation) ...[
                            const SizedBox(width: 10),
                            Text(
                              'En attente de confirmation...',
                              style: GoogleFonts.poppins(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      )
                    : Text(
                        isPartial && _client == null
                            ? 'Choisir le client de l’acompte'
                            : isPartial
                            ? 'Valider l\'acompte · ${_paymentMoney.formatDisplay(received)}'
                            : 'Valider la vente · ${_paymentMoney.format(cart.total)}',
                        style: GoogleFonts.poppins(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Text(
    text,
    style: GoogleFonts.poppins(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: PosColors.ink,
    ),
  );

  Widget _buildLines(CartService cart) {
    final items = cart.items;
    return Container(
      decoration: BoxDecoration(
        color: PosColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: PosColors.line),
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                border: i == items.length - 1
                    ? null
                    : const Border(
                        bottom: BorderSide(color: PosColors.lineSoft),
                      ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          items[i].article.libelle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.poppins(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: PosColors.ink,
                          ),
                        ),
                        Text(
                          items[i].isService
                              ? '${_paymentMoney.format(items[i].unitPrice)} · service'
                              : '${_paymentMoney.format(items[i].unitPrice)} / unité',
                          style: GoogleFonts.poppins(
                            fontSize: 12,
                            color: PosColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  PosQtyStepper(
                    quantity: items[i].quantity,
                    onMinus: _processing
                        ? null
                        : () => _changeQuantity(items[i], -1),
                    onPlus: _processing
                        ? null
                        : () => _changeQuantity(items[i], 1),
                  ),
                  SizedBox(
                    width: 84,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _paymentMoney.format(items[i].totalPrice),
                          style: GoogleFonts.poppins(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: PosColors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTotals(CartService cart) {
    final muted = GoogleFonts.poppins(fontSize: 13, color: PosColors.muted);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${cart.totalQuantity} ${cart.totalQuantity > 1 ? 'articles' : 'article'}',
                style: muted,
              ),
              Text(
                '${cart.itemCount} ${cart.itemCount > 1 ? 'lignes' : 'ligne'}',
                style: muted,
              ),
            ],
          ),
          if (cart.totalDiscount > 0) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Sous-total', style: muted),
                Text(_paymentMoney.format(cart.subtotal), style: muted),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Remise', style: muted),
                Text(
                  '-${_paymentMoney.format(cart.totalDiscount)}',
                  style: muted,
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                'Total à payer',
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: PosColors.ink,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _paymentMoney.format(cart.total),
                      style: GoogleFonts.poppins(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: PosColors.ink,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMethods() {
    return Row(
      children: [
        for (var i = 0; i < _paymentMethods.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: _ChoiceButton(
              label: _paymentMethods[i].$2,
              selected: _method == _paymentMethods[i].$1,
              onTap: _processing
                  ? null
                  : () => _changePaymentMethod(_paymentMethods[i].$1),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildMokoDetails() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PosColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: PosColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle(
            _isMokoCard ? 'Paiement par carte' : 'Paiement Mobile Money',
          ),
          const SizedBox(height: 8),
          if (_isMokoMobile) ...[
            DropdownButtonFormField<String>(
              initialValue: _mokoOperator,
              decoration: const InputDecoration(
                labelText: 'Opérateur',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'mpesa', child: Text('M-Pesa')),
                DropdownMenuItem(value: 'orange', child: Text('Orange Money')),
                DropdownMenuItem(value: 'airtel', child: Text('Airtel Money')),
                DropdownMenuItem(
                  value: 'africell',
                  child: Text('Africell Money'),
                ),
              ],
              onChanged: _processing
                  ? null
                  : (value) {
                      if (value == null) return;
                      setState(() => _mokoOperator = value);
                      _refreshMokoEstimateFromReceived();
                    },
            ),
            if (_operatorsWithoutAccount.contains(_mokoOperator)) ...[
              const SizedBox(height: 10),
              Semantics(
                liveRegion: true,
                child: Text(
                  'Aucun compte actif pour cet opérateur sur ce site. '
                  'Choisissez un autre opérateur, passez aux espèces ou '
                  'demandez à un administrateur d’activer le compte.',
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    color: PosColors.terracotta,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _payerPhoneController,
              enabled: !_processing,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Téléphone du payeur',
                hintText: '243000000000',
                border: OutlineInputBorder(),
              ),
            ),
          ] else
            const Text(
              'La saisie et l’authentification bancaire restent à valider en sandbox.',
            ),
          const SizedBox(height: 12),
          if (_estimatingMokoFees)
            const LinearProgressIndicator()
          else if (_mokoEstimateError != null)
            Text(
              _mokoEstimateError!,
              style: GoogleFonts.poppins(fontSize: 12, color: Colors.red),
            )
          else if (_mokoEstimate != null)
            _buildFeeEstimate(_mokoEstimate!),
        ],
      ),
    );
  }

  Widget _buildFeeEstimate(MokoFeeEstimate estimate) {
    Widget row(String label, double amount) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.poppins(fontSize: 12, color: PosColors.muted),
            ),
          ),
          Text(
            _paymentMoney.formatDisplay(amount),
            style: GoogleFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: PosColors.ink,
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: PosColors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          row('Montant net', estimate.montantNet),
          row('Frais collecte', estimate.fraisCollecte),
          row('Frais décaissement', estimate.fraisDecaissement),
          row('TVA incluse', estimate.fraisTva),
          const Divider(height: 10),
          row('Total à payer', estimate.montantCollecte),
        ],
      ),
    );
  }

  Widget _buildReceived(double totalDisplay, bool isPartial, double change) {
    final quick = _isElectronic
        ? const <double>[]
        : _paymentMoney.quickAmounts(totalDisplay);
    final reste = totalDisplay - _receivedDisplay;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PosColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: PosColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle('Montant reçu'),
          const SizedBox(height: 6),
          TextField(
            controller: _receivedController,
            enabled: !_processing,
            keyboardType: TextInputType.numberWithOptions(
              decimal: _paymentMoney.decimals > 0,
            ),
            onChanged: (_) {
              setState(() => _exactAmount = false);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _refreshMokoEstimateFromReceived();
              });
            },
            style: GoogleFonts.poppins(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: PosColors.ink,
            ),
            decoration: InputDecoration(
              suffixText: _paymentMoney.code,
              filled: true,
              fillColor: PosColors.background,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: PosColors.line),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: PosColors.line),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _QuickChip(
                label: 'Montant exact',
                selected: _exactAmount,
                onTap: _processing
                    ? null
                    : () => _setReceived(totalDisplay, exact: true),
              ),
              for (final amount in quick)
                _QuickChip(
                  label: _paymentMoney.formatDisplay(amount),
                  selected: !_exactAmount && _receivedDisplay == amount,
                  onTap: _processing ? null : () => _setReceived(amount),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (isPartial)
            _InfoBand(
              background: PosColors.terracottaSoft,
              foreground: PosColors.terracotta,
              label: _client == null
                  ? 'Acompte · client requis'
                  : 'Acompte · reste dû',
              value: _paymentMoney.formatDisplay(reste),
            )
          else if (!_isElectronic)
            _InfoBand(
              background: PosColors.greenSoft,
              foreground: PosColors.green,
              label: 'Monnaie à rendre',
              value: _paymentMoney.formatDisplay(change),
            ),
        ],
      ),
    );
  }
}

class _ClientTile extends StatelessWidget {
  const _ClientTile({
    required this.client,
    required this.requiredForDeposit,
    required this.onTap,
  });

  final Client? client;
  final bool requiredForDeposit;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final name = client == null
        ? requiredForDeposit
              ? 'Client requis pour l’acompte'
              : 'Client comptoir'
        : '${client!.prenom} ${client!.nom}'.trim();
    final phone = client?.telephone ?? '';

    return Material(
      color: PosColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: PosColors.line),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: client == null
                    ? PosColors.background
                    : PosColors.greenSoft,
                foregroundColor: client == null
                    ? PosColors.muted
                    : PosColors.green,
                child: Icon(
                  client == null
                      ? Icons.storefront_outlined
                      : Icons.person_outline,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: GoogleFonts.poppins(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: PosColors.ink,
                      ),
                    ),
                    if (phone.isNotEmpty)
                      Text(
                        phone,
                        style: GoogleFonts.poppins(
                          fontSize: 12,
                          color: PosColors.muted,
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                client == null ? 'Choisir' : 'Changer',
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: PosColors.green,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChoiceButton extends StatelessWidget {
  const _ChoiceButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? PosColors.greenSoft : PosColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? PosColors.green : PosColors.line,
              width: selected ? 2 : 1,
            ),
          ),
          child: Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? PosColors.green : PosColors.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickChip extends StatelessWidget {
  const _QuickChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? PosColors.ink : PosColors.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? PosColors.ink : PosColors.line),
        ),
        child: Text(
          label,
          style: GoogleFonts.poppins(
            fontSize: 12,
            color: selected ? Colors.white : PosColors.ink,
          ),
        ),
      ),
    );
  }
}

class _InfoBand extends StatelessWidget {
  const _InfoBand({
    required this.background,
    required this.foreground,
    required this.label,
    required this.value,
  });

  final Color background;
  final Color foreground;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.poppins(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: foreground,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: GoogleFonts.poppins(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: foreground,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

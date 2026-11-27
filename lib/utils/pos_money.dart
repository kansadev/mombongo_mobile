import 'package:mombongo/services/app_currency_preference.dart';
import 'package:mombongo/services/service_locator.dart';
import 'package:intl/intl.dart';

/// Devise et taux retenus pour un ticket, de la saisie au reçu.
class PosPaymentMoney {
  const PosPaymentMoney(this.code, this.rate);

  final String code;
  final double rate;

  static double? get cachedCdfRate {
    final exchange = locator.tauxService.getTauxActuel();
    return parseCdfRate(exchange.tauxActuel);
  }

  static double? parseCdfRate(String value) {
    final rate = double.tryParse(
      value.replaceAll(RegExp(r'[\s\u00a0\u202f]'), '').replaceAll(',', '.'),
    );
    return rate != null && rate.isFinite && rate > 1 ? rate : null;
  }

  /// Conserve le montant du catalogue comme point de départ de la conversion.
  PosPaymentMoney convertTo(String target, double usdToCdfRate) {
    if (target == code) return this;
    final conversion = isUsd ? usdToCdfRate : 1 / usdToCdfRate;
    return PosPaymentMoney(target, rate * conversion);
  }

  bool get isUsd => code == AppCurrencyPreference.usdCode;
  int get decimals => isUsd ? 2 : 0;

  double round(double amount) => double.parse(amount.toStringAsFixed(decimals));
  double toDisplay(double base) => round(base * rate);
  double toBase(double display) => display / rate;
  String inputText(double amount) => amount.toStringAsFixed(decimals);
  String format(double base) => formatDisplay(toDisplay(base));

  String formatDisplay(double amount) {
    final number = NumberFormat(
      isUsd ? '#,##0.00' : '#,##0',
      'en_US',
    ).format(amount).replaceAll(',', '\u00a0');
    return '$number $code';
  }

  List<double> quickAmounts(double total) =>
      PosMoney.quickAmounts(total, useUsd: isUsd);
}

/// Conversion entre la devise de base des prix (celle de l'API) et la devise
/// affichée au caissier (préférence CDF / USD).
///
/// Les montants du panier et ceux envoyés à l'API sont en devise de base.
/// [AppCurrencyPreference.formatCurrency] les convertit en FC (× taux) pour
/// l'affichage : la saisie du caissier suit la même règle en sens inverse,
/// pour qu'il tape exactement ce qu'il voit à l'écran.
class PosMoney {
  PosMoney._();

  static bool get isUsd =>
      AppCurrencyPreference.readCode(locator.databaseService) ==
      AppCurrencyPreference.usdCode;

  /// Taux appliqué à l'affichage (1 en USD).
  static double get rate => isUsd ? 1.0 : AppCurrencyPreference.getTauxActuel();

  /// Décimales significatives dans la devise affichée.
  static int get decimals => isUsd ? 2 : 0;

  /// Montant de base → montant affiché (arrondi comme à l'écran).
  static double toDisplay(double base) => _round(base * rate);

  /// Montant saisi (devise affichée) → montant de base.
  static double toBase(double display) => display / rate;

  /// Formatage standard d'un montant de base (ex. « 44 800fc »).
  static String format(double base) =>
      AppCurrencyPreference.formatCurrency(base);

  /// Formatage d'un montant déjà exprimé dans la devise affichée.
  static String formatDisplay(double display) => format(toBase(display));

  /// Lit un montant tapé par le caissier (« 50 000 », « 12,50 »…).
  static double? parseDisplay(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'[\s  ]'), '')
        .replaceAll(',', '.')
        .replaceAll(RegExp(r'[^0-9.]'), '');
    if (cleaned.isEmpty) return null;
    return double.tryParse(cleaned);
  }

  /// Texte à placer dans le champ de saisie pour un montant affiché.
  static String inputText(double display) => display.toStringAsFixed(decimals);

  /// Montants ronds proposés en raccourci, supérieurs au total affiché.
  static List<double> quickAmounts(
    double totalDisplay, {
    int count = 2,
    bool? useUsd,
  }) {
    final steps = (useUsd ?? isUsd)
        ? const [1.0, 5.0, 10.0, 20.0, 50.0, 100.0]
        : const [1000.0, 5000.0, 10000.0, 20000.0, 50000.0, 100000.0];
    final result = <double>[];
    for (final step in steps) {
      final rounded = (totalDisplay / step).ceil() * step;
      if (rounded > totalDisplay && !result.contains(rounded)) {
        result.add(rounded);
      }
      if (result.length == count) break;
    }
    return result;
  }

  static double _round(double value) {
    final factor = decimals == 2 ? 100 : 1;
    return (value * factor).roundToDouble() / factor;
  }
}

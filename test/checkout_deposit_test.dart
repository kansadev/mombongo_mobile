import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mombongo/models/client.dart';
import 'package:mombongo/services/api_exception.dart';
import 'package:mombongo/ui/screens/caissier/create_client_screen.dart';
import 'package:mombongo/ui/widgets/pos/client_picker_sheet.dart';
import 'package:mombongo/utils/api_error_message.dart';

void main() {
  test(
    'Distingue un compte de paiement absent d’une confirmation indisponible',
    () {
      final unavailable = ApiException(
        'Aucun compte de paiement ACTIF trouvé pour le site 123 (méthode mpesa).',
        400,
      );

      expect(isPaymentAccountUnavailable(unavailable), isTrue);
      expect(apiErrorUserMessage(unavailable), contains('un administrateur'));
      expect(
        isPaymentAccountUnavailable(ApiException('Confirmation inconnue', 408)),
        isFalse,
      );
    },
  );

  testWidgets('Un acompte exige un client et récupère le client créé', (
    tester,
  ) async {
    ClientPick? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showClientPickerSheet(
                  context,
                  requireClient: true,
                );
              },
              child: const Text('Ouvrir'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Ouvrir'));
    await tester.pumpAndSettle();
    expect(find.text('Client de l’acompte'), findsOneWidget);
    expect(find.text('Client comptoir'), findsNothing);

    await tester.tap(find.text('Créer un client'));
    await tester.pumpAndSettle();
    expect(find.text('Rechercher un client existant'), findsNothing);

    final client = Client(
      id: 42,
      nom: 'Test',
      prenom: 'Client',
      statut: true,
      dateCreation: DateTime(2026),
    );
    final formContext = tester.element(find.byType(CreateClientScreen));
    Navigator.of(formContext).pop(client);
    await tester.pumpAndSettle();

    expect(result?.client, same(client));
  });
}

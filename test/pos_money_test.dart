import 'package:flutter_test/flutter_test.dart';
import 'package:mombongo/utils/pos_money.dart';

void main() {
  test('Le prix affiché en FC sert de base au changement de devise', () {
    const catalogue = PosPaymentMoney('CDF', 1);
    final usd = catalogue.convertTo('USD', 2500);

    expect(catalogue.toDisplay(5000), 5000);
    expect(usd.toDisplay(5000), 2);
    expect(usd.toBase(2), 5000);
    expect(catalogue.convertTo('CDF', 2500).toDisplay(5000), 5000);
  });

  test('Un prix déjà converti en FC retrouve son montant USD', () {
    const catalogue = PosPaymentMoney('CDF', 2500);

    expect(catalogue.toDisplay(2), 5000);
    expect(catalogue.convertTo('USD', 2500).toDisplay(2), 2);
  });

  test('Accepte un taux localisé et rejette le taux de repli', () {
    expect(PosPaymentMoney.parseCdfRate('2 500,50'), 2500.50);
    expect(PosPaymentMoney.parseCdfRate('1'), isNull);
  });
}

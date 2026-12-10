import 'package:flutter_test/flutter_test.dart';
import 'package:tara_mobile/history_change.dart';

void main() {
  test('cash-flow return formatting is localized and signed', () {
    expect(walletValueChange(12324.54, 'de_DE'), '+12.324,54%');
    expect(walletValueChange(-1.23, 'de_DE'), '-1,23%');
    expect(walletValueChange(12324.54, 'en_US'), '+12,324.54%');
    expect(walletValueChange(-0.001, 'de_DE'), '+0,00%');
    expect(walletValueChange(null, 'de'), '—');
  });
}

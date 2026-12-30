// 多币种展示：符号必须跟着币种走（渲染验收发现「USD ¥1442.75」）。
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/money/currency_symbol.dart';

void main() {
  test('币种符号', () {
    expect(currencySymbol('CNY'), '¥');
    expect(currencySymbol('USD'), r'$');
    expect(currencySymbol('HKD'), r'HK$');
    expect(currencySymbol('EUR'), '€');
    expect(currencySymbol('JPY'), '¥');
    expect(currencySymbol(null), '');
  });

  test('整数金额不带小数，小数金额两位', () {
    expect(formatCents(19900, currency: 'CNY'), '¥199');
    expect(formatCents(144275, currency: 'USD'), r'$1442.75');
    expect(formatCents(5, currency: 'HKD'), r'HK$0.05');
  });
}

// 金额显示口径：整数不带小数位，非整数两位；图表缩写另算。
import 'package:flutter_test/flutter_test.dart';

import 'package:omnipass/core/money/amount_format.dart';

void main() {
  test('整数金额不带小数位', () {
    expect(formatAmount(900), '900');
    expect(formatAmount(900.0), '900');
    expect(formatAmount(0), '0');
  });

  test('非整数保留两位', () {
    expect(formatAmount(900.5), '900.50');
    expect(formatAmount(1442.755), '1442.76');
    expect(formatAmount(0.01), '0.01');
  });

  test('浮点误差按整数处理，不出现 900.00/900 抖动', () {
    expect(formatAmount(899.9999999), '900');
    expect(formatAmount(900.004), '900');
  });

  test('非法值显示破折号而不是 NaN', () {
    expect(formatAmount(double.nan), '—');
    expect(formatAmount(double.infinity), '—');
  });

  test('图表缩写在万/千处取整，其余沿用统一格式', () {
    expect(formatCompactAmount(12345), '1.2万');
    expect(formatCompactAmount(9999), '9999');
    expect(formatCompactAmount(900), '900');
    expect(formatCompactAmount(12.5), '12.50');
  });
}

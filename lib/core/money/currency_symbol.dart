/// 币种符号：用于「已知实付：USD $1442.75」这类多币种展示。
///
/// 之前所有币种都硬编码 ¥，把 USD/HKD 显示成「USD ¥199」——渲染验收时发现。
library;

import 'fx_amount.dart';

String currencySymbol(String? code) => switch (code) {
  'CNY' => '¥',
  'JPY' => '¥',
  'HKD' => r'HK$',
  'USD' => r'$',
  'EUR' => '€',
  _ => '',
};

/// 把整数分格式化成「符号 + 金额」，整数金额不带小数。
String formatCents(int cents, {String? currency}) =>
    formatBigCents(BigInt.from(cents), currency: currency);

String formatBigCents(BigInt cents, {String? currency}) {
  final amount = formatExactCents(cents);
  final text = amount.endsWith('.00')
      ? amount.substring(0, amount.length - 3)
      : amount;
  return '${currencySymbol(currency)}$text';
}

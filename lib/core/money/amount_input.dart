/// 金额输入解析（契约 4.1–4.11 的唯一实现）。
///
/// 三态不可合并：`empty`（未填＝未知）、`invalid`（格式错，必须报错）、
/// `valid`（有效，携带整数分）。
library;

enum AmountStatus { empty, invalid, valid }

/// 单笔上限：1,000,000,000 元 = 100,000,000,000 分。
const int kAmountMaxCents = 100000000000;

final class AmountInput {
  const AmountInput._(this.status, {this.cents, this.error});

  const AmountInput.empty() : this._(AmountStatus.empty);
  const AmountInput.invalid(String reason)
      : this._(AmountStatus.invalid, error: reason);
  const AmountInput.valid(int cents) : this._(AmountStatus.valid, cents: cents);

  final AmountStatus status;

  /// 仅 `valid` 时有值（整数分）。
  final int? cents;

  /// 仅 `invalid` 时有值，直接展示给用户。
  final String? error;

  bool get isEmpty => status == AmountStatus.empty;
  bool get isValid => status == AmountStatus.valid;
  bool get isInvalid => status == AmountStatus.invalid;

  /// 解析用户输入。规则见契约总表 4.x：
  /// 只接受普通十进制（整数或最多两位小数），拒绝科学计数法、千分位、
  /// 货币符号、全角数字、负数；`0` / `0.00` 合法（= 确认零金额）。
  static AmountInput parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const AmountInput.empty();

    for (final ch in text.split('')) {
      final unit = ch.codeUnitAt(0);
      if (unit > 127) {
        return const AmountInput.invalid('暂不支持全角数字，请用半角');
      }
    }
    if (text.contains(',')) {
      return const AmountInput.invalid('不要输入千分位逗号');
    }
    if (text.contains('e') || text.contains('E')) {
      return const AmountInput.invalid('不要用科学计数法');
    }
    for (final symbol in const ['¥', '\$', '€', '£', '￥']) {
      if (text.contains(symbol)) {
        return const AmountInput.invalid('不要输入货币符号');
      }
    }
    if (text.startsWith('-') || text.startsWith('−')) {
      return const AmountInput.invalid('金额不能为负');
    }
    if (text.startsWith('+')) {
      return const AmountInput.invalid('不要输入正号');
    }
    if (!RegExp(r'^[0-9]+(\.[0-9]{1,2})?$').hasMatch(text)) {
      // 形如 "1." / ".5" / "1.234" 都在这里被拒，不做静默补齐或舍入。
      if (RegExp(r'^\d+\.\d{3,}$').hasMatch(text)) {
        return const AmountInput.invalid('最多两位小数，不能静默舍入');
      }
      return const AmountInput.invalid('请输入数字，最多两位小数');
    }

    final parts = text.split('.');
    final yuan = int.tryParse(parts[0]);
    if (yuan == null || yuan > kAmountMaxCents ~/ 100) {
      return const AmountInput.invalid('单笔上限 1,000,000,000 元');
    }
    final fraction = parts.length == 2 ? parts[1].padRight(2, '0') : '00';
    final cents = yuan * 100 + int.parse(fraction);
    if (cents > kAmountMaxCents) {
      return const AmountInput.invalid('单笔上限 1,000,000,000 元');
    }
    return AmountInput.valid(cents);
  }
}

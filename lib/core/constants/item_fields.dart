import 'asset_quantity.dart';
import 'item_types.dart';

/// The current value is independent of a reference amount, even at creation.
({String current, String reference, String increase, String decrease})
itemFields(String id) {
  final (current, reference, increase, decrease) = switch (canonicalItemType(
    id,
  )) {
    'balance' => ('当前余额', '初始储值', '充值', '消费'),
    'times' => ('剩余次数', '总次数', '加购', '使用'),
    'duration' => ('剩余时长', '总时长', '加购', '使用'),
    'ticket' => ('剩余张数', '总张数', '加购', '使用'),
    'points' => ('当前可兑换积分', '初始积分', '获得', '兑换'),
    'mileage' => ('当前可兑换里程', '初始里程', '获得', '兑换'),
    'credit' => ('当前可用额度', '总授信', '恢复额度', '使用'),
    'debt' => ('当前待还', '原始欠款', '新增欠款', '还款'),
    'usage_quota' => ('当前可用量', '初始额度', '加购额度', '使用'),
    _ => ('当前值', '初始值', '增加', '使用'),
  };
  return (
    current: current,
    reference: reference,
    increase: increase,
    decrease: decrease,
  );
}

/// Keep small decimal quantities editable without forcing exponential notation.
String itemNumber(double v) {
  if (!v.isFinite) return v.toString();
  if (v.abs() <= maxAssetQuantity && v == v.truncateToDouble()) {
    return v.toInt().toString();
  }
  final parts = v.abs().toString().split('e-');
  if (parts.length != 2) return v.toString();
  final digits = parts.first.replaceAll('.', '');
  final zeros = '0' * (int.parse(parts.last) - 1);
  return '${v < 0 ? '-' : ''}0.$zeros$digits';
}

bool isValidQuota(Object? value) =>
    value is num &&
    isValidAssetQuantity(value, nonNegative: true) &&
    value == value.truncate();

/// Operate on the entered decimal values. Avoid leaving a fractional remainder
/// after 0.3 - 0.1 - 0.2, including for time and rewards. Don't round legacy
/// quantities that have greater precision than today's entry rules.
double itemAfterDelta(String type, double current, double delta) {
  final fallback = current + delta;
  if (!isValidAssetQuantity(current) || !isValidAssetQuantity(delta)) {
    return fallback;
  }
  final left = itemNumber(current), right = itemNumber(delta);
  int scale(String s) => s.contains('.') ? s.length - s.indexOf('.') - 1 : 0;
  final places = scale(left) > scale(right) ? scale(left) : scale(right);
  if (places == 0 || places > (monetaryItem(type) ? 2 : 12)) return fallback;
  BigInt scaled(String value) =>
      BigInt.parse(value.replaceAll('.', '') + '0' * (places - scale(value)));
  final result = scaled(left) + scaled(right);
  return double.parse('${result}e-$places');
}

bool monetaryItem(String type) =>
    const {'balance', 'credit', 'debt'}.contains(canonicalItemType(type));

/// Only enforce new input rules when a value is entered or changed.
/// Reject quantities whose decimal representation would silently round.
double? parseItemNumber(String type, String raw, {bool current = false}) {
  final text = raw.trim();
  final whole = const {'ticket', 'times', 'usage_quota'}.contains(type);
  if (!(whole ? RegExp(r'^\d+$') : RegExp(r'^-?\d+(?:\.\d+)?$')).hasMatch(
    text,
  )) {
    return null;
  }
  final v = double.tryParse(text);
  if (v == null ||
      !isValidAssetQuantity(v, nonNegative: !(current && type == 'balance'))) {
    return null;
  }
  final parts = text.split('.');
  if (parts.length == 2 && monetaryItem(type) && parts[1].length > 2) {
    return null;
  }
  if (parts.length == 2) {
    final digits = parts[1].replaceFirst(RegExp(r'0+$'), '');
    if (digits.length > 12 ||
        v.abs().toStringAsFixed(digits.length) !=
            '${int.parse(parts[0]).abs()}${digits.isEmpty ? '' : '.$digits'}') {
      return null;
    }
  }
  return v;
}

String? itemQuantityError(String type, String raw, {bool current = false}) {
  if (raw.trim().isEmpty) {
    return current ? '请填写${itemFields(type).current}，已用完请填 0' : null;
  }
  if (parseItemNumber(type, raw, current: current) != null) return null;
  if (const {'ticket', 'times', 'usage_quota'}.contains(type)) {
    return '请填写范围内的非负整数';
  }
  return monetaryItem(type) ? '请填写有效金额，最多两位小数' : '请填写范围内的十进制数';
}

/// 金额与数量的统一显示格式。
///
/// 规则（产品口径）：整数不带小数位，非整数保留两位。
/// 以前统计页写 `900.00`、列表写 `900`，同一笔钱两种写法；统一走这里。
library;

String formatAmount(num value) {
  if (value.isNaN || value.isInfinite) return '—';
  final rounded = value.roundToDouble();
  // 0.005 以内视为整数：避免 899.9999 显示成 900.00 又跳成 900 的不稳定观感。
  if ((value - rounded).abs() < 0.005) return rounded.toStringAsFixed(0);
  return value.toStringAsFixed(2);
}

/// 大额缩写：≥10000 显示「1.2万」，≥1000 取整，其余按 [formatAmount]。
/// 只用于图表坐标轴这类空间受限的位置，不要把「万」带进正式金额。
String formatCompactAmount(num value) {
  if (value.isNaN || value.isInfinite) return '—';
  final abs = value.abs();
  if (abs >= 10000) return '${(value / 10000).toStringAsFixed(1)}万';
  if (abs >= 1000) return value.round().toString();
  return formatAmount(value);
}

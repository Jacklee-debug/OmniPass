import 'package:flutter/material.dart';

/// 字母头像：取显示名/用户名首字 + 由种子稳定取色。
///
/// 全 App 统一用它替代通用「小人」图标；不做头像上传（隐私与存储成本）。
class MonogramAvatar extends StatelessWidget {
  const MonogramAvatar({
    super.key,
    required this.seed,
    required this.label,
    this.size = 40,
    this.tonal = false,
  });

  /// 取色种子（通常 userId）：同一账户颜色稳定。
  final String seed;

  /// 显示名/用户名，取首字。
  final String label;

  final double size;
  final bool tonal;

  static const List<Color> _palette = [
    Color(0xFF2563EB),
    Color(0xFF0EA5E9),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFF8B5CF6),
    Color(0xFFEC4899),
  ];

  String get _initial {
    final text = label.trim();
    if (text.isEmpty) return '·';
    return String.fromCharCode(text.runes.first).toUpperCase();
  }

  Color get _color {
    if (seed.isEmpty) return _palette.first;
    var hash = 0;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return _palette[hash % _palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tonal ? colors.primary.withValues(alpha: .12) : _color,
        shape: BoxShape.circle,
      ),
      child: Text(
        _initial,
        style: TextStyle(
          color: tonal ? colors.primary : Colors.white,
          fontSize: size * 0.42,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

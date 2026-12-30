import 'package:flutter/material.dart';

/// 字号 token（6 档）。
///
/// 取值原则：辅助 12 / 次要 13 / 正文 14 / 小标题 16 / 数字 20 / 页面标题 28。
/// 表情、分类图标等非文本尺寸不受此约束（如 emoji 22/36/40）。
abstract final class AppType {
  static const double caption = 12;
  static const double secondary = 13;
  static const double body = 14;
  static const double title = 16;
  static const double number = 20;
  static const double display = 28;

  static const TextStyle captionStyle = TextStyle(fontSize: caption);
  static const TextStyle secondaryStyle = TextStyle(fontSize: secondary);
  static const TextStyle bodyStyle = TextStyle(fontSize: body);
  static const TextStyle titleStyle = TextStyle(
    fontSize: title,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle numberStyle = TextStyle(
    fontSize: number,
    fontWeight: FontWeight.w700,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  static const TextStyle displayStyle = TextStyle(
    fontSize: display,
    fontWeight: FontWeight.w700,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

import 'package:flutter/material.dart';
import '../../services/preferences_writer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 显示偏好（字体大小、外观）的读写。
///
/// 这两项以前只存在内存里的 StateProvider，重启就回到默认——
/// 长辈把字号调到「特大」，第二天打开又变回「标准」。
class DisplayPrefs {
  DisplayPrefs._();

  static const String textScaleKey = 'display.text_scale';
  static const String themeModeKey = 'display.theme_mode';

  /// 可选字号：0.9 / 1.0 / 1.15 / 1.3（与设置页四个选项一致）。
  static const List<double> allowedScales = [0.9, 1.0, 1.15, 1.3];

  static Future<double> loadTextScale() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getDouble(textScaleKey);
      if (value == null || !allowedScales.contains(value)) return 1.0;
      return value;
    } catch (_) {
      return 1.0;
    }
  }

  static Future<void> saveTextScale(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await persistPreference(prefs, () => prefs.setDouble(textScaleKey, value));
  }

  static Future<ThemeMode> loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return switch (prefs.getString(themeModeKey)) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.light,
      };
    } catch (_) {
      return ThemeMode.light;
    }
  }

  static Future<void> saveThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await persistPreference(
      prefs,
      () => prefs.setString(themeModeKey, mode.name),
    );
  }
}

/// 组合系统字体缩放与应用内字号，并设上限。
///
/// 以前直接用 `TextScaler.linear(应用内字号)` 覆盖 MediaQuery，等于无视
/// 系统无障碍字号：用户在系统里把字调到最大，App 里一点不变。
/// 现在按「系统 × 应用内」相乘，最大 2.0，避免布局被撑爆。
TextScaler composeTextScaler({
  required TextScaler system,
  required double appScale,
}) {
  return _ComposedTextScaler(system, appScale);
}

/// 按实际字体大小组合，保留系统的非线性无障碍缩放。
class _ComposedTextScaler extends TextScaler {
  const _ComposedTextScaler(this.system, this.appScale);

  final TextScaler system;
  final double appScale;

  @override
  double scale(double fontSize) =>
      (system.scale(fontSize) * appScale).clamp(0.0, fontSize * 2).toDouble();

  @override
  double get textScaleFactor => scale(14) / 14;
}

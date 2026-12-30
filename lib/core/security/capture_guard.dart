import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 截屏保护开关（默认关闭）。
///
/// 开启后：
/// - Android：给窗口加 `FLAG_SECURE`，截屏/录屏为黑屏，最近任务预览也不显示内容；
/// - macOS 先核对当前原生窗口的支持情况。系统截图可能仍然成功。
///
/// 关闭时恢复默认，用户仍可正常截图求助或分享。
/// 状态存设备级 prefs（不按账户空间命名），切库不丢。
class CaptureGuard {
  CaptureGuard._();

  static const MethodChannel _channel = MethodChannel('omnipass/secure_screen');
  static const String prefsKey = 'omnipass.block_capture';

  static bool _enabled = false;

  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// macOS 只能尽力而为：系统截图仍可能成功，文案不能说成「禁止」。
  static bool get isBestEffortOnly =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// macOS 的窗口实现可以明确拒绝截屏保护。先查能力，避免展示必定失败的开关。
  static Future<bool> canEnable() async {
    if (!isSupported || !isBestEffortOnly) return isSupported;
    try {
      return await _channel.invokeMethod<bool>('supportsCaptureGuard') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 当前进程已获原生确认的状态。
  static Future<bool> isEnabled() async => isSupported && _enabled;

  static Future<void> setEnabled(bool value) async {
    await apply(value);
    final prefs = await SharedPreferences.getInstance();
    final saved = value
        ? await prefs.setBool(prefsKey, true)
        : await prefs.remove(prefsKey);
    if (!saved) throw StateError('截屏保护偏好保存失败');
  }

  /// 原生确认成功后才发布生效状态，失败交给调用方反馈。
  static Future<void> apply(bool enabled) async {
    if (!isSupported) {
      _enabled = false;
      if (enabled) throw UnsupportedError('当前平台不支持截屏保护');
      return;
    }
    await _channel.invokeMethod<void>('setSecure', {'enabled': enabled});
    _enabled = enabled;
  }

  /// 启动失败不阻断应用，设置页显示实际生效状态，可再次尝试。
  static Future<void> applyOnStartup() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!isSupported) {
        _enabled = false;
        await prefs.remove(prefsKey);
        return;
      }
      await apply(prefs.getBool(prefsKey) ?? false);
    } catch (_) {
      _enabled = false;
    }
  }
}

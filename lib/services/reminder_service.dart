import 'package:shared_preferences/shared_preferences.dart';

import 'database_context.dart';
import 'preferences_writer.dart';

/// 到期提醒设置与排程记录的唯一存储出口。
///
/// 历史备注：设置页曾直接读写 `expiry_reminder`/`reminder_days` 且无消费者，
/// 与本类 key（`expiry_reminder_enabled`/`reminder_days`）不一致；现已统一到本类。
class ReminderService {
  ReminderService({DatabaseContext? context, PreferencesWriter? writer})
    : _context = context ?? DatabaseContext(DatabaseSpaceId.legacy),
      _writer = writer ?? sharedPreferencesWriter;

  final DatabaseContext _context;
  final PreferencesWriter _writer;

  static const _enabledBase = 'expiry_reminder_enabled';
  static const _daysBase = 'reminder_days';
  static const _plannedBase = 'reminder_planned';

  String get _enabledKey => _context.prefsKey(_enabledBase);
  String get _daysKey => _context.prefsKey(_daysBase);
  String get _plannedKey => _context.prefsKey(_plannedBase);

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? true;
  }

  Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await persistPreference(prefs, () => prefs.setBool(_enabledKey, value));
  }

  Future<int> getReminderDays() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_daysKey) ?? 30;
  }

  Future<void> setReminderDays(int days) async {
    final prefs = await SharedPreferences.getInstance();
    await persistPreference(prefs, () => prefs.setInt(_daysKey, days));
  }

  /// 已排程记录：`assetId:到期日毫秒` → 通知时点毫秒（去重用）。
  Future<Map<String, int>> getPlannedFireAts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_plannedKey) ?? const [];
    final result = <String, int>{};
    for (final entry in raw) {
      final sep = entry.lastIndexOf('=');
      if (sep <= 0) continue;
      final value = int.tryParse(entry.substring(sep + 1));
      if (value != null) result[entry.substring(0, sep)] = value;
    }
    return result;
  }

  Future<void> markPlanned(int assetId, DateTime expireAt, DateTime fireAt) {
    // 读→改→写必须在 writer 串行段内完成，否则并发调用交错丢更新。
    return _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final expireDay = DateTime(expireAt.year, expireAt.month, expireAt.day);
      // 多档提醒：键含 fireAt，同一到期日的每一档各自去重
      final key =
          '$assetId:${expireDay.millisecondsSinceEpoch}:${fireAt.millisecondsSinceEpoch}';
      final raw = <String>[
        ...(prefs.getStringList(_plannedKey) ?? const <String>[]),
      ];
      raw.removeWhere((entry) => entry.startsWith('$key='));
      raw.add('$key=${fireAt.millisecondsSinceEpoch}');
      await prefs.setStringList(_plannedKey, raw);
    });
  }

  Future<void> clearPlanned({bool Function()? requireCurrent}) async {
    final prefs = await SharedPreferences.getInstance();
    // The caller's admission must survive this helper's own await too.
    if (requireCurrent?.call() == false) return;
    if (!await prefs.remove(_plannedKey)) {
      throw StateError('提醒排程记录未清除');
    }
  }
}

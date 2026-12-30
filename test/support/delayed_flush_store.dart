import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// 延迟落盘的 store（继承 legacy `SharedPreferencesStorePlatform`）。
///
/// `SharedPreferences` legacy 的 `setString` 先同步写 `_preferenceCache`，再
/// 调 `_store.setValue` 落盘。真实平台 MethodChannel 是异步的，所以存在
/// 「cache 已更新、平台未落盘」的窗口。`reload()` 会清空 cache 并从平台
/// 重读，丢掉这个窗口内未落盘的写入。
///
/// 本 store 把 setValue 放进 pending 队列，只有 flush() 才真正写 _data，
/// 精确复现该窗口，用于证明「A 空间补偿 reload 抹掉 B 空间未落盘写入」。
class DelayedFlushStore extends SharedPreferencesStorePlatform {
  DelayedFlushStore();

  final Map<String, Object> _data = <String, Object>{};
  final Map<String, Object> _pending = <String, Object>{};

  /// 把 pending 队列真正落盘（写 _data）。
  void flush() {
    for (final e in _pending.entries) {
      _data[e.key] = e.value;
    }
    _pending.clear();
  }

  @override
  bool get isMock => true;

  @override
  Future<bool> remove(String key) async {
    _pending.remove(key);
    _data.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    _pending[key] = value; // 延迟落盘
    return true;
  }

  @override
  Future<bool> clear() async {
    _data.clear();
    _pending.clear();
    return true;
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    _data.clear();
    _pending.clear();
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() async {
    return Map<String, Object>.from(_data);
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    return Map<String, Object>.from(_data);
  }
}

/// 安装延迟落盘 store 并重置 SharedPreferences 单例。
Future<DelayedFlushStore> installDelayedStore() async {
  final store = DelayedFlushStore();
  SharedPreferencesStorePlatform.instance = store;
  SharedPreferences.resetStatic();
  return store;
}

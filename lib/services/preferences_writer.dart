import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';

/// 单一受管理的 preferences 写入通道。
///
/// 串行化所有 read-modify-write 操作，保证并发调用不会在 await 边界交错
/// 丢更新。进程内单例（多 space 共享同一 preferences backend，串行化是
/// 全局的）。只负责互斥，不授予任何业务权限。
///
/// 注意：这不是 Dart isolate。`SharedPreferences` 是进程内单例，其内存缓存
/// `_preferenceCache` 不跨 isolate 共享，真正的 isolate 无法读写它。这里用
/// 「运行中标志 + 等待者队列」实现互斥，而不是 Future 链——Future 链会在
/// flutter_test 的 FakeAsync 里跨测试 zone 泄漏（一个测试 zone 里创建的
/// pending future 不会被下一个测试 zone flush，导致永久卡住）。
final class PreferencesWriter {
  bool _running = false;
  final List<_Waiter> _waiters = <_Waiter>[];

  /// 串行执行 [operation]，返回其结果。同一时刻只有一个操作在执行；后一个
  /// 操作等前一个（无论成功失败）settle 后才开始。
  Future<T> run<T>(Future<T> Function() operation) {
    final waiter = _Waiter<T>(operation: operation);
    _waiters.add(waiter);
    _pump();
    return waiter.completer.future;
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (_waiters.isNotEmpty) {
        final waiter = _waiters.removeAt(0);
        try {
          final result = await waiter.operation();
          waiter.completer.complete(result);
        } catch (e, st) {
          waiter.completer.completeError(e, st);
        }
      }
    } finally {
      _running = false;
    }
  }
}

class _Waiter<T> {
  _Waiter({required this.operation});
  final Future<T> Function() operation;
  final Completer<T> completer = Completer<T>();
}

/// 进程级共享的 preferences 写入通道。多个 service 共享同一 backend，
/// 必须用同一个 writer 串行化，否则各用各的队列等于没有串行化。
final PreferencesWriter sharedPreferencesWriter = PreferencesWriter();

/// SharedPreferences 在平台写入完成前先更新内存。失败时必须重新读取，
/// 否则重新打开页面仍然会看到未持久化的值。调用方负责自己的写入队列。
Future<void> persistPreference(
  SharedPreferences prefs,
  Future<bool> Function() write,
) async {
  try {
    if (!await write()) throw StateError('偏好设置写入失败');
  } catch (_) {
    await prefs.reload();
    rethrow;
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/preferences_writer.dart';

// DATA11 切片 2/3：PreferencesWriter（单一受管理 prefs 写入通道）单元测试。
void main() {
  test('PreferencesWriter serializes concurrent operations', () async {
    final writer = PreferencesWriter();
    var value = 0;

    // 20 个并发 read-modify-write：读 value -> 加 1 -> 写回。
    await Future.wait([
      for (var i = 0; i < 20; i++)
        writer.run(() async {
          final read = value;
          await Future<void>.delayed(Duration.zero); // 制造交错窗口
          value = read + 1;
        }),
    ]);

    expect(value, 20, reason: '串行化后每个 RMW 应依次执行，不得交错丢更新');
  });

  test('PreferencesWriter preserves operation ordering and errors', () async {
    final writer = PreferencesWriter();
    final log = <String>[];

    await writer.run(() async {
      log.add('first');
    });
    await writer.run(() async {
      log.add('second');
    });

    expect(log, ['first', 'second']);

    await expectLater(
      writer.run(() async => throw StateError('boom')),
      throwsStateError,
    );
    // 出错后队列仍可用。
    await writer.run(() async => log.add('after-error'));
    expect(log.last, 'after-error');
  });
}

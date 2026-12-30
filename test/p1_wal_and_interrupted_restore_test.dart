// P1 审计修复复现测试：WAL 不丢数据 + 恢复中断可回滚。
// 只使用合成加密数据库，不接触真实用户数据。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

const _key = 'synthetic-p1-key-repro-only';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await createTestDirectory('p1-wal-restore-');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  test('startup keeps a committed WAL record instead of deleting it', () async {
    // 1. 造一个加密库：WAL 模式、关闭自动 checkpoint、写入后不 checkpoint。
    final live = File('${dir.path}/live.db');
    final writer = sqlite.sqlite3.open(live.path);
    DatabaseEncryptionService.applyKey(writer, _key);
    writer.execute('PRAGMA journal_mode=WAL;');
    writer.execute('PRAGMA wal_autocheckpoint=0;');
    writer.execute('CREATE TABLE t(x TEXT);');
    writer.execute("INSERT INTO t VALUES('committed-in-wal');");
    // 2. 复制文件集，模拟进程被杀后磁盘上的状态（-wal 含已提交记录）。
    final target = File('${dir.path}/omnipass.db');
    await live.copy(target.path);
    for (final suffix in const ['-wal', '-shm']) {
      final sidecar = File('${live.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.copy('${target.path}$suffix');
      }
    }
    writer.close();

    // 3. 走启动清理路径（旧实现会无条件删除 -wal）。
    await DatabaseEncryptionService.ensureEncryptedDatabase(target, _key);

    // 4. 已提交记录必须仍然可读。
    final reader = sqlite.sqlite3.open(target.path);
    DatabaseEncryptionService.applyKey(reader, _key);
    final values = reader
        .select('SELECT x FROM t')
        .map((row) => row['x'])
        .toList();
    reader.close();
    expect(values, contains('committed-in-wal'));
  });

  test('startup recovers the original DB when restore was interrupted', () async {
    // 1. 造一个带数据的加密库。
    final dbFile = File('${dir.path}/omnipass.db');
    final writer = sqlite.sqlite3.open(dbFile.path);
    DatabaseEncryptionService.applyKey(writer, _key);
    writer.execute('CREATE TABLE t(x TEXT);');
    writer.execute("INSERT INTO t VALUES('original-data');");
    writer.close();

    // 2. 模拟恢复中断：原库已改名到 .restore-old，候选尚未安装。
    final saved = File('${dbFile.path}.restore-old');
    await dbFile.rename(saved.path);
    expect(await dbFile.exists(), isFalse);
    expect(await saved.exists(), isTrue);

    // 3. 启动清理应把原库恢复回来，而不是留一个不存在的库让 SQLite 建空库。
    await DatabaseEncryptionService.ensureEncryptedDatabase(dbFile, _key);

    expect(await dbFile.exists(), isTrue);
    final reader = sqlite.sqlite3.open(dbFile.path);
    DatabaseEncryptionService.applyKey(reader, _key);
    final values = reader
        .select('SELECT x FROM t')
        .map((row) => row['x'])
        .toList();
    reader.close();
    expect(values, contains('original-data'));
  });
}

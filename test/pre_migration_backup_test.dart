import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/pre_migration_backup.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  late Directory root;
  late Directory backupDir;
  late File database;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('premigration-');
    backupDir = Directory(p.join(root.path, 'backups'))..createSync();
    database = File(p.join(root.path, 'omnipass.db'));
    await database.writeAsBytes(List<int>.generate(4096, (i) => i % 251));
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('结构版本落后时复制一份，内容逐字节相同', () async {
    final copy = await PreMigrationBackup.runIfNeeded(
      database: database,
      storedVersion: 20,
      targetVersion: 21,
      backupDir: backupDir,
      clock: () => DateTime(2026, 11, 29, 16, 5, 7, 123),
    );

    expect(copy, isNotNull);
    expect(
      p.basename(copy!.path),
      'omnipass_premigration_v20_to_v21_20261129_160507_123.db',
    );
    expect(await copy.length(), await database.length());
    expect(await copy.readAsBytes(), await database.readAsBytes());
  });

  test('版本已是最新时不复制', () async {
    final copy = await PreMigrationBackup.runIfNeeded(
      database: database,
      storedVersion: 21,
      targetVersion: 21,
      backupDir: backupDir,
    );
    expect(copy, isNull);
    expect(backupDir.listSync(), isEmpty);
  });

  test('库不存在或为空时不复制', () async {
    expect(
      await PreMigrationBackup.runIfNeeded(
        database: File(p.join(root.path, 'missing.db')),
        storedVersion: 20,
        targetVersion: 21,
        backupDir: backupDir,
      ),
      isNull,
    );

    await database.writeAsBytes([]);
    expect(
      await PreMigrationBackup.runIfNeeded(
        database: database,
        storedVersion: 20,
        targetVersion: 21,
        backupDir: backupDir,
      ),
      isNull,
    );
  });

  test('WAL 边车文件一并复制', () async {
    await File('${database.path}-wal').writeAsString('wal-pages');
    final copy = await PreMigrationBackup.runIfNeeded(
      database: database,
      storedVersion: 20,
      targetVersion: 21,
      backupDir: backupDir,
    );
    expect(copy, isNotNull);
    expect(
      await File('${copy!.path}-wal').readAsString(),
      'wal-pages',
      reason: '只拷主文件会丢最近提交的事务',
    );
  });

  test('留档最多保留 5 份，只删自己生成的文件', () async {
    for (var i = 0; i < 8; i++) {
      await PreMigrationBackup.runIfNeeded(
        database: database,
        storedVersion: 20,
        targetVersion: 21,
        backupDir: backupDir,
        clock: () => DateTime(2026, 11, 29, 10, 0, i),
      );
    }
    final unrelated = File(p.join(backupDir.path, 'omnipass_20261129_100000.db'))
      ..writeAsStringSync('user backup');
    await PreMigrationBackup.prune(backupDir);

    final remaining = backupDir
        .listSync()
        .whereType<File>()
        .map((f) => p.basename(f.path))
        .toList();
    expect(
      remaining.where((n) => n.startsWith('omnipass_premigration_')).length,
      PreMigrationBackup.maxCopies,
    );
    expect(unrelated.existsSync(), isTrue);
    expect(remaining, contains('omnipass_premigration_v20_to_v21_20261129_100007_000.db'));
  });

  group('加密库上的真实读版本', () {
    Future<File> encryptedDb(int version) async {
      final file = File(p.join(root.path, 'enc_v$version.db'));
      final db = sqlite.sqlite3.open(file.path);
      try {
        db.execute("PRAGMA key = 'test-key';");
        db.execute('CREATE TABLE sample(x INTEGER);');
        db.execute('INSERT INTO sample VALUES ($version);');
        db.execute('PRAGMA user_version = $version;');
      } finally {
        db.close();
      }
      return file;
    }

    test('旧版本库会留档，副本可用同一把钥匙打开且版本一致', () async {
      final file = await encryptedDb(20);
      final copy = await PreMigrationBackup.beforeUpgrade(
        database: file,
        encryptionKey: 'test-key',
        targetVersion: 21,
        backupDir: backupDir,
      );

      expect(copy, isNotNull);
      final probe = sqlite.sqlite3.open(copy!.path, mode: sqlite.OpenMode.readOnly);
      try {
        probe.execute("PRAGMA key = 'test-key';");
        expect(probe.select('PRAGMA user_version;').first.values.first, 20);
        expect(probe.select('SELECT x FROM sample;').first.values.first, 20);
      } finally {
        probe.close();
      }
    });

    test('版本已是最新的加密库不留档', () async {
      final file = await encryptedDb(21);
      final copy = await PreMigrationBackup.beforeUpgrade(
        database: file,
        encryptionKey: 'test-key',
        targetVersion: 21,
        backupDir: backupDir,
      );
      expect(copy, isNull);
    });

    test('明文库交给加密流程，不在这一步复制', () async {
      final file = File(p.join(root.path, 'plain.db'));
      final db = sqlite.sqlite3.open(file.path);
      try {
        db.execute('CREATE TABLE sample(x INTEGER);');
        db.execute('PRAGMA user_version = 5;');
      } finally {
        db.close();
      }
      final copy = await PreMigrationBackup.beforeUpgrade(
        database: file,
        encryptionKey: 'test-key',
        targetVersion: 21,
        backupDir: backupDir,
      );
      expect(copy, isNull);
    });
  });
}

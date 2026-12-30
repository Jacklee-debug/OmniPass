// A1-5 补充实测：
// 1) 进程在迁移中途被 SIGKILL → 重开库时回滚到 v17，业务数据完好，重试可成功；
// 2) 目录不可写（低磁盘/权限不足的现实代理）→ 打开失败，库不被破坏，恢复后能升级。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

const _dropToV17 = [
  'ALTER TABLE transaction_ledger DROP COLUMN paid_amount_cents',
  'ALTER TABLE transaction_ledger DROP COLUMN paid_currency',
  'ALTER TABLE transaction_ledger DROP COLUMN cash_direction',
  'ALTER TABLE asset_subscription DROP COLUMN agreed_price_cents',
  'DROP TABLE command_receipt',
];

Future<File> _seedV17(String prefix) async {
  final dir = await createTestDirectory(prefix);
  final file = File('${dir.path}/crash.db');
  final seed = AppDatabase.test(NativeDatabase(file));
  await seed.customStatement(
    "INSERT INTO asset_base (user_id, name, platform_id, asset_type, category_id) "
    "VALUES ('A', 'KEEP', 1, 'stored_value', 'daily')",
  );
  await seed.close();

  final raw = sqlite.sqlite3.open(file.path);
  for (final sql in _dropToV17) {
    raw.execute(sql);
  }
  raw.userVersion = 17;
  raw.close();
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('迁移中途进程被强杀：回滚到 v17、数据完好、重试可升级', () async {
    final file = await _seedV17('a15-kill-');
    addTearDown(() async {
      final dir = file.parent;
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final probe = File('tool/migration_kill_probe.dart').absolute;
    expect(await probe.exists(), isTrue, reason: '探针脚本必须在仓库内');

    // 用 PATH 上的 dart（flutter_tester 不能执行脚本）；项目 package_config 让它解析到 sqlite3。
    final process = await Process.start('dart', [
      'run',
      probe.path,
      file.path,
    ], workingDirectory: Directory.current.path);

    // 等探针真正进入未提交事务（dart run 首次要编译，给足时间）
    final midway = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((line) => line.contains('MIDWAY'))
        .timeout(const Duration(seconds: 180));

    expect(midway, contains('MIDWAY'));
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;

    // 强杀后：SQLite 只有回滚这一条路
    final inspected = sqlite.sqlite3.open(file.path);
    addTearDown(inspected.close);
    expect(inspected.userVersion, 17, reason: '未提交的迁移不得推进版本');
    final columns = inspected
        .select("PRAGMA table_info('transaction_ledger')")
        .map((row) => row['name'] as String)
        .toList();
    expect(columns, isNot(contains('paid_amount_cents')));
    final tables = inspected
        .select("SELECT name FROM sqlite_master WHERE type='table'")
        .map((row) => row['name'] as String)
        .toList();
    expect(tables, isNot(contains('command_receipt')));
    expect(
      inspected.select('SELECT name FROM asset_base').single['name'],
      'KEEP',
      reason: '强杀不得伤及业务数据',
    );
    inspected.close();

    // 重试：正常升级到 18
    final retried = AppDatabase.test(NativeDatabase(file));
    addTearDown(retried.close);
    await retried.select(retried.users).get();
    final version = await retried
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.data.values.single, AppDatabase.schemaVersionValue);
    expect(
      (await retried.customSelect('SELECT name FROM asset_base').getSingle())
          .data['name'],
      'KEEP',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('目录不可写（低磁盘/权限代理）：打开失败、库不损坏、恢复后可升级', () async {
    final file = await _seedV17('a15-nowrite-');
    final dir = file.parent;
    addTearDown(() async {
      // 恢复权限再删，避免 tearDown 失败
      await Process.run('chmod', ['755', dir.path]);
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final chmod = await Process.run('chmod', ['555', dir.path]);
    expect(chmod.exitCode, 0);

    // 写不进去：迁移要么打不开，要么失败；两种情况都不许留下半成品
    var failed = false;
    try {
      final db = AppDatabase.test(NativeDatabase(file));
      await db.select(db.users).get();
      await db.close();
    } catch (_) {
      failed = true;
    }
    expect(failed, isTrue, reason: '只读目录下迁移必须失败而不是静默成功');

    await Process.run('chmod', ['755', dir.path]);

    final inspected = sqlite.sqlite3.open(file.path);
    addTearDown(inspected.close);
    expect(inspected.userVersion, 17, reason: '失败的迁移不得推进版本');
    expect(
      inspected.select('SELECT name FROM asset_base').single['name'],
      'KEEP',
    );
    inspected.close();

    final retried = AppDatabase.test(NativeDatabase(file));
    addTearDown(retried.close);
    await retried.select(retried.users).get();
    final version = await retried
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.data.values.single, AppDatabase.schemaVersionValue);
  });
}

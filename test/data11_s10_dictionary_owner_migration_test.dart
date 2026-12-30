import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

/// v16 → v17 字典表归属列迁移：onUpgrade 的 addColumn 路径验证。
/// 现有字典行迁移后 userId 保持 NULL（系统预设全局共享），新写入才带当前用户。
void main() {
  test('v16 → v17 migration adds nullable userId to dictionary tables', () async {
    final dir = await createTestDirectory('omnipass-v16-');
    final file = File('${dir.path}/v16.db');
    try {
      // 1. 用当前 schema（v17）建库 + seed 数据。
      {
        final db = AppDatabase.test(NativeDatabase(file));
        // 触发惰性 onCreate + seed 数据。
        await db.getAllPlatformCategories('probe-user');
        await db.close();
      }
      // 2. 还原 v16 物理 schema：删 userId 列 + 设 user_version=16。
      final raw = sqlite.sqlite3.open(file.path);
      try {
        raw.execute('ALTER TABLE merchants DROP COLUMN user_id');
        raw.execute('ALTER TABLE platform_category DROP COLUMN user_id');
        raw.execute(
          'ALTER TABLE platform_category_asset_type DROP COLUMN user_id',
        );
        raw.execute('PRAGMA user_version=16');
        expect(
          raw.select('PRAGMA table_info(merchants)').map((r) => r['name']),
          isNot(contains('user_id')),
        );
        expect(
          raw
              .select('PRAGMA table_info(platform_category)')
              .map((r) => r['name']),
          isNot(contains('user_id')),
        );
        expect(
          raw
              .select('PRAGMA table_info(platform_category_asset_type)')
              .map((r) => r['name']),
          isNot(contains('user_id')),
        );
      } finally {
        raw.close();
      }
      // 3. 重新打开，onUpgrade 跑 v17 的 addColumn。
      final db = AppDatabase.test(NativeDatabase(file));
      try {
        final cats = await db.getAllPlatformCategories('probe-user');
        expect(cats, isNotEmpty);
        expect(cats.every((c) => c.userId == null), isTrue);
        final merchants = await db.getAllMerchants('probe-user');
        expect(merchants, isNotEmpty);
        expect(merchants.every((m) => m.userId == null), isTrue);
      } finally {
        await db.close();
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

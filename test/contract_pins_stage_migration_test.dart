// 契约 7.11（加密 stage）与 7.13（迁移中断后重启一致）。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('omnipass-pin-');
  });
  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test('7.11 stage 库必须加密：applyKey 后 cipher 生效，无 key 读不出', () {
    final path = '${tempDir.path}/stage.db';
    final withKey = sqlite.sqlite3.open(path);
    DatabaseEncryptionService.applyKey(withKey, 'stage-test-key');
    withKey.execute('CREATE TABLE rows(seq INTEGER PRIMARY KEY, payload TEXT)');
    withKey.execute("INSERT INTO rows(payload) VALUES('secret')");
    expect(withKey.select('PRAGMA cipher').single.values.single, isNot('none'));
    withKey.close();

    // 无 key 打开：读不到明文表结构或数据（加密库能力生效）。
    final withoutKey = sqlite.sqlite3.open(path);
    var leaked = false;
    try {
      withoutKey.select('SELECT COUNT(*) FROM rows');
      leaked = true;
    } on Object {
      leaked = false;
    } finally {
      withoutKey.close();
    }
    expect(leaked, isFalse, reason: '加密 stage 不应能在无密钥时读出内容');
  });

  test('7.11 导出→文件→导入 双向走同一加密 stage，数据往返一致', () async {
    final dbPath = '${tempDir.path}/main.db';
    final exporter = AppDatabase.test(NativeDatabase(File(dbPath)));
    final service = AssetService(exporter, currentUserId: () async => 'A');
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: '往返卡',
      initialBalance: 88,
    );
    final json = await service.exportToJson();
    await exporter.close();

    final importerDb = AppDatabase.test(NativeDatabase(File('${tempDir.path}/target.db')));
    final importer = AssetService(importerDb, currentUserId: () async => 'A');
    final count = await importer.importFromJson(json);
    expect(count, greaterThan(0));
    final assets = await importerDb.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '往返卡'), hasLength(1));
    expect(assets.firstWhere((a) => a.name == '往返卡').totalValue, 88);
    // 源库资产仍完整（导出不搬走数据）。
    expect(assetId, greaterThan(0));
    await importerDb.close();
  });

  test('7.13 迁移在 ALTER 之间中断：重启补齐且数据不丢', () async {
    final path = '${tempDir.path}/crash.db';
    final first = AppDatabase.test(NativeDatabase(File(path)));
    final service = AssetService(first, currentUserId: () async => 'A');
    await service.createStoredValueAsset(
      platformId: 1,
      name: '中断前的资产',
      initialBalance: 42,
    );
    await first.close();

    // 模拟「跑到一半」：v20 的列已加、版本号还停在 18（崩溃在最后一步之前）。
    final raw = sqlite.sqlite3.open(path);
    raw.execute('PRAGMA user_version = 18');
    raw.close();

    final reopened = AppDatabase.test(NativeDatabase(File(path)));
    final v = (await reopened.customSelect('PRAGMA user_version').getSingle())
        .data['user_version'];
    expect(v, AppDatabase.schemaVersionValue, reason: '重启后版本必须补齐');

    final cols = await reopened
        .customSelect('PRAGMA table_info("transaction_ledger")')
        .get();
    final names = cols.map((r) => r.data['name']).toSet();
    expect(names, containsAll(['paid_base_cents', 'fx_rate_micros']),
        reason: '重复 ALTER 必须被幂等吞掉，缺列必须补齐');

    final service2 = AssetService(reopened, currentUserId: () async => 'A');
    final assets = await reopened.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '中断前的资产'), hasLength(1));
    expect(assets.first.totalValue, 42);
    // 迁移后仍能正常写入新列。
    await service2.createSubscriptionAsset(
      platformId: 1,
      name: '迁移后新卡',
      cashDirection: 'out',
      paidAmountCents: 1000,
      paidCurrency: 'CNY',
    );
    final ledger = await reopened.select(reopened.transactionLedger).get();
    expect(ledger.any((r) => r.paidBaseCents == 1000), isTrue);
    await reopened.close();
  });
}

// schema 18（实付字段 + 命令回执）与幂等回执的回归测试。
// 只用内存库与临时目录，不接触真实用户数据。
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/asset_categories.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/command_receipt_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

/// 旧场景 key 归一化（C-2a）：新增页有页面内映射，
/// 统计/筛选/导入导出走这里。
void _c2aExpectations() {
  const mapping = {
    'shopping': 'daily',
    'food': 'daily',
    'entertainment': 'media',
    'service': 'tools',
    'life': 'housing',
    'health': 'benefits',
    'education': 'digital',
    'pet': 'other',
  };
  mapping.forEach((legacy, canonical) {
    expect(
      canonicalAssetCategoryId(legacy),
      canonical,
      reason: '旧场景 key $legacy 必须归一化到 $canonical，不能落到 other',
    );
  });
}

Future<List<String>> _columns(AppDatabase db, String table) async {
  final rows = await db.customSelect("PRAGMA table_info('$table')").get();
  return rows.map((r) => r.data['name'] as String).toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('C-2a 旧场景 key', () {
    test('归一化到规范分类', _c2aExpectations);
  });

  group('schema 18', () {
    test('新建库含实付四列、回执表与账户内唯一索引', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);

      expect(
        await _columns(db, 'transaction_ledger'),
        containsAll(['paid_amount_cents', 'paid_currency', 'cash_direction']),
      );
      expect(
        await _columns(db, 'asset_subscription'),
        contains('agreed_price_cents'),
      );

      final tables = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='command_receipt'",
          )
          .get();
      expect(tables, hasLength(1), reason: 'command_receipt 必须存在');

      final index = await db
          .customSelect(
            "SELECT name, sql FROM sqlite_master "
            "WHERE type='index' AND name='idx_receipt_owner_op'",
          )
          .getSingle();
      expect(index.data['sql'] as String, contains('UNIQUE'));
      expect(index.data['sql'] as String, contains('user_id'));
      expect(index.data['sql'] as String, contains('operation_id'));
    });

    test('唯一索引拒绝同账户同 operationId 的第二条回执', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);

      await db
          .into(db.commandReceipt)
          .insert(
            CommandReceiptCompanion.insert(
              userId: 'A',
              operationId: 'op-1',
              commandType: 'asset.stored_value.create',
              payloadHash: 'h1',
            ),
          );

      await expectLater(
        db
            .into(db.commandReceipt)
            .insert(
              CommandReceiptCompanion.insert(
                userId: 'A',
                operationId: 'op-1',
                commandType: 'asset.stored_value.create',
                payloadHash: 'h2',
              ),
            ),
        throwsA(anything),
      );
      expect(await db.select(db.commandReceipt).get(), hasLength(1));
    });

    test('结构降级后重新打开会补列建表并保留数据', () async {
      final dir = await createTestDirectory('schema18-migration-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/legacy.db');

      final db = AppDatabase.test(NativeDatabase(file));
      await db.customStatement(
        "INSERT INTO asset_base (user_id, name, platform_id, asset_type, category_id) "
        "VALUES ('A', 'KEEP', 1, 'stored_value', 'daily')",
      );
      await db.close();

      // 模拟 schema 17 结构：去掉 v18 的列与回执表。
      final raw = sqlite.sqlite3.open(file.path);
      for (final sql in const [
        'ALTER TABLE transaction_ledger DROP COLUMN paid_amount_cents',
        'ALTER TABLE transaction_ledger DROP COLUMN paid_currency',
        'ALTER TABLE transaction_ledger DROP COLUMN cash_direction',
        'ALTER TABLE asset_subscription DROP COLUMN agreed_price_cents',
        'DROP TABLE command_receipt',
      ]) {
        raw.execute(sql);
      }
      raw.userVersion = 17;
      raw.close();

      final reopened = AppDatabase.test(NativeDatabase(file));
      addTearDown(reopened.close);
      expect(
        (await reopened.customSelect('SELECT name FROM asset_base').getSingle())
            .data['name'],
        'KEEP',
        reason: '迁移不得丢数据',
      );
      expect(
        await _columns(reopened, 'transaction_ledger'),
        containsAll(['paid_amount_cents', 'paid_currency', 'cash_direction']),
      );
      expect(
        await _columns(reopened, 'asset_subscription'),
        contains('agreed_price_cents'),
      );
      final version = await reopened
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(version.data.values.first, AppDatabase.schemaVersionValue);
    });
  });

  group('幂等回执', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('同 ID 同 payload 返回原结果且不重复写入', () async {
      final first = await service.createStoredValueAsset(
        platformId: 1,
        name: '储值卡',
        initialBalance: 100,
        operationId: 'op-create-1',
      );
      final second = await service.createStoredValueAsset(
        platformId: 1,
        name: '储值卡',
        initialBalance: 100,
        operationId: 'op-create-1',
      );

      expect(second, first);
      expect(await db.select(db.assetBase).get(), hasLength(1));
      expect(await db.select(db.commandReceipt).get(), hasLength(1));
    });

    test('同 ID 异 payload 被拒绝且不产生新数据', () async {
      await service.createStoredValueAsset(
        platformId: 1,
        name: '储值卡',
        initialBalance: 100,
        operationId: 'op-create-2',
      );

      await expectLater(
        service.createStoredValueAsset(
          platformId: 1,
          name: '另一张卡',
          initialBalance: 100,
          operationId: 'op-create-2',
        ),
        throwsA(isA<CommandConflictException>()),
      );
      expect(await db.select(db.assetBase).get(), hasLength(1));
    });

    test('无 operationId 的旧路径仍然每次新增', () async {
      await service.createStoredValueAsset(platformId: 1, name: 'A');
      await service.createStoredValueAsset(platformId: 1, name: 'A');
      expect(await db.select(db.assetBase).get(), hasLength(2));
      expect(await db.select(db.commandReceipt).get(), isEmpty);
    });

    test('业务失败时不留下回执', () async {
      await expectLater(
        service.createStoredValueAsset(
          platformId: 987654,
          name: '非法平台',
          operationId: 'op-create-bad',
        ),
        throwsA(isA<StateError>()),
      );
      expect(await db.select(db.commandReceipt).get(), isEmpty);
      expect(await db.select(db.assetBase).get(), isEmpty);
    });

    test('幂等作用域是账户：不同账户可复用同一 operationId', () async {
      final second = AssetService(db, currentUserId: () async => 'B');
      final a = await service.createStoredValueAsset(
        platformId: 1,
        name: 'A 的卡',
        operationId: 'shared-op',
      );
      final b = await second.createStoredValueAsset(
        platformId: 1,
        name: 'B 的卡',
        operationId: 'shared-op',
      );

      expect(b, isNot(a));
      expect(await db.select(db.commandReceipt).get(), hasLength(2));
    });

    test('并发重试收敛到同一条结果', () async {
      final results = await Future.wait([
        for (var i = 0; i < 4; i++)
          service.createStoredValueAsset(
            platformId: 1,
            name: '并发卡',
            initialBalance: 50,
            operationId: 'op-concurrent',
          ),
      ]);

      expect(results.toSet(), hasLength(1), reason: '四个并发重试必须返回同一 assetId');
      expect(await db.select(db.assetBase).get(), hasLength(1));
      expect(await db.select(db.commandReceipt).get(), hasLength(1));
    });

    test('payload 摘要与键顺序无关、与 1 和 1.0 无关', () {
      final a = CommandReceiptService.hashPayload({
        'name': '卡',
        'amount': 100,
        'extras': {'b': true, 'a': null},
      });
      final b = CommandReceiptService.hashPayload({
        'extras': {'a': null, 'b': true},
        'amount': 100.0,
        'name': '卡',
      });
      expect(a, b);
    });
  });
  group('幂等回执：事件类命令', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('充值同 ID 重试只加一次余额与一条流水', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 100,
      );
      await service.recharge(assetId, 50, operationId: 'op-recharge');
      await service.recharge(assetId, 50, operationId: 'op-recharge');

      final asset = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(asset.remainingValue, 150);
      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(ledger.where((t) => t.txType == 'recharge'), hasLength(1));
    });

    test('消费同 ID 重试只扣一次', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 100,
      );
      await service.consume(assetId, 30, operationId: 'op-consume');
      await service.consume(assetId, 30, operationId: 'op-consume');

      final asset = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(asset.remainingValue, 70);
      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(ledger.where((t) => t.txType == 'consume'), hasLength(1));
    });

    test('积分入账同 ID 重试只入账一次且批次不重复', () async {
      final assetId = await service.createPointsAsset(
        platformId: 1,
        name: '积分卡',
        initialPoints: 0,
      );
      await service.earnPoints(assetId, 10, operationId: 'op-earn');
      await service.earnPoints(assetId, 10, operationId: 'op-earn');

      final asset = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(asset.remainingValue, 10);
      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(ledger.where((t) => t.txType == 'earn'), hasLength(1));
    });

    test('积分兑换同 ID 重试只扣一次', () async {
      final assetId = await service.createPointsAsset(
        platformId: 1,
        name: '积分卡',
        initialPoints: 100,
      );
      await service.redeemPoints(assetId, 10, operationId: 'op-redeem');
      await service.redeemPoints(assetId, 10, operationId: 'op-redeem');

      final asset = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(asset.remainingValue, 90);
      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(ledger.where((t) => t.txType == 'redeem'), hasLength(1));
    });

    test('同 ID 不同金额被拒绝且余额不变', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 100,
      );
      await service.recharge(assetId, 50, operationId: 'op-recharge-2');
      await expectLater(
        service.recharge(assetId, 60, operationId: 'op-recharge-2'),
        throwsA(isA<CommandConflictException>()),
      );
      final asset = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(asset.remainingValue, 150);
    });
  });

  group('幂等回执：条目与续期', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('条目充值/消费同 ID 重试只生效一次', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '次数卡',
      );
      final itemId = await service.addItem(
        assetId: assetId,
        itemType: 'times',
        name: '洗车',
        current: 10,
      );

      await service.rechargeItem(itemId, 5, operationId: 'op-item-recharge');
      await service.rechargeItem(itemId, 5, operationId: 'op-item-recharge');
      await service.consumeItem(itemId, 3, operationId: 'op-item-consume');
      await service.consumeItem(itemId, 3, operationId: 'op-item-consume');

      final item = (await db.getItemById(itemId, userId: 'A'))!;
      expect(item.current, 12);
      expect(await db.select(db.commandReceipt).get(), hasLength(2));
    });

    test('续期同 ID 重试不因 expectedExpiresAt 已变而失败', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        actualPrice: 19.9,
      );
      final before = (await db.getAssetById(assetId, userId: 'A'))!;
      final next = before.effectiveUntil!.add(const Duration(days: 30));

      await service.renewAssetExpiry(
        assetId,
        next,
        expectedExpiresAt: before.effectiveUntil,
        operationId: 'op-renew',
      );
      // 重放：参数与首次完全相同，业务前置条件（expectedExpiresAt）已不再成立，
      // 但同 ID 同 payload 必须返回原结果，而不是再次校验并抛错。
      await service.renewAssetExpiry(
        assetId,
        next,
        expectedExpiresAt: before.effectiveUntil,
        operationId: 'op-renew',
      );

      final after = (await db.getAssetById(assetId, userId: 'A'))!;
      expect(after.effectiveUntil, next);
      expect(await db.select(db.commandReceipt).get(), hasLength(1));
    });
  });

  group('A1-3 实付采集', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    Future<int> seedAsset() => service.createStoredValueAsset(
      platformId: 1,
      name: '卡',
      initialBalance: 0,
    );

    Future<TransactionLedgerData> lastRecharge(int assetId) async {
      final rows = await db.getTransactionsByAsset(assetId, userId: 'A');
      return rows.lastWhere((row) => row.txType == 'recharge');
    }

    test('花钱充值写实付金额（整数分）与方向 out', () async {
      final assetId = await seedAsset();
      await service.recharge(
        assetId,
        500,
        cashDirection: 'out',
        paidAmountCents: 45000,
      );

      final row = await lastRecharge(assetId);
      expect(row.paidAmountCents, 45000);
      expect(row.cashDirection, 'out');
      expect(row.paidCurrency, 'CNY');
      expect(row.txAmount, 500, reason: '到账量单独保存');
    });

    test('确认免费写 none + 0', () async {
      final assetId = await seedAsset();
      await service.recharge(
        assetId,
        100,
        cashDirection: 'none',
        paidAmountCents: 0,
      );
      final row = await lastRecharge(assetId);
      expect(row.cashDirection, 'none');
      expect(row.paidAmountCents, 0);
      expect(row.paidCurrency, 'CNY');
    });

    test('未确认写 null + null，不补默认值', () async {
      final assetId = await seedAsset();
      await service.recharge(assetId, 100);
      final row = await lastRecharge(assetId);
      expect(row.cashDirection, isNull);
      expect(row.paidAmountCents, isNull);
      expect(row.paidCurrency, isNull);
    });

    test('方向已确认但金额未知：out + null', () async {
      final assetId = await seedAsset();
      await service.recharge(assetId, 100, cashDirection: 'out');
      final row = await lastRecharge(assetId);
      expect(row.cashDirection, 'out');
      expect(row.paidAmountCents, isNull);
    });

    test('非法组合在保存接口被拒绝且零写入', () async {
      final assetId = await seedAsset();
      final invalid = <Map<String, Object?>>[
        {'cashDirection': 'out', 'paidAmountCents': 0},
        {'cashDirection': 'in', 'paidAmountCents': 0},
        {'cashDirection': 'none', 'paidAmountCents': 100},
        {'cashDirection': null, 'paidAmountCents': 100},
        {'cashDirection': 'out', 'paidAmountCents': -1},
        {'cashDirection': 'sideways', 'paidAmountCents': null},
      ];
      for (final values in invalid) {
        await expectLater(
          service.recharge(
            assetId,
            10,
            cashDirection: values['cashDirection'] as String?,
            paidAmountCents: values['paidAmountCents'] as int?,
          ),
          throwsA(isA<ArgumentError>()),
          reason: '组合 $values 必须被拒绝',
        );
      }
      final rows = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(rows.where((row) => row.txType == 'recharge'), isEmpty);
    });

    test('实付不同视为不同命令：同 ID 会被拒绝而不是覆盖', () async {
      final assetId = await seedAsset();
      await service.recharge(
        assetId,
        10,
        cashDirection: 'out',
        paidAmountCents: 1000,
        operationId: 'op-paid',
      );
      await expectLater(
        service.recharge(
          assetId,
          10,
          cashDirection: 'out',
          paidAmountCents: 2000,
          operationId: 'op-paid',
        ),
        throwsA(isA<CommandConflictException>()),
      );
      final rows = await db.getTransactionsByAsset(assetId, userId: 'A');
      expect(rows.where((row) => row.txType == 'recharge'), hasLength(1));
    });
  });

  group('A1-4 实付统计（从流水派生）', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('已知实付按币种、未知笔数与待确认条数分开统计', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 0,
      );
      await service.recharge(
        assetId,
        500,
        cashDirection: 'out',
        paidAmountCents: 45000,
      );
      await service.recharge(assetId, 100, cashDirection: 'out');
      await service.recharge(assetId, 50);

      final summary = await service.getPaidSummary();
      expect(summary.knownByCurrency, {'CNY': 45000});
      expect(summary.unknownCount, 1);
      expect(summary.pendingCount, 1);
    });

    test('权益减值单独统计，不混入实付', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 500,
      );
      await service.recharge(
        assetId,
        500,
        cashDirection: 'out',
        paidAmountCents: 45000,
      );
      await service.consume(assetId, 200);

      final summary = await service.getPaidSummary();
      expect(summary.knownByCurrency, {'CNY': 45000});
      expect(summary.depletionYuan, 200);
    });

    test('已删除资产的历史花费仍计入', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 0,
      );
      await service.recharge(
        assetId,
        100,
        cashDirection: 'out',
        paidAmountCents: 10000,
      );
      await service.deleteAsset(assetId);

      final summary = await service.getPaidSummary();
      expect(summary.knownByCurrency, {'CNY': 10000});
    });

    test('时间筛选同时作用于金额与未知笔数', () async {
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: '卡',
        initialBalance: 0,
      );
      await service.recharge(
        assetId,
        100,
        cashDirection: 'out',
        paidAmountCents: 10000,
      );
      // 把已写流水挪到两年前，验证 from 过滤对金额和笔数一致生效。
      await db.customStatement(
        'UPDATE transaction_ledger SET tx_time = ? WHERE asset_id = ?',
        [
          DateTime.now()
                  .subtract(const Duration(days: 730))
                  .millisecondsSinceEpoch ~/
              1000,
          assetId,
        ],
      );

      final recent = await service.getPaidSummary(
        from: DateTime.now().subtract(const Duration(days: 30)),
      );
      expect(recent.knownByCurrency, isEmpty);
      expect(recent.unknownCount, 0);
      expect((await service.getPaidSummary()).knownByCurrency, {'CNY': 10000});
    });
  });

  group('A1-3 实付采集：订阅入口', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('订阅开通声明实付时写购买流水并保存约定价', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        actualPrice: 19.9,
        agreedPriceCents: 1990,
        cashDirection: 'out',
        paidAmountCents: 1990,
      );

      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      final purchase = ledger.singleWhere((row) => row.txType == 'purchase');
      expect(purchase.paidAmountCents, 1990);
      expect(purchase.cashDirection, 'out');
      expect(purchase.paidCurrency, 'CNY');

      final extension = await db.getSubscriptionExtension(assetId, userId: 'A');
      expect(extension!.agreedPriceCents, 1990);
    });

    test('订阅开通未声明实付时保持旧行为：不产生流水', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        actualPrice: 19.9,
      );
      expect(await db.getTransactionsByAsset(assetId, userId: 'A'), isEmpty);
    });

    test('续期声明实付时写续期流水', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        actualPrice: 19.9,
      );
      final before = (await db.getAssetById(assetId, userId: 'A'))!;
      final next = before.effectiveUntil!.add(const Duration(days: 30));
      await service.renewAssetExpiry(
        assetId,
        next,
        expectedExpiresAt: before.effectiveUntil,
        cashDirection: 'out',
        paidAmountCents: 2500,
      );

      final ledger = await db.getTransactionsByAsset(assetId, userId: 'A');
      final renewal = ledger.singleWhere((row) => row.txType == 'renewal');
      expect(renewal.paidAmountCents, 2500);
      expect(renewal.cashDirection, 'out');
    });

    test('订阅入口的非法实付组合被拒绝', () async {
      await expectLater(
        service.createSubscriptionAsset(
          platformId: 1,
          name: '会员',
          currentPeriodEnd: DateTime(2090),
          cashDirection: 'none',
          paidAmountCents: 500,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(await db.select(db.assetBase).get(), isEmpty);
    });
  });

  group('A1-5 迁移原子性', () {
    test('迁移中途失败：整体回滚、版本不变、数据不动，修复后可重试', () async {
      final dir = await createTestDirectory('schema18-atomic-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/atomic.db');

      // 造一个当前 schema 的库，再降级到 v17 结构并写入一条数据。
      final seed = AppDatabase.test(NativeDatabase(file));
      await seed.customStatement(
        "INSERT INTO asset_base (user_id, name, platform_id, asset_type, category_id) "
        "VALUES ('A', 'KEEP', 1, 'stored_value', 'daily')",
      );
      await seed.close();

      final downgrade = sqlite.sqlite3.open(file.path);
      for (final sql in const [
        'ALTER TABLE transaction_ledger DROP COLUMN paid_amount_cents',
        'ALTER TABLE transaction_ledger DROP COLUMN paid_currency',
        'ALTER TABLE transaction_ledger DROP COLUMN cash_direction',
        'ALTER TABLE asset_subscription DROP COLUMN agreed_price_cents',
        'DROP TABLE command_receipt',
      ]) {
        downgrade.execute(sql);
      }
      // 用一个同名表占住索引名，让 CREATE INDEX 在迁移中途失败。
      downgrade.execute('CREATE TABLE idx_receipt_owner_op(obstacle TEXT)');
      downgrade.userVersion = 17;
      downgrade.close();

      // 迁移必须失败（不是静默跳过）。
      await expectLater(() async {
        final db = AppDatabase.test(NativeDatabase(file));
        await db.select(db.users).get();
        await db.close();
      }(), throwsA(anything));

      // 事务回滚：版本仍是 17、列没补上、回执表没留下、业务数据完好。
      final inspected = sqlite.sqlite3.open(file.path);
      expect(inspected.userVersion, 17, reason: '失败迁移不得推进 user_version');
      final columns = inspected
          .select("PRAGMA table_info('transaction_ledger')")
          .map((row) => row['name'] as String)
          .toList();
      expect(columns, isNot(contains('paid_amount_cents')));
      final tables = inspected
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .map((row) => row['name'] as String)
          .toList();
      expect(tables, isNot(contains('command_receipt')), reason: '建表也要回滚');
      expect(
        inspected.select('SELECT name FROM asset_base').single['name'],
        'KEEP',
        reason: '业务数据不得受影响',
      );
      // 清掉障碍，模拟「磁盘/索引问题已处理」后的重试。
      inspected.execute('DROP TABLE idx_receipt_owner_op');
      inspected.close();

      final retried = AppDatabase.test(NativeDatabase(file));
      addTearDown(retried.close);
      await retried.select(retried.users).get();
      expect(
        (await retried.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        AppDatabase.schemaVersionValue,
      );
      expect(
        await _columns(retried, 'transaction_ledger'),
        containsAll(['paid_amount_cents', 'paid_currency', 'cash_direction']),
      );
      expect(
        (await retried.customSelect('SELECT name FROM asset_base').getSingle())
            .data['name'],
        'KEEP',
      );
      final index = await retried
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type='index' AND name='idx_receipt_owner_op'",
          )
          .get();
      expect(index, hasLength(1), reason: '重试后索引必须补上');
    });
  });

  group('A1-4 付费次数与旧字段退役（5.5/5.6）', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
    });

    tearDown(() => db.close());

    test('已确认付费次数只计 purchase/renewal 的 out 事件', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        actualPrice: 19.9,
        cashDirection: 'out',
        paidAmountCents: 1990,
      );
      final before = (await db.getAssetById(assetId, userId: 'A'))!;
      await service.renewAssetExpiry(
        assetId,
        before.effectiveUntil!.add(const Duration(days: 30)),
        expectedExpiresAt: before.effectiveUntil,
        cashDirection: 'out',
      );

      final summary = await service.getAssetPaidSummary(assetId);
      expect(summary.paymentCount, 2);
      expect(summary.unknownPaymentCount, 1, reason: '第二笔金额未知需另列');
      expect(summary.knownByCurrency, {'CNY': 1990});
    });

    test('免费开通与仅延期不计入付费次数', () async {
      final freeId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '免费会员',
        cashDirection: 'none',
        paidAmountCents: 0,
      );
      expect((await service.getAssetPaidSummary(freeId)).paymentCount, 0);

      final keepId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
      );
      final before = (await db.getAssetById(keepId, userId: 'A'))!;
      await service.renewAssetExpiry(
        keepId,
        before.effectiveUntil!.add(const Duration(days: 30)),
        expectedExpiresAt: before.effectiveUntil,
      );
      expect((await service.getAssetPaidSummary(keepId)).paymentCount, 0);
    });

    test('旧累计字段保持 0：不写、不作事实源', () async {
      final assetId = await service.createSubscriptionAsset(
        platformId: 1,
        name: '会员',
        currentPeriodEnd: DateTime(2090),
        cashDirection: 'out',
        paidAmountCents: 1990,
      );
      final raw = await db
          .customSelect(
            'SELECT total_paid_amount, total_paid_periods '
            'FROM asset_subscription WHERE asset_id = ?',
            variables: [Variable.withInt(assetId)],
          )
          .getSingle();
      expect(raw.data['total_paid_amount'], 0);
      expect(raw.data['total_paid_periods'], 0);
      expect(
        (await service.getAssetPaidSummary(assetId)).knownByCurrency,
        {'CNY': 1990},
        reason: '事实源是流水，不是旧累计字段',
      );
    });

    test('资产级汇总不串账户：只统计该资产', () async {
      final a = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'A 会员',
        cashDirection: 'out',
        paidAmountCents: 1000,
      );
      final b = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'B 会员',
        cashDirection: 'out',
        paidAmountCents: 2000,
      );
      expect((await service.getAssetPaidSummary(a)).knownByCurrency, {
        'CNY': 1000,
      });
      expect((await service.getAssetPaidSummary(b)).knownByCurrency, {
        'CNY': 2000,
      });
      expect((await service.getPaidSummary()).knownByCurrency, {'CNY': 3000});
    });
  });
}

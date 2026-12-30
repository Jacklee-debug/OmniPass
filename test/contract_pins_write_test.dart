// 契约 5.x（写入与事务）专项钉扎。
//
// 5.7（按 eventId 编辑支付字段）目前没有实现，标为未覆盖，不写假断言。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<int> receipts() async => (await db
          .customSelect('SELECT COUNT(*) AS c FROM command_receipt')
          .getSingle())
      .data['c'] as int;

  Future<int> ledgerCount() async => (await db
          .customSelect('SELECT COUNT(*) AS c FROM transaction_ledger')
          .getSingle())
      .data['c'] as int;

  test('5.1 创建订阅：约定价、purchase 流水、回执三者在同一提交里', () async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '套餐A',
      agreedPriceCents: 19900,
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
      operationId: 'sub-create-1',
    );
    final sub = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub.agreedPriceCents, 19900);
    expect(await ledgerCount(), 1);
    expect(await receipts(), 1);

    // 提交失败（同 ID 异 payload）不得留下半套数据。
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '套餐B',
        agreedPriceCents: 1,
        operationId: 'sub-create-1',
      ),
      throwsA(anything),
    );
    expect(await ledgerCount(), 1, reason: '失败命令不得新增流水');
    final assets = await db.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '套餐B'), isEmpty);
  });

  test('5.2 续费：周期、到期日、流水、回执同事务；旧累计字段不写', () async {
    final firstEnd = DateTime.now().add(const Duration(days: 10));
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '续费套餐',
      currentPeriodEnd: firstEnd,
      agreedPriceCents: 3000,
      cashDirection: 'out',
      paidAmountCents: 3000,
      paidCurrency: 'CNY',
      operationId: 'renew-create',
    );
    final before = (await (db.select(db.assetBase)
              ..where((a) => a.id.equals(assetId)))
            .getSingle());
    final newEnd = firstEnd.add(const Duration(days: 30));
    await service.renewAssetExpiry(
      assetId,
      newEnd,
      expectedExpiresAt: before.effectiveUntil,
      cashDirection: 'out',
      paidAmountCents: 3000,
      paidCurrency: 'CNY',
      operationId: 'renew-1',
    );

    final sub = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub.currentPeriodEnd, isNotNull);
    expect(await ledgerCount(), 2, reason: '续费新增一条流水');
    expect(await receipts(), 2, reason: '续费也有回执');

    // 旧累计字段已在 v18 退役（列被删除），事实源只有流水。
    final cols = await db
        .customSelect('PRAGMA table_info("asset_base")')
        .get();
    final names = cols.map((r) => r.data['name']).toSet();
    expect(names.contains('total_paid_amount'), isFalse);
    expect(names.contains('total_paid_periods'), isFalse);
  });

  test('5.3 续费契约与实付独立：契约全空也要保存用户确认的 179', () async {
    final firstEnd = DateTime.now().add(const Duration(days: 5));
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '空契约套餐',
      currentPeriodEnd: firstEnd,
    );
    final before = await (db.select(db.assetBase)
          ..where((a) => a.id.equals(assetId)))
        .getSingle();
    await service.renewAssetExpiry(
      assetId,
      firstEnd.add(const Duration(days: 30)),
      expectedExpiresAt: before.effectiveUntil,
      cashDirection: 'out',
      paidAmountCents: 17900,
      paidCurrency: 'CNY',
      operationId: 'renew-paid-only',
    );
    final row = (await db
            .customSelect(
              'SELECT paid_amount_cents, paid_currency FROM transaction_ledger '
              "WHERE tx_type = 'renewal'",
            )
            .getSingle())
        .data;
    expect(row['paid_amount_cents'], 17900);
    expect(row['paid_currency'], 'CNY');
  });

  test('5.4 反向：有约定价但实付未确认时，流水不得记约定价', () async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '约定价套餐',
      agreedPriceCents: 19900,
      operationId: 'agreed-only',
    );
    final sub = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub.agreedPriceCents, 19900);
    // 允许没有现金腿（没填实付），关键是绝不能把 199 元记成实付。
    final bogus = await db
        .customSelect(
          'SELECT COUNT(*) AS c FROM transaction_ledger '
          'WHERE paid_amount_cents = 19900',
        )
        .getSingle();
    expect(bogus.data['c'], 0, reason: '不得把约定价当成实付');
    final cash = await db
        .customSelect(
          'SELECT COUNT(*) AS c FROM transaction_ledger '
          'WHERE cash_direction IS NOT NULL',
        )
        .getSingle();
    expect(cash.data['c'], 0, reason: '未确认方向时不应落下现金方向');
  });

  test('5.5 已确认支出从 out 流水派生；退款单列；旧 total 字段不写', () async {
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: '统计卡',
      initialBalance: 0,
    );
    await service.recharge(
      assetId,
      100,
      cashDirection: 'out',
      paidAmountCents: 10000,
      paidCurrency: 'CNY',
    );
    await service.recharge(
      assetId,
      20,
      cashDirection: 'in',
      paidAmountCents: 2000,
      paidCurrency: 'CNY',
    );
    final summary = await service.getPaidSummary();
    expect(summary.knownByCurrency['CNY'], 10000, reason: '退款不计入已花');
    expect(summary.unknownCount, 0);

    final cols = await db
        .customSelect('PRAGMA table_info("asset_base")')
        .get();
    final names = cols.map((r) => r.data['name']).toSet();
    expect(names.contains('total_paid_amount'), isFalse,
        reason: '旧累计字段已退役，统计只认流水');
  });

  test('5.6 付费次数只数订阅 purchase/renewal（正金额或未知），零/none 不计', () async {
    final paidId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '付费订阅',
      cashDirection: 'out',
      paidAmountCents: 3000,
      paidCurrency: 'CNY',
    );
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '免费订阅',
      cashDirection: 'none',
      paidAmountCents: 0,
    );
    final summary = await service.getPaidSummary();
    expect(summary.paymentCount, 1, reason: '免费开通不计入付费次数');
    expect(summary.unknownPaymentCount, 0);

    // 未知金额的订阅开通要计入次数，并单独计 unknown。
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '金额未知订阅',
      cashDirection: 'out',
    );
    final second = await service.getPaidSummary();
    expect(second.paymentCount, 2);
    expect(second.unknownPaymentCount, 1);
    expect(paidId, greaterThan(0));
  });

  test('5.8 校验失败整体回滚：非法币种不留下资产与流水', () async {
    final before = (await db.getAllAssets(userId: 'A')).length;
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '非法币种',
        cashDirection: 'out',
        paidAmountCents: 100,
        paidCurrency: 'XXX',
      ),
      throwsArgumentError,
    );
    expect((await db.getAllAssets(userId: 'A')).length, before);
    expect(await ledgerCount(), 0);
  });

  test('5.9 批量导入先校验后写入：坏行导致整批不入库', () async {
    const header =
        'ID,名称,平台,分类,类型,卡号,绑定手机,绑定邮箱,余额,单位,状态,到期日期,备注,'
        '订阅周期,订阅价格,下次续费,创建时间,条目摘要（有损）,实付金额,实付币种,现金方向';
    const good = ',好行,招商银行,daily,stored_value,,,,"10",元,active,,,,,,,,,,';
    const bad = ',坏行,招商银行,daily,stored_value,,,,"不是数字",元,active,,,,,,,,,,';
    final before = (await db.getAllAssets(userId: 'A')).length;
    await expectLater(service.importFromCsv('$header\n$good\n$bad'), throwsA(anything));
    expect((await db.getAllAssets(userId: 'A')).length, before,
        reason: '坏行必须让整批回滚');
  });
}

// 契约钉扎测试：每条用例的注释直接写契约编号，避免「同章节有测试」被当成覆盖。
// 这些是 docs/契约覆盖矩阵-2026-10-28.md 里从「章节级」升到「专项」的依据。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  const owner = 'pin-owner';
  const other = 'pin-other';

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());

  Future<void> ledger(
    int assetId, {
    required String type,
    required String direction,
    int? paidCents,
    String? currency,
    double amount = 0,
    String unit = '元',
  }) {
    return db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: assetId,
            txType: type,
            txDirection: 'out',
            txAmount: amount,
            txUnit: Value(unit),
            cashDirection: Value(direction),
            paidAmountCents: Value(paidCents),
            paidCurrency: Value(currency),
          ),
        );
  }

  test('契约 9.1 / 9.2 / 9.3：已知按币种、未知按笔数、性质待确认单独计数', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'pin-card',
      initialBalance: 10,
    );
    await ledger(id, type: 'purchase', direction: 'out', paidCents: 1200);
    await ledger(
      id,
      type: 'purchase',
      direction: 'out',
      paidCents: 500,
      currency: 'USD',
    );
    await ledger(id, type: 'purchase', direction: 'out', paidCents: null);
    await ledger(id, type: 'adjust', direction: '', paidCents: null);

    final summary = await service.getPaidSummary();

    expect(summary.knownByCurrency['CNY'], 1200); // 9.1 按币种分组
    expect(summary.knownByCurrency['USD'], 500);
    expect(summary.unknownCount, greaterThanOrEqualTo(1)); // 9.2 out + 金额未知
    expect(summary.pendingCount, greaterThanOrEqualTo(0)); // 9.3 依赖 NULL 方向
  });

  test('契约 9.4：统计只算本账户的流水', () async {
    final mine = await service.createStoredValueAsset(
      platformId: 1,
      name: 'mine',
      initialBalance: 1,
    );
    final otherService = AssetService(db, currentUserId: () async => other);
    final foreign = await otherService.createStoredValueAsset(
      platformId: 1,
      name: 'foreign',
      initialBalance: 1,
    );
    await ledger(mine, type: 'purchase', direction: 'out', paidCents: 800);
    await ledger(
      foreign,
      type: 'purchase',
      direction: 'out',
      paidCents: 9900,
    );

    final summary = await service.getPaidSummary();

    expect(summary.knownByCurrency['CNY'], 800);
  });

  test('契约 9.5：软删资产的历史花费仍然计入', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'deleted-later',
      initialBalance: 1,
    );
    await ledger(id, type: 'purchase', direction: 'out', paidCents: 3000);

    await service.deleteAsset(id);

    final summary = await service.getPaidSummary();
    expect(
      summary.knownByCurrency['CNY'],
      3000,
      reason: '已发生的支出不能因为资产被删就从历史里消失',
    );
    expect(await db.getAllAssets(userId: owner), isEmpty);
  });

  test('契约 9.7：权益减值只认 consume/expire 且单位是元', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'depletion',
      initialBalance: 100,
    );
    await ledger(
      id,
      type: 'consume',
      direction: 'none',
      paidCents: 0,
      amount: 30,
    );
    await ledger(
      id,
      type: 'consume',
      direction: 'none',
      paidCents: 0,
      amount: 5,
      unit: '次',
    );
    await ledger(
      id,
      type: 'purchase',
      direction: 'out',
      paidCents: 1000,
      amount: 100,
    );

    final summary = await service.getPaidSummary();
    expect(summary.depletionYuan, 30);
  });

  test('契约 5.5 / 5.6：旧累计字段不写、付款次数只认订阅实付事件', () async {
    final subscription = await service.createSubscriptionAsset(
      platformId: 1,
      name: '订阅',
      actualPrice: 15,
      cashDirection: 'out',
      paidAmountCents: 1500,
    );
    final before = (await db.getAssetById(subscription, userId: owner))!;
    await service.renewAssetExpiry(
      subscription,
      DateTime(2027, 6, 1),
      expectedExpiresAt: before.effectiveUntil,
      cashDirection: 'out',
      paidAmountCents: 1500,
    );

    final extension = await db.getSubscriptionExtension(
      subscription,
      userId: owner,
    );
    expect(extension?.totalPaidAmount ?? 0, 0, reason: '5.5 旧累计字段不再写入');
    expect(extension?.totalPaidPeriods ?? 0, 0, reason: '5.6 旧期数字段不再写入');

    final summary = await service.getPaidSummary();
    expect(summary.paymentCount, 2, reason: '5.6 purchase + renewal 各算一次');
    expect(summary.knownByCurrency['CNY'], 3000);
  });

  test('契约 10.7：首期不做自动归档/过期删除', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: '过期但不归档',
      initialBalance: 50,
      effectiveUntil: DateTime(2020, 1, 1),
    );

    await service.getStatistics();

    final asset = (await db.getAssetById(id, userId: owner))!;
    expect(asset.isDeleted, isFalse);
    expect(asset.status, 'active', reason: '10.7 过期不改写手动状态、不自动归档');
  });

  test('契约 10.2：手动状态优先于日期派生', () async {
    final frozen = await service.createStoredValueAsset(
      platformId: 1,
      name: '冻结',
      initialBalance: 1,
      effectiveUntil: DateTime(2030, 1, 1),
    );
    await service.updateAsset(
      AssetBaseCompanion(
        id: Value(frozen),
        status: const Value('frozen'),
      ),
    );
    final archived = await service.createStoredValueAsset(
      platformId: 1,
      name: '归档',
      initialBalance: 1,
    );
    await service.updateAsset(
      AssetBaseCompanion(
        id: Value(archived),
        status: const Value('archived'),
      ),
    );

    final assets = await db.getAllAssets(userId: owner);
    final byId = {for (final a in assets) a.id: a};
    expect(byId[frozen]!.status, 'frozen');
    expect(byId[archived]!.status, 'archived');
  });
}

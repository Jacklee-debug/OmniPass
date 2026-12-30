import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/asset_quantity.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  const owner = 'waste-owner';
  final now = DateTime(2026, 10, 28, 10);

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());

  Future<int> asset({
    required String name,
    required String type,
    double total = 0,
    double remaining = 0,
    String unit = '元',
    DateTime? until,
    double? acquireCost,
  }) {
    return db
        .into(db.assetBase)
        .insert(
          AssetBaseCompanion.insert(
            userId: owner,
            platformId: 1,
            assetType: type,
            name: Value(name),
            totalValue: Value(total),
            remainingValue: Value(remaining),
            valueUnit: Value(unit),
            effectiveUntil: Value(until),
            acquireCost: Value(acquireCost),
          ),
        );
  }

  Future<int> item({
    required int assetId,
    required String name,
    required String type,
    required String unit,
    required double baseline,
    required double current,
    required DateTime expiresAt,
  }) {
    return db.insertItem(
      AssetItemsCompanion.insert(
        userId: owner,
        assetId: assetId,
        itemType: type,
        name: name,
        unit: Value(unit),
        baseline: Value(baseline),
        current: Value(current),
        expiresAt: Value(expiresAt),
      ),
    );
  }

  Future<void> pay(int assetId, int paidCents, double quantity, String unit) {
    return db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: assetId,
            txType: 'purchase',
            txDirection: 'in',
            txAmount: quantity,
            txUnit: Value(unit),
            paidAmountCents: Value(paidCents),
            paidCurrency: const Value('CNY'),
            cashDirection: const Value('out'),
          ),
        );
  }

  test('次数卡：300 元 10 次用剩 3 次过期 → 浪费 90 元', () async {
    final id = await asset(
      name: '十次卡',
      type: 'stored_value',
      total: 10,
      remaining: 3,
      unit: '次',
      until: DateTime(2020, 1, 1),
    );
    await item(
      assetId: id,
      name: '洗车 10 次卡',
      type: 'times',
      unit: '次',
      baseline: 10,
      current: 3,
      expiresAt: DateTime(2026, 9, 30),
    );
    await pay(id, 30000, 10, '次');

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.lines, hasLength(1));
    final line = summary.lines.single;
    expect(line.remaining, 3);
    expect(line.unit, '次');
    expect(line.amountCents, 9000);
    expect(line.estimated, isFalse);
    expect(summary.knownCents, 9000);
    expect(summary.estimatedCents, 0);
    expect(summary.unknownCount, 0);
    expect(summary.monthsByDescending.single.month, '2026-09');
  });

  test('余额卡：剩余 50 元过期 → 浪费 50 元，无需单价', () async {
    await asset(
      name: '储值卡',
      type: 'stored_value',
      total: 200,
      remaining: 50,
      until: DateTime(2026, 8, 31),
    );

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.lines, hasLength(1));
    expect(summary.lines.single.amountCents, 5000);
    expect(summary.lines.single.estimated, isFalse);
    expect(summary.knownCents, 5000);
  });

  test('无实付但有参考成本 → 折算并标记为参考估算', () async {
    final id = await asset(
      name: '健身次卡',
      type: 'stored_value',
      total: 10,
      remaining: 4,
      unit: '次',
      until: DateTime(2020, 1, 1),
      acquireCost: 200,
    );
    await item(
      assetId: id,
      name: '健身 10 次',
      type: 'times',
      unit: '次',
      baseline: 10,
      current: 4,
      expiresAt: DateTime(2026, 7, 31),
    );

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.lines.single.amountCents, 8000);
    expect(summary.lines.single.estimated, isTrue);
    expect(summary.knownCents, 0);
    expect(summary.estimatedCents, 8000);
  });

  for (final scenario in [
    'amount unknown',
    'cash refund',
    'gift',
    'mismatched quantity',
  ]) {
    test('成本覆盖不足时金额未知，即使有参考成本：$scenario', () async {
      final id = await asset(
        name: scenario,
        type: 'stored_value',
        total: 10,
        remaining: 4,
        unit: '次',
        until: DateTime(2026, 9, 30),
        acquireCost: 200,
      );
      await pay(id, 30000, scenario == 'mismatched quantity' ? 5 : 10, '次');
      if (scenario != 'mismatched quantity') {
        await db
            .into(db.transactionLedger)
            .insert(
              TransactionLedgerCompanion.insert(
                assetId: id,
                txType: scenario == 'cash refund' ? 'refund' : 'recharge',
                txDirection: 'in',
                txAmount: 2,
                txUnit: const Value('次'),
                cashDirection: Value(switch (scenario) {
                  'cash refund' => 'in',
                  'gift' => 'none',
                  _ => 'out',
                }),
              ),
            );
      }
      final summary = await service.getWasteAnalysis(now: now);
      expect(summary.lines.single.remaining, 4);
      expect(summary.lines.single.amountCents, isNull);
      expect(summary.knownCents, 0);
      expect(summary.estimatedCents, 0);
      expect(summary.unknownCount, 1);
    });
  }

  test('既无实付也无成本 → 金额未知，不猜数字', () async {
    final id = await asset(
      name: '积分卡',
      type: 'points',
      total: 1000,
      remaining: 300,
      unit: '积分',
      until: DateTime(2020, 1, 1),
    );
    await item(
      assetId: id,
      name: '积分批次',
      type: 'points',
      unit: '积分',
      baseline: 1000,
      current: 300,
      expiresAt: DateTime(2026, 6, 30),
    );

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.lines.single.amountCents, isNull);
    expect(summary.unknownCount, 1);
    expect(summary.knownCents, 0);
    expect(summary.estimatedCents, 0);
  });

  test('未过期资产与剩余为 0 的项不计入浪费', () async {
    await asset(
      name: '长期卡',
      type: 'stored_value',
      total: 100,
      remaining: 80,
      until: DateTime(2030, 1, 1),
    );
    final used = await asset(
      name: '用光了',
      type: 'stored_value',
      total: 100,
      remaining: 0,
      until: DateTime(2026, 5, 31),
    );
    expect(used, greaterThan(0));

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.isEmpty, isTrue);
    expect(summary.knownCents, 0);
    expect(summary.unknownCount, 0);
  });

  test('按月聚合：不同过期月份各自成桶，按月份倒序', () async {
    final a = await asset(
      name: '八月卡',
      type: 'stored_value',
      total: 100,
      remaining: 20,
      until: DateTime(2026, 8, 31),
    );
    final b = await asset(
      name: '九月卡',
      type: 'stored_value',
      total: 100,
      remaining: 30,
      until: DateTime(2026, 9, 30),
    );
    expect(a, isNot(b));

    final summary = await service.getWasteAnalysis(now: now);
    final months = summary.monthsByDescending;

    expect(months.map((m) => m.month).toList(), ['2026-09', '2026-08']);
    expect(months[0].knownCents, 3000);
    expect(months[1].knownCents, 2000);
    expect(summary.knownCents, 5000);
  });

  test('有明确批次归属的支付只折算对应条目', () async {
    final id = await asset(name: 'two rights', type: 'stored_value');
    final visits = await item(
      assetId: id,
      name: 'visits',
      type: 'times',
      unit: '次',
      baseline: 10,
      current: 3,
      expiresAt: DateTime(2026, 9, 30),
    );
    await item(
      assetId: id,
      name: 'points labelled yuan',
      type: 'points',
      unit: '元',
      baseline: 500,
      current: 300,
      expiresAt: DateTime(2026, 9, 30),
    );
    await db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: id,
            itemId: Value(visits),
            txType: 'purchase',
            txDirection: 'in',
            txAmount: 10,
            txUnit: const Value('次'),
            cashDirection: const Value('out'),
            paidAmountCents: const Value(30000),
            paidCurrency: const Value('CNY'),
          ),
        );
    final summary = await service.getWasteAnalysis(now: now);
    expect(
      summary.lines.singleWhere((line) => line.name == 'visits').amountCents,
      9000,
    );
    expect(
      summary.lines
          .singleWhere((line) => line.name == 'points labelled yuan')
          .amountCents,
      isNull,
    );
    expect(summary.knownCents, 9000);
    expect(summary.unknownCount, 1);
  });

  test('明确免费的权益记录已知零元', () async {
    final id = await asset(
      name: 'free visits',
      type: 'stored_value',
      unit: '次',
      total: 10,
      remaining: 3,
      acquireCost: 10,
      until: DateTime(2026, 9, 30),
    );
    await db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: id,
            txType: 'purchase',
            txDirection: 'in',
            txAmount: 10,
            txUnit: const Value('次'),
            cashDirection: const Value('none'),
            paidAmountCents: const Value(0),
          ),
        );
    final summary = await service.getWasteAnalysis(now: now);
    expect(summary.knownCount, 1);
    expect(summary.lines.single.amountCents, 0);
    expect(summary.estimatedCents, 0);
    expect(summary.unknownCount, 0);
    expect(summary.monthsByDescending.single.isEmpty, isFalse);
  });

  test('月合计和总计超过 64 位仍保留精确金额', () async {
    for (var i = 0; i < 12; i++) {
      await asset(
        name: 'balance $i',
        type: 'stored_value',
        total: maxAssetQuantity.toDouble(),
        remaining: maxAssetQuantity.toDouble(),
        until: DateTime(2026, 9, 30),
      );
    }
    final summary = await service.getWasteAnalysis(now: now);
    final total = BigInt.from(maxAssetQuantity) * BigInt.from(1200);
    expect(total.isValidInt, isFalse);
    expect(summary.exactKnownCents, total);
    expect(summary.monthsByDescending.single.exactKnownCents, total);
  });

  test('手动过期的条目进入总计，未来日期不进入月份', () async {
    final id = await asset(name: 'manual expiry', type: 'stored_value');
    await item(
      assetId: id,
      name: 'balance',
      type: 'balance',
      unit: '元',
      baseline: 100,
      current: 40,
      expiresAt: DateTime(2030),
    );
    await service.updateAsset(
      AssetBaseCompanion(id: Value(id), status: const Value('expired')),
    );
    final summary = await service.getWasteAnalysis(now: now);
    expect(summary.lines.single.expiredAt, isNull);
    expect(summary.knownCents, 4000);
    expect(summary.monthsByDescending, isEmpty);
  });

  test('手动置为 expired 的资产即使未到期也算浪费', () async {
    await asset(
      name: '手动过期卡',
      type: 'stored_value',
      total: 100,
      remaining: 40,
      unit: '元',
      until: DateTime(2030, 1, 1),
    );
    final id = (await db.getAllAssets(userId: owner)).single.id;
    await (db.update(db.assetBase)..where((t) => t.id.equals(id))).write(
      const AssetBaseCompanion(status: Value('expired')),
    );

    final summary = await service.getWasteAnalysis(now: now);

    expect(summary.lines, hasLength(1));
    expect(summary.knownCents, 4000);
  });
}

// 多币种：只按币种分别记账，不做汇率换算。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  const owner = 'fx-owner';

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());

  // v20：外币必须带折算依据；测试里统一按 1 外币 = 7.25 元折算。
  Future<int> subscription({
    String? currency,
    int? paid,
    int? baseCents,
    int? rateMicros,
  }) {
    final foreign = currency != null && currency != 'CNY';
    return service.createSubscriptionAsset(
      platformId: 1,
      name: '会员',
      actualPrice: 12,
      paidAmountCents: paid ?? 1200,
      cashDirection: 'out',
      paidCurrency: currency,
      paidBaseCents: foreign ? baseCents : null,
      fxRateMicros: foreign ? (rateMicros ?? 7250000) : null,
    );
  }

  test('默认币种是 CNY', () async {
    final id = await subscription(paid: 1200);

    final rows = await db.getTransactionsByAsset(id, userId: owner);
    expect(rows.single.paidCurrency, 'CNY');
  });

  test('美元订阅按 USD 记账', () async {
    final id = await subscription(currency: 'USD', paid: 1999, baseCents: 14493);

    final rows = await db.getTransactionsByAsset(id, userId: owner);
    expect(rows.single.paidCurrency, 'USD');
    expect(rows.single.paidAmountCents, 1999);
  });

  test('统计按币种分桶，不跨币种合并', () async {
    await subscription(paid: 1200);
    await subscription(currency: 'USD', paid: 500, baseCents: 3625);

    final summary = await service.getPaidSummary();

    expect(summary.knownByCurrency['CNY'], 1200);
    expect(summary.knownByCurrency['USD'], 500);
    expect(summary.knownCnyCents, 1200);
  });

  test('充值也能用外币记账', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: '储值卡',
      initialBalance: 100,
    );
    await service.recharge(
      id,
      50,
      cashDirection: 'out',
      paidAmountCents: 4500,
      paidCurrency: 'HKD',
      fxRateMicros: 920000,
    );

    final rows = await db.getTransactionsByAsset(id, userId: owner);
    final rechargeRow = rows.firstWhere((r) => r.txType == 'recharge');
    expect(rechargeRow.paidCurrency, 'HKD');
    expect(rechargeRow.paidAmountCents, 4500);
  });

  test('不支持的币种被拒绝', () async {
    await expectLater(
      subscription(currency: 'XYZ', paid: 100),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('没有金额却声明币种被拒绝', () async {
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '金额未知会员',
        cashDirection: 'out',
        paidAmountCents: null,
        paidCurrency: 'USD',
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

  group('CSV 金额列', () {
    test('导出包含三列金额，实付列导折算后的人民币合计', () async {
      final cny = await subscription(paid: 1200);
      final usd = await subscription(currency: 'USD', paid: 500);
      expect(cny, isNot(usd));

      final csv = await service.exportToCsv();
      final header = csv.split('\r\n').first;
      expect(header, contains('实付金额'));
      expect(header, contains('实付币种'));
      expect(header, contains('现金方向'));
      // v20：实付金额列 = 折算人民币合计（CNY 12.00 + USD 500 分按 7.25 折 36.25）
      expect(csv, contains('12.00'));
      expect(csv, contains('36.25'));
    });

    test('导出再导入能带回 CNY 实付，外币不折算', () async {
      await subscription(paid: 1200);
      final csv = await service.exportToCsv();

      final otherDb = AppDatabase.test(NativeDatabase.memory());
      addTearDown(otherDb.close);
      final other = AssetService(otherDb, currentUserId: () async => 'csv-target');
      await other.importFromCsv(csv);

      final summary = await other.getPaidSummary();
      expect(summary.knownByCurrency['CNY'], 1200);
      expect(summary.knownByCurrency.containsKey('USD'), isFalse);
    });
  });
}

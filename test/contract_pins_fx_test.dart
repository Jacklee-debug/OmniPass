// 契约 v20：本位币折算（paid_base_cents / fx_rate_micros）。
import 'package:drift/drift.dart' show OrderingTerm;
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

  Future<TransactionLedgerData> lastEvent() async =>
      (await (db.select(db.transactionLedger)..orderBy([(t) => OrderingTerm.desc(t.id)])).get())
          .first;

  test('人民币付款：折算额等于原金额，汇率记 1.0', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '人民币订阅',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
    );
    final row = await lastEvent();
    expect(row.paidBaseCents, 19900);
    expect(row.fxRateMicros, 1000000);
  });

  test('外币付款 + 汇率：自动算折算额，两者都存', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '港币订阅',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'HKD',
      fxRateMicros: 920000, // 1 HKD = 0.92 CNY
    );
    final row = await lastEvent();
    expect(row.paidCurrency, 'HKD');
    expect(row.paidAmountCents, 19900);
    expect(row.paidBaseCents, 18308);
    expect(row.fxRateMicros, 920000);
  });

  test('外币只填折算额：反算汇率留痕', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '美元订阅',
      cashDirection: 'out',
      paidAmountCents: 10000,
      paidCurrency: 'USD',
      paidBaseCents: 72500,
    );
    final row = await lastEvent();
    expect(row.paidBaseCents, 72500);
    expect(row.fxRateMicros, 7250000);
  });

  test('外币两者都不填：拒绝保存（统计不能出现假数字）', () async {
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '无折算订阅',
        cashDirection: 'out',
        paidAmountCents: 9900,
        paidCurrency: 'USD',
      ),
      throwsArgumentError,
    );
    final assets = await db.getAllAssets(userId: 'A');
    expect(assets, isEmpty);
  });

  test('外币金额 0 被拒（0 只能表示人民币下的确认免费）', () async {
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '零元外币',
        cashDirection: 'none',
        paidAmountCents: 0,
        paidCurrency: 'USD',
      ),
      throwsArgumentError,
    );
  });

  test('人民币付款乱填折算额被拒', () async {
    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '人民币错折算',
        cashDirection: 'out',
        paidAmountCents: 1000,
        paidCurrency: 'CNY',
        paidBaseCents: 2000,
      ),
      throwsArgumentError,
    );
  });

  test('统计：人民币合计 = 各笔折算额之和', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '人民币订阅',
      cashDirection: 'out',
      paidAmountCents: 10000,
      paidCurrency: 'CNY',
    );
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '港币订阅',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'HKD',
      fxRateMicros: 920000,
    );
    final summary = await service.getPaidSummary();
    expect(summary.knownByCurrency['CNY'], 10000);
    expect(summary.knownByCurrency['HKD'], 19900);
    expect(summary.baseTotalCents, 28308, reason: '10000 + 18308');
    expect(summary.unconvertedCount, 0);
  });

  test('编辑支付：外币改人民币时折算额自动跟随', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '港币转人民币',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'HKD',
      fxRateMicros: 920000,
    );
    final event = await lastEvent();
    await service.updatePaymentEvent(
      event.id,
      paidCurrency: 'CNY',
      paidAmountCents: 18300,
    );
    final row = await lastEvent();
    expect(row.paidCurrency, 'CNY');
    expect(row.paidBaseCents, 18300);
    expect(row.fxRateMicros, 1000000);
  });

  test('编辑支付：人民币改外币但没填折算 → 拒绝', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '人民币改外币',
      cashDirection: 'out',
      paidAmountCents: 10000,
      paidCurrency: 'CNY',
    );
    final event = await lastEvent();
    await expectLater(
      service.updatePaymentEvent(event.id, paidCurrency: 'USD'),
      throwsArgumentError,
    );
    final row = await lastEvent();
    expect(row.paidCurrency, 'CNY');
    expect(row.paidBaseCents, 10000);
  });
}

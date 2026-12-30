// 契约 3.x（现金方向 × 实付金额）服务层钉扎。
//
// 2026-10-29 契约已修订：0 = 确认免费，唯一写法是 none + 0；
// 金额为 null 时币种必须为空（见契约总表 3.5 / 3.7 / 3.8 / 3.12）。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  late int assetId;

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: '测试储值卡',
      initialBalance: 100,
    );
  });
  tearDown(() => db.close());

  Future<Map<String, dynamic>> lastLedger() async {
    final rows = await db
        .customSelect(
          'SELECT cash_direction, paid_amount_cents, paid_currency '
          'FROM transaction_ledger ORDER BY id DESC LIMIT 1',
        )
        .get();
    return rows.single.data;
  }

  group('合法组合 3.1–3.4 / 3.6', () {
    test('3.1 性质待确认：null + null', () async {
      await service.recharge(assetId, 10);
      final row = await lastLedger();
      expect(row['cash_direction'], isNull);
      expect(row['paid_amount_cents'], isNull);
      expect(row['paid_currency'], isNull);
    });

    test('3.2 明确无现金事件：none + null', () async {
      await service.recharge(assetId, 10, cashDirection: 'none');
      final row = await lastLedger();
      expect(row['cash_direction'], 'none');
      expect(row['paid_amount_cents'], isNull);
    });

    test('3.3 确定支出但金额未知：out + null', () async {
      await service.recharge(assetId, 10, cashDirection: 'out');
      final row = await lastLedger();
      expect(row['cash_direction'], 'out');
      expect(row['paid_amount_cents'], isNull);
    });

    test('3.4 确定回流但金额未知：in + null', () async {
      await service.recharge(assetId, 10, cashDirection: 'in');
      expect((await lastLedger())['cash_direction'], 'in');
    });

    test('3.6 确定回流 N：in + 100 分', () async {
      await service.recharge(
        assetId,
        10,
        cashDirection: 'in',
        paidAmountCents: 100,
        paidCurrency: 'CNY',
      );
      final row = await lastLedger();
      expect(row['cash_direction'], 'in');
      expect(row['paid_amount_cents'], 100);
      expect(row['paid_currency'], 'CNY');
    });
  });

  group('非法组合 3.7', () {
    test('none + 有值被拒绝', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'none', paidAmountCents: 100),
        throwsArgumentError,
      );
    });

    test('null + 有值被拒绝（性质未定不能带金额）', () async {
      await expectLater(
        service.recharge(assetId, 10, paidAmountCents: 100),
        throwsArgumentError,
      );
    });

    test('未知方向被拒绝', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'sideways'),
        throwsArgumentError,
      );
    });

    test('负数金额被拒绝', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'out', paidAmountCents: -1),
        throwsArgumentError,
      );
    });
  });

  group('3.9–3.11 撤销方向不能夹带金额', () {
    test('先记 out + 100，再把方向撤销为 null 且保留金额 → 提交被拒', () async {
      await service.recharge(
        assetId,
        10,
        cashDirection: 'out',
        paidAmountCents: 100,
        paidCurrency: 'CNY',
      );
      // 撤销方向：direction 置空但金额仍在 —— 服务层必须拒绝，不能静默降级。
      await expectLater(
        service.recharge(assetId, 10, paidAmountCents: 100, paidCurrency: 'CNY'),
        throwsArgumentError,
      );
    });

    test('切 none 时若仍有金额 → 提交被拒', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'none', paidAmountCents: 1),
        throwsArgumentError,
      );
    });
  });

  group('3.5 / 3.12 免费的唯一写法', () {
    test('out + 0 被拒绝，免费只能写 none + 0', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'out', paidAmountCents: 0),
        throwsArgumentError,
      );
      // 确认免费的正确写法：
      await service.recharge(assetId, 10, cashDirection: 'none', paidAmountCents: 0);
      final row = await lastLedger();
      expect(row['cash_direction'], 'none');
      expect(row['paid_amount_cents'], 0);
    });

    test('3.8 金额未知时不接受币种（含 CNY）', () async {
      await expectLater(
        service.recharge(assetId, 10, cashDirection: 'out', paidCurrency: 'CNY'),
        throwsArgumentError,
      );
    });
  });
}

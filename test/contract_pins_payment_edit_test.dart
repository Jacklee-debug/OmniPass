// 契约 5.7：按 eventId 编辑支付信息（三态语义 + 组合校验 + 回执 + 并发）。
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/command_receipt_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<TransactionLedgerData> latestEvent() async =>
      (await (db.select(db.transactionLedger)..orderBy([(t) => OrderingTerm.desc(t.id)]))
              .get())
          .first;

  Future<int> makePaidEvent({
    int? cents = 10000,
    String? direction = 'out',
    String? currency = 'CNY',
  }) async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '订阅${DateTime.now().microsecondsSinceEpoch}',
      cashDirection: direction,
      paidAmountCents: cents,
      paidCurrency: currency,
    );
    return (await latestEvent()).id;
  }

  test('只改金额：方向与币种保持不变', () async {
    final eventId = await makePaidEvent(cents: 10000);
    final result = await service.updatePaymentEvent(
      eventId,
      paidAmountCents: 8800,
    );
    final row = await latestEvent();
    expect(row.paidAmountCents, 8800);
    expect(row.cashDirection, 'out');
    expect(row.paidCurrency, 'CNY');
    expect((result['before'] as Map)['paidAmountCents'], 10000);
    expect((result['after'] as Map)['paidAmountCents'], 8800);
  });

  test('clearAmount：金额与币种一起清空，方向保留（决策 B1）', () async {
    final eventId = await makePaidEvent(cents: 10000);
    await service.updatePaymentEvent(eventId, clearAmount: true);
    final row = await latestEvent();
    expect(row.paidAmountCents, isNull);
    expect(row.paidCurrency, isNull, reason: '契约 3.8：无金额必须无币种');
    expect(row.cashDirection, 'out', reason: '方向保留');
  });

  test('clearCashNature：仍有已知金额时阻止提交', () async {
    final eventId = await makePaidEvent(cents: 10000);
    await expectLater(
      service.updatePaymentEvent(eventId, clearCashNature: true),
      throwsArgumentError,
    );
    final row = await latestEvent();
    expect(row.cashDirection, 'out', reason: '失败不得改动');
    expect(row.paidAmountCents, 10000);
  });

  test('clearAmount 后再清方向：落到 null+null 合法态', () async {
    final eventId = await makePaidEvent(cents: 10000);
    await service.updatePaymentEvent(eventId, clearAmount: true);
    await service.updatePaymentEvent(eventId, clearCashNature: true);
    final row = await latestEvent();
    expect(row.paidAmountCents, isNull);
    expect(row.paidCurrency, isNull);
    expect(row.cashDirection, isNull);
  });

  test('确认免费可改成真实支付：none+0 → out+17900', () async {
    final eventId = await makePaidEvent(cents: 0, direction: 'none');
    await service.updatePaymentEvent(
      eventId,
      cashDirection: 'out',
      paidAmountCents: 17900,
    );
    final row = await latestEvent();
    expect(row.cashDirection, 'out');
    expect(row.paidAmountCents, 17900);
    expect(row.paidCurrency, 'CNY');
  });

  test('非法组合被拒：out+0', () async {
    final eventId = await makePaidEvent(cents: 10000);
    await expectLater(
      service.updatePaymentEvent(eventId, paidAmountCents: 0),
      throwsArgumentError,
    );
    expect((await latestEvent()).paidAmountCents, 10000);
  });

  test('跨账户不能编辑他人流水', () async {
    final eventId = await makePaidEvent();
    final other = AssetService(db, currentUserId: () async => 'B');
    await expectLater(
      other.updatePaymentEvent(eventId, paidAmountCents: 1),
      throwsStateError,
    );
    expect((await latestEvent()).paidAmountCents, 10000);
  });

  test('资产已删除后不能编辑其流水', () async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '将被删除',
      cashDirection: 'out',
      paidAmountCents: 500,
      paidCurrency: 'CNY',
    );
    final eventId = (await latestEvent()).id;
    await service.deleteAsset(assetId);
    await expectLater(
      service.updatePaymentEvent(eventId, paidAmountCents: 900),
      throwsStateError,
    );
  });

  test('幂等：同 ID 同 payload 回放，异 payload 拒绝', () async {
    final eventId = await makePaidEvent(cents: 10000);
    const op = 'edit-op-1';
    final first = await service.updatePaymentEvent(
      eventId,
      paidAmountCents: 8800,
      operationId: op,
    );
    final second = await service.updatePaymentEvent(
      eventId,
      paidAmountCents: 8800,
      operationId: op,
    );
    expect(second['after'], first['after']);
    final receipts = await db
        .customSelect(
          "SELECT COUNT(*) AS c FROM command_receipt "
          "WHERE command_type = 'payment.update_event'",
        )
        .getSingle();
    expect(receipts.data['c'], 1);

    await expectLater(
      service.updatePaymentEvent(
        eventId,
        paidAmountCents: 1,
        operationId: op,
      ),
      throwsA(isA<CommandConflictException>()),
    );
    expect((await latestEvent()).paidAmountCents, 8800, reason: '冲突不得写入');
  });

  test('乐观并发：expected 不匹配时拒绝', () async {
    final eventId = await makePaidEvent(cents: 10000);
    await expectLater(
      service.updatePaymentEvent(
        eventId,
        paidAmountCents: 500,
        expected: const PaymentEventSnapshot(
          paidAmountCents: 9999,
          cashDirection: 'out',
          paidCurrency: 'CNY',
        ),
      ),
      throwsStateError,
    );
    expect((await latestEvent()).paidAmountCents, 10000);

    await service.updatePaymentEvent(
      eventId,
      paidAmountCents: 500,
      expected: const PaymentEventSnapshot(
        paidAmountCents: 10000,
        cashDirection: 'out',
        paidCurrency: 'CNY',
      ),
    );
    expect((await latestEvent()).paidAmountCents, 500);
  });

  test('编辑后统计随流水变化：已花金额从 100 元变成 88 元', () async {
    final eventId = await makePaidEvent(cents: 10000);
    expect((await service.getPaidSummary()).knownByCurrency['CNY'], 10000);
    await service.updatePaymentEvent(eventId, paidAmountCents: 8800);
    expect((await service.getPaidSummary()).knownByCurrency['CNY'], 8800);
    await service.updatePaymentEvent(eventId, clearAmount: true);
    expect((await service.getPaidSummary()).knownByCurrency['CNY'], isNull);
  });
}

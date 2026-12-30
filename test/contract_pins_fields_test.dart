// 契约 2.x：字段类型与语义（INTEGER 分、历史价格不改写、回执表不可省）。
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

  Future<Map<String, Map<String, Object?>>> tableInfo(String table) async {
    final rows = await db.customSelect('PRAGMA table_info("$table")').get();
    return {
      for (final row in rows) row.data['name'] as String: row.data,
    };
  }

  test('2.1–2.3 实付字段类型：INTEGER / TEXT / TEXT，且均可空', () async {
    final info = await tableInfo('transaction_ledger');
    expect(info['paid_amount_cents']!['type'], 'INTEGER');
    expect(info['paid_currency']!['type'], 'TEXT');
    expect(info['cash_direction']!['type'], 'TEXT');
    for (final col in ['paid_amount_cents', 'paid_currency', 'cash_direction']) {
      expect(info[col]!['notnull'], 0, reason: '$col 必须可空（null=未知）');
    }
  });

  test('2.4 agreed_price_cents 是 INTEGER 分且可空', () async {
    final info = await tableInfo('asset_subscription');
    expect(info['agreed_price_cents']!['type'], 'INTEGER');
    expect(info['agreed_price_cents']!['notnull'], 0);
  });

  test('2.5 command_receipt 表与 (user_id, operation_id) 唯一索引存在', () async {
    final tables = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
        .get();
    expect(tables.map((r) => r.data['name']), contains('command_receipt'));
    final indexes = await db
        .customSelect("SELECT name, sql FROM sqlite_master WHERE type='index'")
        .get();
    final receiptIndex = indexes.where(
      (r) => (r.data['name'] as String?) == 'idx_receipt_owner_op',
    );
    expect(receiptIndex, hasLength(1));
    final sql = (receiptIndex.single.data['sql'] as String).toLowerCase();
    expect(sql, contains('unique'));
    expect(sql, contains('user_id'));
    expect(sql, contains('operation_id'));
  });

  test('2.6 tx_amount / tx_unit 保持原单位，不被换算成分', () async {
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: '充值卡',
      initialBalance: 0,
    );
    await service.recharge(assetId, 10, cashDirection: 'out', paidAmountCents: 1000);
    final row = (await db
            .customSelect(
              'SELECT tx_amount, tx_unit, paid_amount_cents, cash_direction '
              'FROM transaction_ledger ORDER BY id DESC LIMIT 1',
            )
            .getSingle())
        .data;
    expect(row['tx_amount'], 10, reason: '权益变动量保持元');
    expect(row['tx_unit'], '元');
    expect(row['paid_amount_cents'], 1000, reason: '实付独立记分');
  });

  test('2.7 历史价格字段不改写：记实付不影响 actualPrice/originalPrice', () async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '历史价格订阅',
      actualPrice: 199,
      originalPrice: 299,
      renewPrice: 199,
      agreedPriceCents: 19900,
      cashDirection: 'out',
      paidAmountCents: 17900,
      paidCurrency: 'CNY',
    );
    final sub = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub.actualPrice, 199);
    expect(sub.originalPrice, 299);
    expect(sub.renewPrice, 199);
    expect(sub.agreedPriceCents, 19900, reason: '约定价独立于实付');
  });

  test('2.8 acquireCost 仍存在，仅作参考成本字段', () async {
    final info = await tableInfo('asset_base');
    expect(info.keys, contains('acquire_cost'));
    expect(info['acquire_cost']!['notnull'], 0);
  });

  test('2.9 新增金额字段一律 INTEGER，不用 double 存金额', () async {
    final ledger = await tableInfo('transaction_ledger');
    final sub = await tableInfo('asset_subscription');
    for (final info in [ledger, sub]) {
      for (final entry in info.entries) {
        if (entry.key.contains('cents') || entry.key.contains('amount_cents')) {
          expect(entry.value['type'], 'INTEGER', reason: entry.key);
        }
      }
    }
    // 服务层签名是 int?（编译期保证）：传 double 无法通过类型检查，
    // 这里用整数写入并断言落库值不被转成浮点。
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '整数分订阅',
      agreedPriceCents: 128000,
      cashDirection: 'out',
      paidAmountCents: 128000,
      paidCurrency: 'CNY',
    );
    final sub2 = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub2.agreedPriceCents, 128000);
    expect(sub2.agreedPriceCents, isA<int>());
  });

  test('2.7 续期不改写历史价格，只新增流水', () async {
    final firstEnd = DateTime.now().add(const Duration(days: 10));
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '续期订阅',
      actualPrice: 30,
      currentPeriodEnd: firstEnd,
      agreedPriceCents: 3000,
      cashDirection: 'out',
      paidAmountCents: 3000,
      paidCurrency: 'CNY',
    );
    final current = (await (db.select(db.assetBase)
              ..where((a) => a.id.equals(assetId)))
            .getSingle())
        .effectiveUntil;
    await service.renewAssetExpiry(
      assetId,
      firstEnd.add(const Duration(days: 30)),
      expectedExpiresAt: current,
      cashDirection: 'out',
      paidAmountCents: 3000,
      paidCurrency: 'CNY',
    );
    final sub = await (db.select(db.assetSubscription)
          ..where((s) => s.assetId.equals(assetId)))
        .getSingle();
    expect(sub.actualPrice, 30, reason: '历史价格字段不被续期改写');
    final ledgerCount = await db
        .customSelect('SELECT COUNT(*) AS c FROM transaction_ledger')
        .getSingle();
    expect(ledgerCount.data['c'], greaterThanOrEqualTo(2));
  });
}

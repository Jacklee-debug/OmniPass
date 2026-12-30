// 契约收尾批次：7.x 迁移结构、7.12 版本拒绝、8.3 旧订阅价格、10.4/10.5 并发收敛。
import 'dart:convert';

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

  Future<Map<String, Object?>> version() async =>
      (await db.customSelect('PRAGMA user_version').getSingle()).data;

  Future<Set<String>> columns(String table) async {
    final rows = await db.customSelect('PRAGMA table_info("$table")').get();
    return rows.map((r) => r.data['name'] as String).toSet();
  }

  test('7.1 schema 版本与常量一致（逐版本累加式迁移）', () async {
    final v = (await version())['user_version'];
    expect(v, AppDatabase.schemaVersionValue);
    expect(v, 23);
  });

  test('7.2 v18 新增列齐全：流水 3 列 + 订阅 1 列', () async {
    final ledger = await columns('transaction_ledger');
    expect(
      ledger,
      containsAll(['paid_amount_cents', 'paid_currency', 'cash_direction']),
    );
    final sub = await columns('asset_subscription');
    expect(sub, contains('agreed_price_cents'));
  });

  test('7.3 command_receipt 表与复合唯一索引', () async {
    final tables = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type='table'")
        .get();
    expect(tables.map((r) => r.data['name']), contains('command_receipt'));
    final idx = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE name='idx_receipt_owner_op'",
        )
        .getSingle();
    final sql = (idx.data['sql'] as String).toLowerCase();
    expect(sql, contains('unique'));
    expect(sql, contains('user_id'));
    expect(sql, contains('operation_id'));
  });

  test('7.12 导入不支持的 schemaVersion：明确拒绝，不静默丢字段', () async {
    final doc = {
      'format': 'omnipass-assets',
      'version': 2,
      'schemaVersion': 999,
      'timestampEncoding': 'unix-seconds',
      'tables': <String, Object?>{},
    };
    await expectLater(
      service.importFromJson(jsonEncode(doc)),
      throwsA(anyOf(isA<FormatException>(), isA<ArgumentError>())),
    );
    expect((await db.getAllAssets(userId: 'A')), isEmpty);
  });

  test('8.3 旧 CSV「订阅价格」只作参考，不写 agreed_price_cents', () async {
    const header =
        'ID,名称,平台,分类,类型,卡号,绑定手机,绑定邮箱,余额,单位,状态,到期日期,备注,'
        '订阅周期,订阅价格,下次续费,创建时间,条目摘要（有损）,实付金额,实付币种,现金方向';
    // 21 列：ID…现金方向；「订阅价格」=199 属旧单列，不是实付。
    final row = [
      '',
      '旧订阅',
      '招商银行',
      'media',
      'subscription',
      '',
      '',
      '',
      '0',
      '元',
      'active',
      '',
      '',
      'monthly',
      '199',
      '',
      '',
      '',
      '',
      '',
      '',
    ].join(',');
    await service.importFromCsv('$header\n$row');
    final sub = await db.select(db.assetSubscription).get();
    expect(sub, isNotEmpty);
    expect(
      sub.single.agreedPriceCents,
      isNull,
      reason: '旧单列不能伪造出「约定价/实付/原价」三种语义',
    );
  });

  test('10.4/10.5 同 ID 并发：唯一约束收敛，只落一条资产与一条回执', () async {
    const op = 'concurrent-op-1';
    Future<int> create() => service.createStoredValueAsset(
      platformId: 1,
      name: '并发卡',
      initialBalance: 10,
      operationId: op,
    );
    final results = await Future.wait([create(), create()]);
    expect(results.toSet(), hasLength(1), reason: '两次调用必须收敛到同一结果');
    final assets = await db.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '并发卡'), hasLength(1));
    final receipts = await db
        .customSelect(
          "SELECT COUNT(*) AS c FROM command_receipt WHERE operation_id = '$op'",
        )
        .getSingle();
    expect(receipts.data['c'], 1, reason: '唯一索引兜底，不靠检查后插入');
  });
}

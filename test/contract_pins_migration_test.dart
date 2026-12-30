// 契约 7.x 迁移矩阵的专项钉扎（3.x 见 contract_pins_test.dart）。
//
// 7.5 旧行新字段一律 null；7.8 旧版缺新字段补 null；
// 7.10 CSV「订阅价格」只作历史参考，不得写入 agreed_price_cents。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<List<String>> columns(AppDatabase db, String table) async {
    final rows = await db.customSelect('PRAGMA table_info($table)').get();
    return [for (final row in rows) row.data['name'] as String];
  }

  test('7.5/7.8 从 v17 升级：新列存在，旧行一律 null，不写 0 或空串', () async {
    final dir = Directory.systemTemp.createTempSync('omnipass_pin75');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/omnipass.db');

    final fresh = AppDatabase.test(NativeDatabase(file));
    await fresh.customStatement(
      "INSERT INTO asset_base (user_id, name, platform_id, asset_type, category_id) "
      "VALUES ('A', 'KEEP', 1, 'stored_value', 'daily')",
    );
    await fresh.customStatement(
      'INSERT INTO transaction_ledger (asset_id, item_id, tx_type, tx_direction, '
      'tx_amount, tx_unit, balance_after, tx_time) VALUES '
      "(1, 1, 'recharge', 'in', 100, '元', 100, 1700000000)",
    );
    await fresh.customStatement(
      'INSERT INTO asset_subscription (asset_id, billing_cycle, created_at, updated_at) '
      "VALUES (1, 'monthly', 1700000000, 1700000000)",
    );
    await fresh.close();

    // 退回到 v17 结构：删掉 v18 新增的列与回执表。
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

    final upgraded = AppDatabase.test(NativeDatabase(file));
    addTearDown(upgraded.close);
    await upgraded.select(upgraded.users).get();

    expect(await columns(upgraded, 'transaction_ledger'),
        containsAll(['paid_amount_cents', 'paid_currency', 'cash_direction']));
    expect(await columns(upgraded, 'asset_subscription'),
        contains('agreed_price_cents'));

    final ledger = (await upgraded
            .customSelect('SELECT * FROM transaction_ledger')
            .getSingle())
        .data;
    // 关键：旧行补 null，而不是 0 / 空串 —— 0 表示"确认免费"，不能凭空产生。
    expect(ledger['paid_amount_cents'], isNull);
    expect(ledger['paid_currency'], isNull);
    expect(ledger['cash_direction'], isNull);

    final subscription = (await upgraded
            .customSelect('SELECT * FROM asset_subscription')
            .getSingle())
        .data;
    expect(subscription['agreed_price_cents'], isNull);

    final version =
        (await upgraded.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single;
    expect(version, AppDatabase.schemaVersionValue);
  });

  test('7.10 CSV「订阅价格」只写历史参考字段，不写 agreed_price_cents', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');

    const header =
        'ID,名称,平台,分类,类型,卡号,绑定手机,绑定邮箱,余额,单位,状态,到期日期,备注,'
        '订阅周期,订阅价格,下次续费,创建时间,条目摘要（有损）,实付金额,实付币种,现金方向';
    const row = ',测试订阅,招商银行,daily,subscription,,,,"0",元,active,2040-01-01,,'
        'monthly,99,,2026-01-01,,,,';

    expect(await service.importFromCsv('$header\n$row'), 1);

    final sub = (await db.select(db.assetSubscription).getSingle());
    expect(sub.originalPrice, 99, reason: '历史参考列照旧写入');
    expect(sub.agreedPriceCents, isNull,
        reason: '订阅价格不是约定价，不能冒充 agreed_price_cents');
  });
}

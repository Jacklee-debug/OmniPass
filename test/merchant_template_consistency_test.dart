import 'support/catalog_write.dart';
import 'dart:convert';
import 'package:drift/native.dart';
import 'package:omnipass/database/app_database.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() => db.close());

  test('清单外类型的模板在改名保存后仍保留，且不进入建议', () async {
    const outside = '康复疗程';
    const items = [
      EquityItemTemplate(type: 'balance', name: '剩余次数|保留', baseline: '10'),
    ];
    await EquityCatalogService().learnMerchantVariety('店', outside);
    await EquityCatalogService().learnMerchantItemTemplates(
      '店',
      outside,
      items,
    );
    await saveCatalogFixture(
      db,
      1,
      '店',
      {outside: items},
      knownMerchants: {1: '店'},
      adoptLegacy: true,
    );
    final draft = await EquityCatalogService().merchantCatalogFor(
      1,
      '店',
      knownMerchants: {1: '店'},
    );
    expect(draft.templates[outside], isNotNull);
    // 建议里不出现清单外类型（用户只能选清单内的）。
    expect(
      await EquityCatalogService().varietiesForMerchant('店', null),
      isNot(contains(outside)),
    );
  });

  test('品种迁移只映射完整品种值，保留结构化商户键和自定义名称', () async {
    const name = '银行余额|电商积分=商户';
    SharedPreferences.setMockInitialValues({
      'merchant_varieties': jsonEncode({
        'version': 1,
        'merchants': {
          name: ['银行余额', '储蓄卡', '银行余额专享', '电商积分'],
          '其他': ['房租'],
        },
      }),
    });
    await EquityCatalogService().migrateLegacyVarietiesInPrefs();
    final result = await EquityCatalogService().merchantVarieties();
    expect(result.keys, containsAll([name, '其他']));
    expect(result[name], ['储蓄卡', '银行余额专享', '积分账户']);
    expect(result['其他'], ['租赁合同']);
    final prefs = await SharedPreferences.getInstance();
    final once = prefs.getString('merchant_varieties');
    await EquityCatalogService().migrateLegacyVarietiesInPrefs();
    expect(prefs.getString('merchant_varieties'), once);
  });
}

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

  test('清单外类型不进建议，但模板与已有权益保留', () async {
    await EquityCatalogService().learnMerchantVariety('店', '康复疗程');
    await EquityCatalogService().learnMerchantItemTemplates(
      '店',
      '康复疗程',
      const [EquityItemTemplate(type: 'balance', name: '余额')],
    );
    await saveCatalogFixture(
      db,
      1,
      'ID店',
      {
        '康复疗程': const [EquityItemTemplate(type: 'balance', name: '余额')],
      },
      knownMerchants: {1: 'ID店'},
    );
    expect(
      await EquityCatalogService().varietiesForMerchant('店', null),
      isNot(contains('康复疗程')),
    );
    expect(
      (await EquityCatalogService().merchantCatalogFor(
        1,
        'ID店',
        knownMerchants: {1: 'ID店'},
      )).templates,
      contains('康复疗程'),
      reason: '清单外类型的模板保留；用户只是不能再把它选出来',
    );
    expect(
      (await EquityCatalogService().merchantItemTemplates())['店'],
      contains('康复疗程'),
    );
  });

  test('完整ID草稿改名后保留，删类型和空模板不复活旧名记录', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_varieties': '旧商户=会员,储值卡',
      'merchant_item_templates': '旧商户=会员>points|旧积分|;储值卡>balance|余额|100',
    });
    final legacy = await EquityCatalogService().merchantCatalogFor(
      7,
      '旧商户',
      knownMerchants: {7: '旧商户'},
    );
    expect(legacy.templates['会员']!.single.name, '旧积分');
    await saveCatalogFixture(
      db,
      7,
      '新商户',
      {'会员': <EquityItemTemplate>[]},
      previousName: '旧商户',
      knownMerchants: {7: '旧商户'},
      adoptLegacy: true,
    );
    final read = await EquityCatalogService().merchantCatalogFor(
      7,
      '新商户',
      knownMerchants: {7: '新商户'},
    );
    expect(read.templates, {'会员': <EquityItemTemplate>[]});
    await saveCatalogFixture(db, 7, '新商户', {}, knownMerchants: {7: '新商户'});
    expect(
      (await EquityCatalogService().merchantCatalogFor(
        7,
        '新商户',
        knownMerchants: {7: '新商户'},
      )).templates,
      isEmpty,
    );
    expect(
      (await EquityCatalogService().merchantItemTemplates())['旧商户']!['储值卡']!
          .single
          .baseline,
      '100',
    );
    final prefs = await SharedPreferences.getInstance();
    final idCatalog =
        jsonDecode(prefs.getString('merchant_equity_catalogs_by_id')!)
            as Map<String, dynamic>;
    expect(
      (idCatalog['merchants'] as Map<String, dynamic>)['7']['legacyNames'],
      contains('旧商户'),
    );
  });

  test('旧目录目标冲突明确拒绝而不覆盖', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_varieties': '目标=会员',
      'merchant_item_templates': '目标=会员>points|目标积分|',
    });
    await expectLater(
      saveCatalogFixture(
        db,
        1,
        '目标',
        {},
        previousName: '旧名',
        knownMerchants: {1: '旧名'},
        adoptLegacy: true,
      ),
      throwsStateError,
    );
  });
}

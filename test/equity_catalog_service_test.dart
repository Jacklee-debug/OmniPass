import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('条目名称结构化保存兼容旧记录和合法分隔符', () async {
    SharedPreferences.setMockInitialValues({
      'custom_item_names/v2/test-user': 'balance=旧余额;points=旧积分',
    });
    await EquityCatalogService(currentUserId: () async => 'test-user').addCustomItemName('balance', '押金,余额;A=B|C');
    expect(
      await EquityCatalogService(currentUserId: () async => 'test-user').itemNamesFor('balance'),
      containsAll(['旧余额', '押金,余额;A=B|C']),
    );
    expect(
      await EquityCatalogService(currentUserId: () async => 'test-user').itemNamesFor('points'),
      contains('旧积分'),
    );
    await EquityCatalogService(currentUserId: () async => 'test-user').removeCustomItemName('balance', '押金,余额;A=B|C');
    expect(
      await EquityCatalogService(currentUserId: () async => 'test-user').itemNamesFor('balance'),
      isNot(contains('押金,余额;A=B|C')),
    );
  });

  test('商户目录分隔符完整读回并保留旧目录', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_varieties': '{旧商户}=信用卡,储蓄卡|银行=会员',
    });
    await EquityCatalogService().learnMerchantVariety('商户|A=1', '权益,类型;=>');
    final result = await EquityCatalogService().merchantVarieties();
    expect(result['商户|A=1'], ['权益,类型;=>']);
    expect(result['{旧商户}'], ['信用卡', '储蓄卡']);
    expect(result['银行'], ['会员']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('merchant_varieties'), startsWith('{'));
  });

  test('旧API保存多条目后能完整读回', () async {
    await EquityCatalogService()
        .learnMerchantItemTemplates('测试商户', '会员', const [
          EquityItemTemplate(type: 'balance', name: '储值余额', baseline: '100'),
          EquityItemTemplate(type: 'points', name: '消费积分'),
        ]);
    final result = await EquityCatalogService().merchantItemTemplates();
    expect(result['测试商户']!['会员'], const [
      EquityItemTemplate(type: 'balance', name: '储值余额', baseline: '100'),
      EquityItemTemplate(type: 'points', name: '消费积分'),
    ]);
  });

  test('旧数据多个商户多类型在写入新版后仍全部保留', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_item_templates':
          '银行=信用卡>credit|额度|30000,debt|待还款|0;会员>points|积分|'
          '|商店=储值卡>balance|余额|100',
    });
    await EquityCatalogService().learnMerchantItemTemplates('新商户', '订阅', const [
      EquityItemTemplate(type: 'service', name: '有效期'),
    ]);
    final result = await EquityCatalogService().merchantItemTemplates();
    expect(result.keys, containsAll(['银行', '商店', '新商户']));
    expect(result['银行']!['信用卡'], const [
      EquityItemTemplate(type: 'credit', name: '额度', baseline: '30000'),
      EquityItemTemplate(type: 'debt', name: '待还款', baseline: '0'),
    ]);
    expect(result['银行']!['会员']!.single.name, '积分');
    expect(result['商店']!['储值卡']!.single.baseline, '100');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('merchant_item_templates'), startsWith('{'));
  });

  test('花括号开头的旧商户模板读取和升级均保留所有商户', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_item_templates': '{商店}=储值卡>balance|余额|100|银行=会员>points|积分|',
    });
    final before = await EquityCatalogService().merchantItemTemplates();
    expect(before['{商店}']!['储值卡'], const [
      EquityItemTemplate(type: 'balance', name: '余额', baseline: '100'),
    ]);
    expect(before['银行']!['会员']!.single.name, '积分');
    await EquityCatalogService().learnMerchantItemTemplates('新商户', '订阅', const [
      EquityItemTemplate(type: 'service', name: '有效期'),
    ]);
    final after = await EquityCatalogService().merchantItemTemplates();
    expect(after.keys, containsAll(['{商店}', '银行', '新商户']));
    expect(after['{商店}'], before['{商店}']);
    expect(after['银行'], before['银行']);
  });

  test('无效新版模板结构不可作为空库被覆盖', () async {
    const raw = '{"version":2,"merchants":[]}';
    SharedPreferences.setMockInitialValues({'merchant_item_templates': raw});
    await expectLater(
      EquityCatalogService().merchantItemTemplates(),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      EquityCatalogService().learnMerchantItemTemplates('新商户', '订阅', const [
        EquityItemTemplate(type: 'service', name: '有效期'),
      ]),
      throwsA(isA<FormatException>()),
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('merchant_item_templates'), raw);
  });

  test('启动清理单一映射，不删除商户多条目模板或已存数据', () async {
    SharedPreferences.setMockInitialValues({
      'equity_variety_templates': '{"会员":"service"}',
      'merchant_item_templates': '商户=会员>service|有效期|',
    });
    await EquityCatalogService().migrateLegacyVarietiesInPrefs();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('equity_variety_templates'), isFalse);
    expect(
      (await EquityCatalogService().merchantItemTemplates())['商户']!['会员'],
      const [EquityItemTemplate(type: 'service', name: '有效期')],
    );
  });

  test('商户权益条目模板可安全保存和读取分隔符字符', () async {
    await EquityCatalogService().learnMerchantItemTemplates('商户|A=1', '权益;类型', [
      const EquityItemTemplate(
        type: 'balance',
        name: '余额,押金|可退',
        baseline: '1=000',
      ),
      const EquityItemTemplate(type: 'service', name: '会员>有效期'),
    ]);

    final result = await EquityCatalogService().merchantItemTemplates();
    final templates = result['商户|A=1']!['权益;类型']!;

    expect(templates, const [
      EquityItemTemplate(type: 'balance', name: '余额,押金|可退', baseline: '1=000'),
      EquityItemTemplate(type: 'service', name: '会员>有效期'),
    ]);
  });

  test('旧版条目模板格式可以读取并转换为结构化模板', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_item_templates': '招商银行=信用卡>credit|信用额度|30000, debt|待还款|0',
    });

    final result = await EquityCatalogService().merchantItemTemplates();
    expect(result['招商银行']!['信用卡']!, const [
      EquityItemTemplate(type: 'credit', name: '信用额度', baseline: '30000'),
      EquityItemTemplate(type: 'debt', name: '待还款', baseline: '0'),
    ]);
  });
}

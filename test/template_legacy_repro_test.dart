import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('旧API保存多条目后能完整读回', () async {
    SharedPreferences.setMockInitialValues({});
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
}

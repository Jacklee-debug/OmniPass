// 真机 bug 回归：旧版本残留的「隐藏权益类型」偏好不能再挡住清单里的类型。
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('残留 hidden_equity_varieties 不影响可选权益类型（ChatGPT 能看到软件订阅）', () async {
    SharedPreferences.setMockInitialValues({
      'hidden_equity_varieties': ['软件订阅'],
    });
    final service = EquityCatalogService();
    final options = await service.varietiesForMerchant(
      'ChatGPT',
      'AI 服务',
      merchantId: null,
    );
    expect(options, contains('软件订阅'));
    expect(options, contains('软件授权'));
  });

  test('场景内类型列表同样忽略残留隐藏偏好', () async {
    SharedPreferences.setMockInitialValues({
      'hidden_equity_varieties': ['软件订阅'],
    });
    final service = EquityCatalogService();
    final list = await service.varietiesForScene('tools');
    expect(list, contains('软件订阅'));
  });
}

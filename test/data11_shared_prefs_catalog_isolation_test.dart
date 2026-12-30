import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// DATA11 S2c GREEN：EquityCatalogService 的目录 key 按 space 命名，两个独立
// 空间互不串读。这里用三种存储类型代表 8 个 key 的隔离（StringList / String
// JSON / String k=v）。碰 prefs 的方法已改实例、key 走 context.prefsKey()。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('DATA11 two spaces must not share merchant scene memory', () async {
    final catalogA = EquityCatalogService(
      context: DatabaseContext(DatabaseSpaceId.generate()),
    );
    final catalogB = EquityCatalogService(
      context: DatabaseContext(DatabaseSpaceId.generate()),
    );

    await catalogA.learnMerchantScene('空间A商户', 'daily');
    final learned = await catalogB.learnedSceneOf('空间A商户');
    expect(
      learned,
      isNull,
      reason: '第二个空间不得串读到第一个空间的商户场景记忆',
    );
  });

  test('DATA11 two spaces must not share catalog item-name data', () async {
    final catalogA = EquityCatalogService(
      currentUserId: () async => 'test-user',
      context: DatabaseContext(DatabaseSpaceId.generate()),
    );
    final catalogB = EquityCatalogService(
      currentUserId: () async => 'test-user',
      context: DatabaseContext(DatabaseSpaceId.generate()),
    );

    await catalogA.addCustomItemName('balance', '空间A余额名称');
    final names = await catalogB.itemNamesFor('balance');
    expect(
      names,
      isNot(contains('空间A余额名称')),
      reason: '第二个空间不得串读到第一个空间的自定义条目名称',
    );
  });

  test(
    'DATA11 two spaces must not share catalog merchant-variety data',
    () async {
      final catalogA = EquityCatalogService(
        context: DatabaseContext(DatabaseSpaceId.generate()),
      );
      final catalogB = EquityCatalogService(
        context: DatabaseContext(DatabaseSpaceId.generate()),
      );

      await catalogA.learnMerchantVariety('空间A商户', '空间A品种');
      final varieties = await catalogB.merchantVarieties();
      expect(
        varieties['空间A商户'],
        isNot(contains('空间A品种')),
        reason: '第二个空间不得串读到第一个空间的商户品种学习库',
      );
    },
  );
}

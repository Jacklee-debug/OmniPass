import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// DATA11 切片 3 行为 RED：共享 prefs backend 无串行化，并发 read-modify-write
// 在 await 边界交错，互相覆盖丢更新。
//
// 场景：同一 space 并发 50 次 addCustomItemName，期望 50 条名称全部保留，
// 实际因 getString(读) 与 setString(写) 之间的 await 让出，各调用都基于旧的
// 空 map 写回，最终只剩极少数。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'DATA11 concurrent read-modify-write on shared prefs must not lose updates',
    () async {
      final catalog = EquityCatalogService(
      currentUserId: () async => 'test-user',
        context: DatabaseContext(DatabaseSpaceId.generate()),
      );

      await Future.wait([
        for (var i = 0; i < 50; i++)
          catalog.addCustomItemName('balance', '名称$i'),
      ]);

      final names = await catalog.customItemNames('balance');
      expect(names.length, 50, reason: '并发 50 次写入应全部保留，不得因共享 prefs 无串行化而丢更新');
      expect(names.toSet().length, 50, reason: '50 个名称应互不相同，无覆盖');
    },
  );
}

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/delayed_flush_store.dart';

// DATA11 切片 7 行为 RED：生产 provider 装配的 service 必须使用活动 space 的
// 命名 key，而非硬编码 legacy 裸 key。
//
// 现状（缺陷）：sessionManagerProvider / catalogServiceProvider /
// backupServiceProvider 都硬编码 legacy context，即使 override
// activeDatabaseContextProvider 为非 legacy space，它们仍写裸 key。
//
// 本测试 override 非 legacy space，断言 provider 装配的 service 写命名 key
// （omnipass.v2/db/<space>/...）而非裸 key。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('provider 装配的 service 使用活动 space 的命名 key 而非裸 key', () async {
    final store = await installDelayedStore();
    final space = DatabaseContext(DatabaseSpaceId.generate());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(
          AppDatabase.test(NativeDatabase.memory()),
        ),
        activeDatabaseContextProvider.overrideWithValue(space),
      ],
    );
    addTearDown(() async {
      await container.read(appDatabaseProvider).close();
      container.dispose();
    });

    // catalogServiceProvider 装配的 EquityCatalogService 写入商户→场景学习库。
    // 期望：写入命名 key omnipass.v2/db/<space>/merchant_scene_hints。
    final catalog = container.read(catalogServiceProvider);
    await catalog.learnMerchantScene('店', 'daily');

    final prefs = await SharedPreferences.getInstance();
    // 强制 flush deferred store，让写入落盘可观察。
    store.flush();

    expect(
      prefs.getString(space.prefsKey('merchant_scene_hints')),
      contains('daily'),
      reason: 'provider 装配的 service 必须用活动 space 的命名 key，而非 legacy 裸 key',
    );
  });
}

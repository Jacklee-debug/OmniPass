import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:omnipass/services/account_identity.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/authenticated_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late SessionManager session;
  late AssetService assets;
  late EquityCatalogService catalog;
  late ProviderContainer container;
  Future<void> init() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup_enabled': false});
    SessionManager.resetProcessStateForTesting();
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    await session.saveFixtureSession(db, 'AAA');
    assets = AssetService(db, currentUserId: session.getCurrentUserId);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(session),
        assetServiceProvider.overrideWithValue(assets),
      ],
    );
    container.read(authStateProvider.notifier).setAuthenticated(true);
    catalog = container.read(catalogServiceProvider);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  }

  test('同名商户和曾用名只在本账户有效记录中查重，清空后能重建', () async {
    await init();
    const name = '测试商户';
    final id = await assets.insertMerchant(
      MerchantsCompanion.insert(name: name, category: 'custom'),
    );
    await catalog.runMerchantCatalogWrite(
      db,
      (w) => w.save(
        id,
        name,
        {
          '储值预存卡': [const EquityItemTemplate(type: 'balance', name: 'A私有')],
        },
        knownMerchants: {id: name},
      ),
    );
    Future<Map<int, String>> known() async => {
      for (final x in await assets.getAllMerchants()) x.id: x.name,
    };
    Future<void> check() async => catalog.validateMerchantCatalogName(
      null,
      name,
      knownMerchants: await known(),
    );
    await expectLater(check(), throwsStateError);
    await session.logout();
    await session.saveFixtureSession(db, 'BBB');
    await check();
    expect(
      (await catalog.merchantCatalogFor(
        id,
        name,
        knownMerchants: await known(),
      )).templates,
      isEmpty,
    );
    final b = await assets.insertMerchant(
      MerchantsCompanion.insert(name: name, category: 'custom'),
    );
    await catalog.runMerchantCatalogWrite(
      db,
      (w) => w.save(b, name, {}, knownMerchants: {b: name}),
    );
    await session.logout();
    await session.saveFixtureSession(db, 'AAA');
    expect(
      (await catalog.merchantCatalogFor(
        id,
        name,
        knownMerchants: await known(),
      )).templates.values.single.single.name,
      'A私有',
    );
    await db.clearUserData('AAA');
    await check();
    expect(
      (await catalog.merchantCatalogFor(
        id,
        name,
        knownMerchants: await known(),
      )).templates,
      isEmpty,
    );
  });
  test('曾用名只在所属账户有效，重新登录使旧写入和补偿绑定原目录', () async {
    await init();
    final id = await assets.insertMerchant(
      MerchantsCompanion.insert(name: '旧商户名', category: 'custom'),
    );
    await catalog.runMerchantCatalogWrite(db, (w) async {
      expect(
        await assets.updateMerchant(
          MerchantsCompanion(id: Value(id), name: const Value('当前商户名')),
        ),
        isTrue,
      );
      await w.save(
        id,
        '当前商户名',
        {},
        previousName: '旧商户名',
        knownMerchants: {id: '旧商户名'},
      );
    });
    await expectLater(
      catalog.validateMerchantCatalogName(
        null,
        '旧商户名',
        knownMerchants: {id: '当前商户名'},
      ),
      throwsStateError,
    );
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().singleWhere(
      (k) => k.contains('merchant_equity_catalogs_by_id/v2/'),
    );
    final before = prefs.getString(key);
    await expectLater(
      catalog.runMerchantCatalogWrite(db, (writer) async {
        await writer.save(
          id,
          '当前商户名',
          {
            '储值预存卡': [const EquityItemTemplate(type: 'balance', name: '禁止提交')],
          },
          knownMerchants: {id: '当前商户名'},
        );
        SessionNotificationAction.invalidate();
      }),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    await prefs.reload();
    expect(prefs.getString(key), before);
    await session.logout();
    await session.saveFixtureSession(db, 'BBB');
    await catalog.validateMerchantCatalogName(null, '旧商户名', knownMerchants: {});
    await expectLater(
      catalog.runMerchantCatalogWrite(
        db,
        (writer) => writer.save(id, '当前商户名', {}, knownMerchants: {id: '当前商户名'}),
      ),
      throwsStateError,
    );
    expect(prefs.getString(key), before);
  });

  test('没有所有者的历史名称和编号模板保留原文，不在个人建档中自动使用', () async {
    await init();
    const name = '旧店';
    final id = await assets.insertMerchant(
      MerchantsCompanion.insert(name: name, category: 'custom'),
    );
    final legacy = EquityCatalogService();
    await legacy.runMerchantCatalogWrite(
      db,
      (w) => w.save(
        id,
        name,
        {
          '储值预存卡': [const EquityItemTemplate(type: 'balance', name: '旧私有名称')],
        },
        knownMerchants: {id: name},
      ),
    );
    await legacy.learnMerchantItemTemplates('另一店', '储值预存卡', [
      const EquityItemTemplate(type: 'balance', name: '旧参考'),
    ]);
    final prefs = await SharedPreferences.getInstance();
    final old = {
      for (final k in prefs.getKeys().where((k) => k.startsWith('merchant_')))
        k: prefs.get(k),
    };
    expect(old, hasLength(2));
    for (final entry in {id: name, id + 1: '另一店'}.entries) {
      expect(
        (await catalog.merchantCatalogFor(
          entry.key,
          entry.value,
          knownMerchants: {entry.key: entry.value},
        )).templates,
        isEmpty,
      );
    }
    await catalog.runMerchantCatalogWrite(
      db,
      (w) => w.save(id, name, {}, knownMerchants: {id: name}),
    );
    for (final e in old.entries) {
      expect(prefs.get(e.key), e.value);
    }
  });
  test('个人商户仅第一次删除返回成功，外账户和重复删除均返回未删除', () async {
    await init();
    final id = await assets.insertMerchant(
      MerchantsCompanion.insert(name: '删除测试', category: 'custom'),
    );
    final other = AssetService(db, currentUserId: () async => 'BBB');
    expect(await other.softDeleteMerchant(id), isFalse);
    expect(await assets.softDeleteMerchant(id), isTrue);
    expect(await assets.softDeleteMerchant(id), isFalse);
  });

  test('显示名更新即同步头像快照，重登后保留', () async {
    await init();
    final name = (await session.getCurrentUser())!.username;
    await session.updateProfile(displayName: '橙子');
    expect((await session.getCurrentUser())!.accountLabel, '橙子');
    expect(session.cachedDisplayName, '橙子');
    await session.logout();
    expect(session.cachedDisplayName, isNull);
    await session.login(name, 'fixture-password');
    expect(session.cachedDisplayName, '橙子');
  });
}

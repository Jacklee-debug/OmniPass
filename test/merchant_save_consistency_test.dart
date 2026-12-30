import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final editing in [false, true]) {
    testWidgets('DB提交失败也恢复已经保存的ID目录（编辑=$editing）', (tester) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final db = _CommitFailingDatabase();
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'test-user');
      await service.getAllMerchants();
      await db.delete(db.merchants).go();
      if (editing) {
        final id = await service.insertMerchant(
          MerchantsCompanion.insert(name: '原名', category: 'custom'),
        );
        await EquityCatalogService(
          currentUserId: service.currentCatalogOwner,
        ).runMerchantCatalogWrite(
          db,
          (w) => w.save(id, '原名', {}, knownMerchants: {id: '原名'}),
        );
      }
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString(
        'merchant_equity_catalogs_by_id/v2/initial/test-user',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            assetServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(home: MerchantManagePage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        editing ? find.byIcon(Icons.edit_outlined) : find.text('新增商户'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '商户名称',
        ),
        'DB失败新名',
      );
      db.failNextCommit = true;
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存失败：'), findsOneWidget);
      final merchants = await service.getAllMerchants();
      expect(
        merchants.map((m) => m.name).toList(),
        editing ? ['原名'] : <String>[],
      );
      expect(
        prefs.getString('merchant_equity_catalogs_by_id/v2/initial/test-user'),
        before,
      );
      await prefs.reload();
      expect(
        prefs.getString('merchant_equity_catalogs_by_id/v2/initial/test-user'),
        before,
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((await service.getAllMerchants()).single.name, 'DB失败新名');
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final editing in [false, true]) {
    for (final throwsOnSave in [false, true]) {
      testWidgets('目录保存失败回滚商户DB（编辑=$editing，异常=$throwsOnSave）', (tester) async {
        tester.view.physicalSize = const Size(1600, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final service = AssetService(
          db,
          currentUserId: () async => 'test-user',
        );
        await service.getAllMerchants();
        await db.delete(db.merchants).go();
        if (editing) {
          final id = await service.insertMerchant(
            MerchantsCompanion.insert(name: '原名', category: 'custom'),
          );
          await EquityCatalogService(
            currentUserId: service.currentCatalogOwner,
          ).runMerchantCatalogWrite(
            db,
            (w) => w.save(id, '原名', {}, knownMerchants: {id: '原名'}),
          );
        }
        final prefs = await SharedPreferences.getInstance();
        final before = await SharedPreferencesStorePlatform.instance.getAll();
        final store = _FailingCatalogStore(before, throwsOnSave: throwsOnSave);
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              assetServiceProvider.overrideWithValue(service),
            ],
            child: const MaterialApp(home: MerchantManagePage()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          editing ? find.byIcon(Icons.edit_outlined) : find.text('新增商户'),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == '商户名称',
          ),
          '保存失败新名',
        );
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.textContaining('保存失败：'), findsOneWidget);
        expect(find.text('保存'), findsOneWidget);
        expect(tester.takeException(), isNull);
        final merchants = await service.getAllMerchants();
        if (editing) {
          expect(merchants.single.name, '原名');
        } else {
          expect(merchants, isEmpty);
        }
        expect(
          prefs.getString(
            'merchant_equity_catalogs_by_id/v2/initial/test-user',
          ),
          before['flutter.merchant_equity_catalogs_by_id/v2/initial/test-user'],
        );
        await prefs.reload();
        expect(await store.getAll(), before);
        // 失败后重试应成功，不因半完成商户造成重名冲突。
        store.fail = false;
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect((await service.getAllMerchants()).single.name, '保存失败新名');
      });
    }
  }

  testWidgets('新增商户先确认旧名绑定，取消时数据库没有半完成记录', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'merchant_item_templates': '旧名店=会员>points|旧积分|',
    });
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'test-user');
    await service.getAllMerchants();
    await db.delete(db.merchants).go();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: MerchantManagePage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('新增商户'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '商户名称',
      ),
      '旧名店',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('核对旧模板归属'), findsOneWidget);
    expect(await service.getAllMerchants(), isEmpty);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(await service.getAllMerchants(), isEmpty);
    expect(find.text('保存'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认绑定此商户'));
    await tester.pumpAndSettle();
    expect((await service.getAllMerchants()).single.name, '旧名店');
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _CommitFailingDatabase extends AppDatabase {
  _CommitFailingDatabase() : super.test(NativeDatabase.memory());

  bool failNextCommit = false;

  @override
  Future<T> runOwnedTopLevelTransaction<T>(
    Future<T> Function(OwnedDatabaseWrite) action, {
    Future<void> Function(Object)? onFailure,
  }) {
    final fail = failNextCommit;
    failNextCommit = false;
    return super.runOwnedTopLevelTransaction((write) async {
      final result = await action(write);
      if (fail) throw StateError('injected callback-tail database failure');
      return result;
    }, onFailure: onFailure);
  }
}

class _FailingCatalogStore extends InMemorySharedPreferencesStore {
  _FailingCatalogStore(super.values, {required this.throwsOnSave})
    : super.withData();

  final bool throwsOnSave;
  bool fail = true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (fail &&
        key == 'flutter.merchant_equity_catalogs_by_id/v2/initial/test-user') {
      if (throwsOnSave) throw StateError('injected preferences failure');
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

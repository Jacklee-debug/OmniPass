import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/device_manage_page.dart';
import 'package:omnipass/features/auth/presentation/device_unlock_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('行业自定义（schema v7 字段）', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'user-a');
    });
    tearDown(() async {
      await db.close();
    });

    test('新增行业保存子分类归属与默认分类', () async {
      final id = await service.insertPlatformCategory(
        PlatformCategoryCompanion.insert(
          name: '母婴用品',
          subCatKey: const Value('超市卡'),
          defaultAssetCategory: const Value('daily'),
        ),
      );
      final cats = await service.getAllPlatformCategories();
      final mine = cats.firstWhere((c) => c.id == id);
      expect(mine.subCatKey, '超市卡');
      expect(mine.defaultAssetCategory, 'daily');
    });

    test('编辑行业改名与归属', () async {
      final id = await service.insertPlatformCategory(
        PlatformCategoryCompanion.insert(name: '宠物'),
      );
      await service.updatePlatformCategory(
        PlatformCategoryCompanion(
          id: Value(id),
          name: const Value('宠物服务'),
          subCatKey: const Value('礼品卡'),
          defaultAssetCategory: const Value('daily'),
        ),
      );
      final cats = await service.getAllPlatformCategories();
      final mine = cats.firstWhere((c) => c.id == id);
      expect(mine.name, '宠物服务');
      expect(mine.subCatKey, '礼品卡');
    });

    test('删除行业', () async {
      final id = await service.insertPlatformCategory(
        PlatformCategoryCompanion.insert(name: '临时行业'),
      );
      await service.deletePlatformCategory(id);
      final cats = await service.getAllPlatformCategories();
      expect(cats.any((c) => c.id == id), isFalse);
    });

    test('删除行业拒绝含平台的行业（DAO 数据面）', () async {
      final catId = await service.insertPlatformCategory(
        PlatformCategoryCompanion.insert(name: '有平台的行业'),
      );
      await service.insertMerchant(
        MerchantsCompanion.insert(
          name: '某平台',
          category: 'custom',
          platformCategoryId: Value(catId),
        ),
      );
      final merchants = await service.getMerchantsByPlatformCategory(catId);
      // 业务规则：平台管理页会据 merchants 非空拒绝删除；数据面应可见该平台
      expect(merchants, hasLength(1));
    });
  });

  group('B2 页面 smoke', () {
    testWidgets('设备互信管理页渲染', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const MaterialApp(home: DeviceManagePage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('设备互信'), findsOneWidget);
      expect(find.textContaining('设备互信已暂停'), findsOneWidget);
      expect(find.text('添加设备'), findsNothing);
    });

    testWidgets('手机扫码解锁暂停页渲染（无QR、可返回）', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(home: DeviceUnlockPage(onUnlocked: (_) {})),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('设备互信已暂停'), findsOneWidget);
      expect(find.text('手机扫码解锁'), findsOneWidget);
      expect(find.text('返回用密码登录'), findsOneWidget);
      // 主动卸载暂停页面。
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
    });
  });
}

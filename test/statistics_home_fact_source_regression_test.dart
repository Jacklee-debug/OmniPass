import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    SharedPreferences.setMockInitialValues({
      'auto_backup': false,
      'expiry_reminder_enabled': false,
    });
  });
  tearDown(() => db.close());

  Future<void> showHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'home dormant and attention show current item units, never parent balance or date',
    (tester) async {
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 10);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'typed account',
        initialBalance: 999,
        effectiveUntil: DateTime(2000),
      );
      await db.updateAsset(
        AssetBaseCompanion(id: Value(id), acquiredAt: Value(DateTime(2000))),
        userId: 'A',
      );
      for (final row in [('元', 80.0), ('美元', 20.0)]) {
        await service.addItem(
          assetId: id,
          itemType: 'balance',
          name: row.$1,
          unit: row.$1,
          baseline: 500,
          current: row.$2,
          expiresAt: upcoming,
        );
      }
      await showHome(tester);
      final tile = find.ancestor(
        of: find.text('typed account'),
        matching: find.byType(ListTile),
      );
      expect(
        find.descendant(of: tile, matching: find.text('80 元 · 20 美元')),
        findsOneWidget,
      );
      expect(find.text('余额: 80 元 · 余额: 20 美元'), findsWidgets);
      expect(find.text('999 元'), findsNothing);
      expect(find.text(DateFormat('MM/dd').format(upcoming)), findsWidgets);
      expect(find.text('01/01'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  Future<int> account({required DateTime? parentExpiry}) async {
    return service.createStoredValueAsset(
      platformId: 1,
      name: 'account',
      initialBalance: 999,
      effectiveUntil: parentExpiry,
    );
  }

  test(
    'deleting the last item must not revive legacy balance or expiry',
    () async {
      final id = await account(parentExpiry: DateTime(2000));
      await db.updateAsset(
        AssetBaseCompanion(id: Value(id), acquiredAt: Value(DateTime(2000))),
        userId: 'A',
      );
      final itemId = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'migrated',
        unit: '元',
        current: 80,
      );
      await service.recordChange(itemId: itemId, txType: 'consume', amount: 10);
      final original = (await service.getTransactions(id)).single;
      final parentBefore = (await db.getAssetById(id, userId: 'A'))!.toJson();
      await service.deleteItem(itemId);
      expect(await service.getItems(id), isEmpty);
      final retained = (await service.getTransactions(id)).single;
      expect(retained.toJson(), {...original.toJson(), 'itemId': null});
      expect(
        (await db.getAssetById(id, userId: 'A'))!.toJson(),
        parentBefore,
        reason: 'deletion must preserve the parent and its fact-source marker',
      );
      final stats = await service.getStatistics();
      expect(stats['currentByTypeAndUnit'], isEmpty);
      expect(stats['expiredCount'], 0);
      expect(await service.getExpiredAssets(), isEmpty);
      expect(await service.getDormantAssets(), isEmpty);
    },
  );

  testWidgets(
    'cleared typed account does not revive parent value in home recent cards',
    (tester) async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'cleared account',
        initialBalance: 999,
        effectiveUntil: DateTime(2000),
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
        current: 80,
      );
      await service.deleteItem(item);
      expect(
        (await db.getAssetById(id, userId: 'A'))!.itemsAuthoritative,
        isTrue,
      );
      expect((await service.getStatistics())['currentByTypeAndUnit'], isEmpty);
      await showHome(tester);
      // 「最近新增」已并入「最近操作」：首页不再单独渲染一张新增卡。
      expect(find.text('最近新增（7天内）'), findsNothing);
      expect(find.text('最近操作'), findsOneWidget);
      expect(find.text('999 元'), findsNothing);
      // 只有「最近操作」一张卡展示这条权益；「最近新增」已合并。
      expect(find.text('暂无条目'), findsOneWidget);
      expect(find.text('01/01'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'zero current and absent item date suppress positive expired parent attention',
    (tester) async {
      final id = await account(parentExpiry: DateTime(2000));
      await db.updateAsset(
        AssetBaseCompanion(
          id: Value(id),
          acquiredAt: Value(DateTime(2000)),
          createdAt: Value(DateTime(2000)),
        ),
        userId: 'A',
      );
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'intentionally cleared',
        baseline: 100,
        current: 0,
        unit: '元',
      );
      final stats = await service.getStatistics();
      expect(stats['currentByTypeAndUnit'], {
        'balance': {'元': 0.0},
      });
      expect(stats['expiredCount'], 0);
      expect(stats['expiringCount'], 0);
      expect(stats['expiryTimeline'], isEmpty);
      await showHome(tester);
      expect(find.text('一切正常，暂无需要关注的权益'), findsOneWidget);
      expect(find.text('💤 沉睡余额（60 天未消费）'), findsNothing);
      // 统计卡标签「已过期」常驻；关注卡若出现会多一个同名文本。
      expect(find.text('已过期'), findsOneWidget);
      expect(find.text('余额: 0 元'), findsOneWidget);
      expect(find.text('999 元'), findsNothing);
      expect((await service.getItems(id)).single.current, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'genuine no-item legacy retains parent balance and deadline projection',
    (tester) async {
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 10);
      final id = await account(parentExpiry: upcoming);
      await db.updateAsset(
        AssetBaseCompanion(
          id: Value(id),
          acquiredAt: Value(DateTime(2000)),
          createdAt: Value(DateTime(2000)),
        ),
        userId: 'A',
      );
      final stats = await service.getStatistics();
      expect(stats['currentByTypeAndUnit'], {
        'balance': {'元': 999.0},
      });
      expect(stats['expiringCount'], 1);
      expect(stats['expiredCount'], 0);
      expect(stats['expiryTimeline'], {
        '${upcoming.year}-${upcoming.month.toString().padLeft(2, '0')}': 1,
      });
      expect(
        (await service.getExpiringAssets()).single.asset.effectiveUntil,
        upcoming,
      );
      await showHome(tester);
      expect(find.text('💤 沉睡余额（60 天未消费）'), findsOneWidget);
      expect(find.text('999 元'), findsWidgets);
      expect(find.text(DateFormat('MM/dd').format(upcoming)), findsOneWidget);
      expect(await service.getItems(id), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'statistics and expiry list share the same exact 30-day window',
    () async {
      final now = DateTime.now();
      final id = await account(parentExpiry: null);
      // 用 31 天确保跨日历天：calendarDaysUntil 按日期差计算，
      // 30d12h 在上午运行时仍落在第 30 个日历日，会被算作窗口内。
      await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'outside window',
        expiresAt: now.add(const Duration(days: 31)),
      );
      expect(await service.getExpiringAssets(), isEmpty);
      expect((await service.getStatistics())['expiringCount'], 0);
    },
  );

  test(
    'multiple item dates count an account once using the earliest deadline',
    () async {
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 10);
      final id = await account(parentExpiry: DateTime(2000));
      for (final date in [
        upcoming.add(const Duration(days: 40)),
        upcoming,
        upcoming,
      ]) {
        await service.addItem(
          assetId: id,
          itemType: 'membership',
          name: 'deadline',
          expiresAt: date,
        );
      }
      final stats = await service.getStatistics();
      expect(stats['totalCount'], 1);
      expect(stats['expiringCount'], 1);
      expect(stats['expiredCount'], 0);
      expect(stats['expiryTimeline'], {
        '${upcoming.year}-${upcoming.month.toString().padLeft(2, '0')}': 1,
      });
      expect(
        (await service.getExpiringAssets()).single.asset.effectiveUntil,
        upcoming,
      );
      await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'overdue',
        expiresAt: DateTime(2001),
      );
      final overdue = await service.getStatistics();
      expect(overdue['expiredCount'], 0);
      expect(overdue['partiallyExpiredCount'], 1);
      expect(overdue['expiringCount'], 1);
      expect(await service.getExpiringAssets(), hasLength(1));
      expect(
        (await service.getExpiredAssets()).single.asset.effectiveUntil,
        DateTime(2001),
      );
    },
  );

  test(
    'expiry lists project item deadlines without reviving stale parent dates',
    () async {
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 10);
      final stalePast = DateTime(2000);
      final due = await account(parentExpiry: stalePast);
      await service.addItem(
        assetId: due,
        itemType: 'balance',
        name: 'due',
        current: 80,
        expiresAt: upcoming,
      );
      final overdue = await account(
        parentExpiry: now.add(const Duration(days: 400)),
      );
      await service.addItem(
        assetId: overdue,
        itemType: 'service',
        name: 'overdue',
        expiresAt: stalePast,
      );
      final undated = await account(parentExpiry: upcoming);
      await service.addItem(
        assetId: undated,
        itemType: 'balance',
        name: 'undated',
      );
      final legacy = await account(parentExpiry: upcoming);

      final expiring = await service.getExpiringAssets();
      expect(expiring.map((a) => a.asset.id), [due, legacy]);
      expect(expiring.first.asset.effectiveUntil, upcoming);
      final expired = await service.getExpiredAssets();
      expect(expired.map((a) => a.asset.id), [overdue]);
      expect(expired.single.asset.effectiveUntil, stalePast);
      expect(
        (await db.getAssetById(due, userId: 'A'))!.effectiveUntil,
        stalePast,
      );
    },
  );

  test(
    'statistics dates use item facts, including an absent item deadline',
    () async {
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 10);
      final staleFuture = now.add(const Duration(days: 400));
      final stalePast = DateTime(2000);
      final due = await account(parentExpiry: stalePast);
      await service.addItem(
        assetId: due,
        itemType: 'balance',
        name: 'fact',
        current: 80,
        expiresAt: upcoming,
      );
      final overdue = await account(parentExpiry: staleFuture);
      await service.addItem(
        assetId: overdue,
        itemType: 'membership',
        name: 'fact',
        expiresAt: stalePast,
      );
      final undated = await account(parentExpiry: staleFuture);
      await service.addItem(
        assetId: undated,
        itemType: 'balance',
        name: 'undated',
        current: 0,
      );

      final stats = await service.getStatistics();
      expect(stats['expiringCount'], 1);
      expect(stats['expiredCount'], 1);
      expect(stats['expiryTimeline'], {
        '${upcoming.year}-${upcoming.month.toString().padLeft(2, '0')}': 1,
      });
      expect(
        (await db.getAssetById(due, userId: 'A'))!.effectiveUntil,
        stalePast,
      );
      expect(
        (await db.getAssetById(undated, userId: 'A'))!.remainingValue,
        999,
      );
    },
  );

  for (final home in [true, false]) {
    testWidgets(
      'undated subscription shows unknown term on ${home ? "home" : "list"}',
      (tester) async {
        await service.createSubscriptionAsset(
          platformId: 1,
          name: 'unknown term',
        );
        if (home) {
          await showHome(tester);
        } else {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                assetServiceProvider.overrideWithValue(service),
                sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
              ],
              child: const MaterialApp(home: AssetListPage()),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pumpAndSettle();
        }
        expect(find.text('期限未设置'), findsWidgets);
        expect(find.text('0 天'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

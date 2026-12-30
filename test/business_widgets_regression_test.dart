import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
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
  Future<void> show(WidgetTester tester, Widget page) async {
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
        child: MaterialApp(home: page),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
  }

  Future<int> oldAsset({double balance = 0}) async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'old account',
      initialBalance: balance,
    );
    await db.updateAsset(
      AssetBaseCompanion(
        id: Value(id),
        createdAt: Value(DateTime(2000)),
        acquiredAt: Value(DateTime(2000)),
      ),
      userId: 'A',
    );
    return id;
  }

  testWidgets(
    'item-only attention remains visible with no recently added assets',
    (tester) async {
      final id = await oldAsset();
      await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'insurance',
        expiresAt: DateTime.now().add(const Duration(days: 10)),
      );
      await show(tester, const HomePage());
      // 条目到期与权益到期合并成一张卡：这里由权益级卡片代表，
      // 不再额外渲染一张「到期事项」，避免同一条权益出现两次。
      expect(find.text('即将到期（30天内）'), findsOneWidget);
      expect(find.text('⚠️ 到期事项（30 天内）'), findsNothing);
      expect(find.text('一切正常，暂无需要关注的权益'), findsNothing);
      expect(find.text('最近新增（7天内）'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'dormant-only attention remains visible with no recently added assets',
    (tester) async {
      await oldAsset(balance: 80);
      await show(tester, const HomePage());
      expect(find.text('💤 沉睡余额（60 天未消费）'), findsOneWidget);
      expect(find.text('一切正常，暂无需要关注的权益'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('empty attention checks all results', (tester) async {
    await oldAsset();
    await show(tester, const HomePage());
    expect(find.text('一切正常，暂无需要关注的权益'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'detail uses typed current baseline and service state without quantity actions',
    (tester) async {
      final id = await oldAsset();
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'visits',
        unit: '次',
        baseline: 10,
        current: 3,
      );
      await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'insurance',
        state: '有效',
        expiresAt: DateTime.now().add(const Duration(days: 10)),
      );
      await show(tester, AssetDetailPage(assetId: id));
      expect(find.textContaining('剩余：3 次 · 总量：10 次'), findsWidgets);
      expect(find.textContaining('状态：有效'), findsWidgets);
      final tile = find
          .ancestor(
            of: find.text('insurance').first,
            matching: find.byType(Padding),
          )
          .first;
      expect(
        find.descendant(of: tile, matching: find.text('消费')),
        findsNothing,
      );
      expect(
        find.descendant(of: tile, matching: find.text('充值')),
        findsNothing,
      );
      expect(
        find.descendant(of: tile, matching: find.text('续费')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'statistics displays balance credits debt as separate typed quantities',
    (tester) async {
      final id = await oldAsset(balance: 999);
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'money',
        unit: '元',
        current: 80,
      );
      await service.addItem(
        assetId: id,
        itemType: 'credit',
        name: 'credit',
        unit: '元',
        current: 900,
      );
      await service.addItem(
        assetId: id,
        itemType: 'debt',
        name: 'debt',
        unit: '元',
        current: 50,
      );
      await show(tester, const StatisticsPage());
      expect(find.text('余额 · 80 元'), findsOneWidget);
      expect(find.text('信用额度 · 900 元'), findsOneWidget);
      expect(find.text('欠款 · 50 元'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

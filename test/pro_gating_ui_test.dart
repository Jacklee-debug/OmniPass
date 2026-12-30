// 免费版可见但锁住：统计分层、凭据保险箱置灰；开源构建（全功能）不受影响。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/billing/pro_entitlement.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_credential_section.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';

import 'support/auth_secure_storage_backend.dart';

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  test('加载已购状态后自动刷新权限监听者', () async {
    SharedPreferences.setMockInitialValues({ProEntitlement.prefsKey: true});
    final entitlement = ProEntitlement(storeBuild: true);
    final container = ProviderContainer(
      overrides: [proEntitlementProvider.overrideWithValue(entitlement)],
    );
    addTearDown(entitlement.dispose);
    addTearDown(container.dispose);
    final subscription = container.listen(isProProvider, (_, _) {});
    expect(subscription.read(), isFalse);
    await entitlement.load();
    await container.pump();
    expect(subscription.read(), isTrue);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    await service.createSubscriptionAsset(
      platformId: 1,
      name: 'ChatGPT 软件订阅',
      categoryId: 'tools',
      cashDirection: 'out',
      paidAmountCents: 144275,
      paidCurrency: 'CNY',
      paidBaseCents: 144275,
    );
  });

  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget page,
    ProEntitlement pro,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
          proEntitlementProvider.overrideWithValue(pro),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('免费版统计页：只有总览与分类，花销分析锁住', (tester) async {
    await pump(
      tester,
      const StatisticsPage(),
      ProEntitlement(storeBuild: true),
    );

    expect(find.text('更多统计'), findsOneWidget);
    expect(find.text('花了多少钱'), findsNothing);
    expect(find.text('订阅约定价估算'), findsNothing);
    expect(find.text('浪费'), findsNothing);
  });

  testWidgets('Pro 统计页：花销与浪费分析都在', (tester) async {
    await pump(
      tester,
      const StatisticsPage(),
      ProEntitlement(storeBuild: false),
    );

    expect(find.text('花了多少钱'), findsOneWidget);
    expect(find.text('订阅约定价估算'), findsOneWidget);
    expect(find.text('另有 1 项订阅约定价或币种未确认'), findsOneWidget);
    expect(find.text('更多统计'), findsNothing);
  });

  testWidgets('免费版凭据区：显示锁定卡片，不展开输入', (tester) async {
    await pump(
      tester,
      const Scaffold(body: AssetCredentialSection(assetId: 1)),
      ProEntitlement(storeBuild: true),
    );

    expect(find.text('账号密码'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
  });

  testWidgets('开源构建凭据区：正常展开，不出现锁定卡片', (tester) async {
    await pump(
      tester,
      const Scaffold(body: AssetCredentialSection(assetId: 1)),
      ProEntitlement(storeBuild: false),
    );

    expect(find.byType(ExpansionTile), findsOneWidget);
  });
}

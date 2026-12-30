// 流水区块 UI：默认折叠不查询、展开后列出、按事件改支付信息。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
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

  testWidgets('流水区默认折叠，展开后才出现记录', (tester) async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '订阅 A',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
    );
    await show(tester, AssetDetailPage(assetId: assetId));

    expect(find.text('流水'), findsOneWidget);
    expect(find.textContaining('实付 ¥199'), findsNothing,
        reason: '折叠状态不应渲染流水行');

    await tester.tap(find.text('流水'));
    await tester.pumpAndSettle();

    expect(find.textContaining('实付 ¥199'), findsOneWidget);
  });

  testWidgets('清空金额：提示同时清币种，保存后库里金额与币种都为空', (tester) async {
    final assetId = await service.createSubscriptionAsset(
      platformId: 1,
      name: '订阅 B',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
    );
    await show(tester, AssetDetailPage(assetId: assetId));

    await tester.tap(find.text('流水'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('实付 ¥199'));
    await tester.pumpAndSettle();

    expect(find.text('修改支付：开通'), findsOneWidget);
    await tester.tap(find.text('清空').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('同时清空币种'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final row = (await db.select(db.transactionLedger).get()).single;
    expect(row.paidAmountCents, isNull);
    expect(row.paidCurrency, isNull);
    expect(row.cashDirection, 'out');
  });
}

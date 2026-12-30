import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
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

/// 手机窄屏（360 x 780 逻辑像素）= 早期安卓与小屏 iPhone 的常见宽度。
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

  Future<void> showNarrow(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(360, 780);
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
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('B-1 首页四张统计卡在 360 宽不溢出', (tester) async {
    await service.createStoredValueAsset(
      platformId: 1,
      name: '储值卡',
      initialBalance: 100,
    );
    await showNarrow(tester, const HomePage());

    expect(find.text('总数'), findsOneWidget);
    expect(find.text('已过期'), findsWidgets);
    expect(find.text('即将到期'), findsOneWidget);
    expect(find.text('正常'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B-2 分类筛选在 360 宽横向滚动且不溢出', (tester) async {
    await showNarrow(tester, const AssetListPage());

    expect(find.byType(AssetListPage), findsOneWidget);
    expect(find.textContaining('全部'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B-3 新增商户弹窗在 360 宽不溢出', (tester) async {
    await showNarrow(tester, const MerchantManagePage());

    await tester.tap(find.text('新增商户').first);
    await tester.pumpAndSettle();

    expect(find.text('商户名称'), findsOneWidget);
    expect(find.text('权益类型与条目模板'), findsOneWidget);
    expect(find.text('模板仅用于之后添加的权益。已有条目、余额和流水保持不变。'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
  });

  testWidgets('B-5 添加权益页条目明细在 360 宽不溢出', (tester) async {
    await showNarrow(tester, const AddAssetPage());
    await tester.scrollUntilVisible(
      find.text('权益条目明细'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('权益条目明细'), findsOneWidget);
    await tester.ensureVisible(find.text('添加条目'));
    await tester.tap(find.text('添加条目'));
    await tester.pumpAndSettle();
    final current = find.byKey(const ValueKey('item-current'));
    await tester.ensureVisible(current);
    await tester.enterText(current, '8');
    await tester.enterText(find.byKey(const ValueKey('item-baseline')), '12');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect(find.text('总次数（选填）'), findsWidgets);
    expect(find.text('剩余次数'), findsWidgets);
    expect(find.text('8'), findsWidgets);
    expect(find.text('12'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

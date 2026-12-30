import 'package:omnipass/core/widgets/app_dropdown.dart';
// 选完权益类型后条目自动就位（真机问题：软件授权只有一条余额 0.00 元）。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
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
    SharedPreferences.setMockInitialValues({'auto_backup': false});
  });
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1200);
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
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> choose(
    WidgetTester tester,
    String merchant,
    String variety,
  ) async {
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is DropdownButtonFormField<String> &&
            w.decoration.labelText == '选择商户',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(merchant).last);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(AppDropdownFormField<String>).first);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('选择权益类型'),
      findsWidgets,
      reason: '选择器应弹出底部面板，并在标题里带上商户名',
    );
    await tester.tap(find.text(variety).last);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    // Contact and subscription fields put the lazy item rows below this viewport.
    // Verify the selected template after scrolling through the real form.
    await tester.scrollUntilVisible(
      find.text(variety == '软件订阅' ? '服务期' : 'API 用量包'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('ChatGPT + 软件订阅：条目自动是「服务期」并按月', (tester) async {
    await pump(tester);
    await choose(tester, 'OpenAI · ChatGPT', '软件订阅');

    expect(find.text('服务期'), findsWidgets);
    expect(find.textContaining('按月'), findsWidgets);
    // 不再出现默认的「余额」条目
    expect(find.text('储值余额'), findsNothing);
  });

  testWidgets('ChatGPT + API 额度：条目自动是「API 用量包」', (tester) async {
    await pump(tester);
    await choose(tester, 'OpenAI · ChatGPT', 'API 额度');

    expect(find.text('API 用量包'), findsWidgets);
  });
}

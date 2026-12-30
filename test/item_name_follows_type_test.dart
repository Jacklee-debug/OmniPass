// 条目明细：换类型后名称必须换，不能留旧类型的「储值余额」。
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

  testWidgets('明确选择类型后才更换名称与单位', (tester) async {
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

    expect(find.text('储值余额'), findsNothing);
    await tester.tap(find.text('添加条目'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('kind-balance')));
    await tester.pumpAndSettle();
    expect(find.text('储值余额'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('kind-times')));
    await tester.pumpAndSettle();
    expect(find.text('储值余额'), findsNothing);
    expect(find.text('可用次数'), findsWidgets);
    await tester.enterText(find.byKey(const ValueKey('item-current')), '5');
    await tester.pumpAndSettle();
    expect(find.text('次'), findsWidgets, reason: '单位要跟着类型变成「次」');
  });
}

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

/// macOS/桌面走查 M1/M2 的布局证据：
/// 宽屏左右对照，窄屏上下展开，两套都不溢出。
class _Session extends SessionManager {
  _Session(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpAddPage(WidgetTester tester, Size size) async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_Session(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('权益条目明细'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('M1 宽屏 1000 信息与条目同侧，账号在辅助栏', (tester) async {
    await pumpAddPage(tester, const Size(1000, 900));
    final info = tester.getTopLeft(find.text('权益信息'));
    final items = tester.getTopLeft(find.text('权益条目明细'));
    expect((items.dx - info.dx).abs(), lessThan(5));
    expect(items.dy, greaterThan(info.dy));
    expect(
      tester.getTopLeft(find.text('账号与联系信息')).dx,
      greaterThan(info.dx + 300),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('M2 窄窗口 710 条目先于联系方式', (tester) async {
    await pumpAddPage(tester, const Size(710, 900));
    final info = tester.getTopLeft(find.text('账号与联系信息'));
    final items = tester.getTopLeft(find.text('权益条目明细'));
    expect(items.dy, lessThan(info.dy));
    expect((items.dx - info.dx).abs(), lessThan(5));
    expect(tester.takeException(), isNull);
  });
}

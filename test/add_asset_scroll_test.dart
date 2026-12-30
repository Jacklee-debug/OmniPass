// 添加权益页滚动回归：滚到底后必须能滚回顶部。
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

  testWidgets('滚到底后能滚回顶部', (tester) async {
    tester.view.physicalSize = const Size(900, 420);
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

    final list = find.byType(SingleChildScrollView).first;
    final states = tester.stateList<ScrollableState>(find.byType(Scrollable));
    final position = states
        .map((s) => s.position)
        .reduce((a, b) => a.maxScrollExtent >= b.maxScrollExtent ? a : b);
    for (final st in states) {
      // ignore: avoid_print
      print(
        'scrollable axis=${st.position.axis} max=${st.position.maxScrollExtent} viewport=${st.position.viewportDimension}',
      );
    }
    // ignore: avoid_print
    print(
      'listviews=${find.byType(ListView).evaluate().length} '
      'scrollables=${states.length}',
    );

    await tester.drag(list, const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0), reason: '必须能向下滚动');

    expect(find.byType(Scrollbar), findsWidgets, reason: '滚动条可见，滚轮被吞时也能拖回');

    await tester.drag(list, const Offset(0, 2000));
    await tester.pumpAndSettle();
    expect(position.pixels, 0, reason: '必须能滚回顶部');
    expect(find.text('权益名称（默认=商户+权益类型）'), findsOneWidget);
  });
}

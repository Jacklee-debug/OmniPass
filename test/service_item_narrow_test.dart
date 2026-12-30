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

class _Session extends SessionManager {
  _Session(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

/// 手机宽度下选「软件订阅」，期限段必须放得下周期与自动续费，且不溢出。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('窄屏服务型条目：周期与自动续费在期限段内，不溢出', (tester) async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    tester.view.physicalSize = const Size(390, 1000);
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

    final selected = (await service.getAllMerchants()).firstWhere(
      (m) => m.name == 'ChatGPT',
    );
    tester
        .widget<DropdownButton<String>>(
          find.descendant(
            of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
            matching: find.byType(DropdownButton<String>),
          ),
        )
        .onChanged!(selected.id.toString());
    await tester.pumpAndSettle();
    final variety = tester
        .widgetList<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .firstWhere((d) => d.items!.any((e) => e.value == '软件订阅'));
    variety.onChanged!('软件订阅');
    await tester.pumpAndSettle();
    expect(find.text('切换权益类型'), findsNothing);

    expect(find.textContaining('按月'), findsWidgets, reason: '服务型条目要显示付费周期');
    expect(find.text('自动续费'), findsWidgets);
    expect(tester.takeException(), isNull, reason: '期限段不能溢出');
  });
}

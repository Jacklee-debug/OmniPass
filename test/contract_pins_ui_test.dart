// 契约 9.8 的展示文案钉扎：已知实付 / 尚未确认的金额 / 历史待确认 三条必须同时可读。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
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

  testWidgets('契约 9.8：已知实付/金额未知/历史待确认 三条文案同时出现', (tester) async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    SharedPreferences.setMockInitialValues({
      'auto_backup': false,
      'expiry_reminder_enabled': false,
    });

    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'pin',
      initialBalance: 1,
    );
    Future<void> row(String type, String? direction, int? cents) => db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: id,
            txType: type,
            txDirection: 'out',
            txAmount: 0,
            cashDirection: Value(direction),
            paidAmountCents: Value(cents),
            paidCurrency: Value(cents == null ? null : 'CNY'),
          ),
        );
    await row('purchase', 'out', 128000);
    await row('purchase', 'out', null); // 9.2：out + 金额未知
    await row('purchase', 'none', null); // 方向 none：无现金事件，不计未知
    await row('adjust', null, null); // 9.3：方向未确认

    tester.view.physicalSize = const Size(1600, 3000);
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
        child: const MaterialApp(home: StatisticsPage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('已知实付：CNY ¥1280'), findsOneWidget);
    expect(find.textContaining('另有 1 笔确定支出金额未知'), findsOneWidget);
    expect(find.textContaining('历史性质待确认 1 条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

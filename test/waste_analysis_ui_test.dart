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
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('统计页显示浪费金额与按月聚合', (tester) async {
    final id = await db
        .into(db.assetBase)
        .insert(
          AssetBaseCompanion.insert(
            userId: 'A',
            platformId: 1,
            assetType: 'stored_value',
            name: const Value('洗车 10 次卡'),
            totalValue: const Value(10),
            remainingValue: const Value(3),
            valueUnit: const Value('次'),
            effectiveUntil: Value(DateTime(2026, 9, 30)),
          ),
        );
    await db.insertItem(
      AssetItemsCompanion.insert(
        userId: 'A',
        assetId: id,
        itemType: 'times',
        name: '洗车 10 次',
        unit: const Value('次'),
        baseline: const Value(10),
        current: const Value(3),
        expiresAt: Value(DateTime(2026, 9, 30)),
      ),
    );
    await db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion.insert(
            assetId: id,
            txType: 'purchase',
            txDirection: 'in',
            txAmount: 10,
            txUnit: const Value('次'),
            paidAmountCents: const Value(30000),
            paidCurrency: const Value('CNY'),
            cashDirection: const Value('out'),
          ),
        );

    await show(tester, const StatisticsPage());

    expect(find.text('浪费（过期未用完）'), findsOneWidget);
    expect(find.text('已知浪费：¥90'), findsOneWidget);
    expect(find.textContaining('2026-09'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有过期浪费时显示空态', (tester) async {
    await show(tester, const StatisticsPage());

    expect(find.text('暂无过期未用完的权益'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

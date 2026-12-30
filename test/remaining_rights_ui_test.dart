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

  testWidgets('统计页剩余权益按资产展开「还剩什么」', (tester) async {
    tester.view.physicalSize = const Size(1600, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final id = await db
        .into(db.assetBase)
        .insert(
          AssetBaseCompanion.insert(
            userId: 'A',
            platformId: 1,
            assetType: 'stored_value',
            name: const Value('健身房'),
            totalValue: const Value(10),
            remainingValue: const Value(3),
            valueUnit: const Value('次'),
            effectiveUntil: Value(DateTime(2027, 3, 1)),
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
        expiresAt: Value(DateTime(2027, 3, 1)),
      ),
    );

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
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pumpAndSettle();

    expect(find.text('剩余权益'), findsOneWidget);
    expect(find.text('健身房'), findsOneWidget);

    // 展开资产，看条目明细
    await tester.tap(find.text('健身房'));
    await tester.pumpAndSettle();

    expect(find.text('洗车 10 次'), findsOneWidget);
    expect(find.textContaining('剩余 3 次'), findsOneWidget);
    expect(find.textContaining('到期 2027-03-01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

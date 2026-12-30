import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/features/asset/presentation/points_reconciliation_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  late int id, item;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    id = await service.createPointsAsset(
      platformId: 1,
      name: 'legacy',
      initialPoints: 100,
    );
    item = await service.addItem(
      assetId: id,
      itemType: 'points',
      unit: '分',
      name: 'zero',
      baseline: 20,
    );
  });
  tearDown(() => db.close());
  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PointsReconciliationPage(assetId: id, service: service),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pumpAndSettle();
  }

  Future<void> draft(WidgetTester tester) async {
    await tester.enterText(find.byKey(ValueKey('current-$item')), '80');
    await tester.tap(find.byKey(ValueKey('confirm-$item')));
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.text('确认采用绝对值'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('明确确认保存'));
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('source comparison is readable without decoding raw JSON', (
    tester,
  ) async {
    await mount(tester);
    expect(find.textContaining('旧父余额：100'), findsOneWidget);
    expect(find.textContaining('旧积分扩展累计：'), findsOneWidget);
    expect(find.textContaining('旧批次：'), findsOneWidget);
    expect(find.textContaining('历史流水：'), findsOneWidget);
    expect(find.textContaining('到期类别：'), findsOneWidget);
  });
  testWidgets('cancelled explicit confirmation writes no table or sequence', (
    tester,
  ) async {
    await mount(tester);
    await draft(tester);
    final before = await allRows(db);
    await tester.tap(find.text('确认采用绝对值'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '取消').last);
    await tester.pumpAndSettle();
    expect(await allRows(db), before);
  });
  testWidgets(
    'stale confirmation shows zero-write warning and permits fresh retry',
    (tester) async {
      await mount(tester);
      await draft(tester);
      await service.rechargeItem(item, 1);
      final before = await allRows(db);
      await confirm(tester);
      expect(find.textContaining('staleSnapshot'), findsOneWidget);
      expect(await allRows(db), before);
      await tester.runAsync(() async {
        await tester.tap(find.text('重新读取证据'));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pumpAndSettle();
      await draft(tester);
      await confirm(tester);
      expect((await service.getItem(item))!.current, 80);
    },
  );
  testWidgets('transaction failure stays retryable without changing current', (
    tester,
  ) async {
    await mount(tester);
    await draft(tester);
    await db.customStatement(
      "CREATE TRIGGER a10_ui_fail BEFORE INSERT ON points_reconciliation_operations BEGIN SELECT RAISE(ABORT,'synthetic'); END",
    );
    final before = await allRows(db);
    await confirm(tester);
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(await allRows(db), before);
    await db.customStatement('DROP TRIGGER a10_ui_fail');
    await confirm(tester);
    expect((await service.getItem(item))!.current, 80);
    expect(
      await db.select(db.pointsReconciliationOperations).get(),
      hasLength(1),
    );
  });
  testWidgets(
    'baseline checkbox is independent and saved only when explicitly selected',
    (tester) async {
      await mount(tester);
      await draft(tester);
      await tester.tap(find.byKey(ValueKey('baseline-confirm-$item')));
      await tester.pump();
      await tester.enterText(find.byKey(ValueKey('baseline-$item')), '120');
      await confirm(tester);
      expect((await service.getItem(item))!.baseline, 120);
    },
  );
}

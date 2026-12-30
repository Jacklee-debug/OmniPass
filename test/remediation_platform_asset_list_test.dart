import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'list-owner');
  });
  tearDown(() => db.close());
  Future<void> showList(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          assetServiceProvider.overrideWithValue(service),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: const MaterialApp(home: AssetListPage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('加载失败'), findsNothing);
  }

  Future<int> parent(String name, {double amount = 999}) =>
      service.createStoredValueAsset(
        platformId: 1,
        name: name,
        initialBalance: amount,
        effectiveUntil: DateTime(2000),
      );
  testWidgets(
    'DATA-06 actual list zero typed current and null date override stale parent',
    (tester) async {
      final id = await parent('typed zero');
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
        unit: '元',
        baseline: 50,
        current: 0,
      );
      await showList(tester);
      expect(find.text('余额: 0 元'), findsOneWidget);
      expect(find.text('0元'), findsOneWidget);
      expect(find.textContaining('999'), findsNothing);
      expect(find.textContaining('2000/01/01'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'DATA-06 actual list last-child deletion retains authoritative empty state',
    (tester) async {
      final id = await parent('typed deleted');
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
        unit: '元',
        current: 80,
      );
      await service.deleteItem(item);
      expect(
        (await db.getAssetById(id, userId: 'list-owner'))!.itemsAuthoritative,
        isTrue,
      );
      await showList(tester);
      expect(find.text('暂无条目'), findsOneWidget);
      expect(find.textContaining('999'), findsNothing);
      expect(find.textContaining('2000/01/01'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'DATA-06 actual list genuine no-typed legacy retains balance and parent date',
    (tester) async {
      await parent('legacy', amount: 88);
      await showList(tester);
      expect(find.text('88 元'), findsOneWidget);
      expect(find.text('88元'), findsOneWidget);
      expect(find.text('到期: 2000/01/01'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'DATA-06 sorting uses typed current instead of reversed stale parent balances',
    (tester) async {
      final low = await parent('typed-low', amount: 999);
      final high = await parent('typed-high', amount: 1);
      await service.addItem(
        assetId: low,
        itemType: 'balance',
        name: 'low',
        unit: '元',
        current: 2,
      );
      await service.addItem(
        assetId: high,
        itemType: 'balance',
        name: 'high',
        unit: '元',
        current: 20,
      );
      await showList(tester);
      await tester.tap(find.byIcon(Icons.sort));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按价值（高→低）'));
      await tester.pumpAndSettle();
      // 单列比 y，两列并排比 x——只验证阅读顺序，不绑定布局模式
      final highPos = tester.getTopLeft(find.text('typed-high'));
      final lowPos = tester.getTopLeft(find.text('typed-low'));
      expect(
        highPos.dy < lowPos.dy ||
            (highPos.dy == lowPos.dy && highPos.dx < lowPos.dx),
        isTrue,
      );
      expect(find.text('22元'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'DATA-06 refresh after deleting rendered final child does not reuse cached parent facts',
    (tester) async {
      final id = await parent('live delete');
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
        unit: '元',
        current: 80,
      );
      await showList(tester);
      expect(find.text('余额: 80 元'), findsOneWidget);
      await tester.runAsync(() => service.deleteItem(item));
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无条目'), findsOneWidget);
      expect(find.textContaining('999'), findsNothing);
      expect(find.textContaining('2000/01/01'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('DATA-06 typed multi-unit summary fits a narrow list card', (
    tester,
  ) async {
    final id = await parent('narrow card');
    for (final row in [
      ('balance', '元'),
      ('times', '次'),
      ('points', '积分'),
      ('mileage', '里程'),
    ]) {
      await service.addItem(
        assetId: id,
        itemType: row.$1,
        name: row.$1,
        unit: row.$2,
        current: 12,
      );
    }
    await showList(tester);
    tester.view.physicalSize = const Size(360, 2400);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'DATA-06 actual list separates typed units and uses item expiry',
    (tester) async {
      final id = await parent('multiple units');
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'yuan',
        unit: '元',
        current: 12,
        expiresAt: DateTime(2040, 2, 3),
      );
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'visits',
        unit: '次',
        current: 3,
      );
      await showList(tester);
      expect(find.text('余额: 12 元 · 次数: 3 次'), findsOneWidget);
      expect(find.text('到期: 2040/02/03'), findsOneWidget);
      expect(find.textContaining('999'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'committed deletion refreshes an already mounted list and keeps ledger history',
    (tester) async {
      final removed = await parent('removed asset');
      await parent('surviving asset');
      await service.recharge(removed, 5);
      final history = await (db.select(
        db.transactionLedger,
      )..where((row) => row.assetId.equals(removed))).get();
      expect(history, isNotEmpty);
      await showList(tester);
      expect(find.text('removed asset'), findsOneWidget);
      await tester.runAsync(() => service.deleteAsset(removed));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
      expect(
        (await (db.select(
          db.assetBase,
        )..where((row) => row.id.equals(removed))).getSingle()).isDeleted,
        isTrue,
      );
      expect(find.text('removed asset'), findsNothing);
      expect(find.text('surviving asset'), findsOneWidget);
      expect(
        await (db.select(
          db.transactionLedger,
        )..where((row) => row.assetId.equals(removed))).get(),
        history,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'batch deletion refreshes retained list without navigation or manual refresh',
    (tester) async {
      final first = await parent('first removed');
      final second = await parent('second removed');
      await parent('kept asset');
      await showList(tester);
      expect(find.text('first removed'), findsOneWidget);
      expect(find.text('second removed'), findsOneWidget);
      await tester.runAsync(() => service.batchDeleteAssets([first, second]));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
      expect(find.text('first removed'), findsNothing);
      expect(find.text('second removed'), findsNothing);
      expect(find.text('kept asset'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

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
    service = AssetService(db, currentUserId: () async => 'lifecycle-owner');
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

  testWidgets('列表按生命周期筛选：现存 / 已过期 / 全部', (tester) async {
    await service.createStoredValueAsset(
      platformId: 1,
      name: '长期卡',
      initialBalance: 100,
      effectiveUntil: DateTime(2030, 12, 31),
    );
    await service.createStoredValueAsset(
      platformId: 1,
      name: '过期卡',
      initialBalance: 50,
      effectiveUntil: DateTime(2020, 1, 1),
    );

    await showList(tester);

    // 默认「全部」：两张都在，过期卡带红色「已过期」标记
    expect(find.text('长期卡'), findsOneWidget);
    expect(find.text('过期卡'), findsOneWidget);
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('已过期 1'), findsOneWidget);
    expect(find.text('现存 1'), findsOneWidget);
    expect(find.text('全部 2'), findsOneWidget);

    // 只看已过期
    await tester.tap(find.text('已过期 1'));
    await tester.pumpAndSettle();
    expect(find.text('过期卡'), findsOneWidget);
    expect(find.text('长期卡'), findsNothing);

    // 只看现存
    await tester.tap(find.text('现存 1'));
    await tester.pumpAndSettle();
    expect(find.text('长期卡'), findsOneWidget);
    expect(find.text('过期卡'), findsNothing);

    // 回到全部
    await tester.tap(find.text('全部 2'));
    await tester.pumpAndSettle();
    expect(find.text('长期卡'), findsOneWidget);
    expect(find.text('过期卡'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('30 天内到期显示「即将到期」', (tester) async {
    await service.createStoredValueAsset(
      platformId: 1,
      name: '快到期卡',
      initialBalance: 20,
      effectiveUntil: DateTime.now().add(const Duration(days: 10)),
    );

    await showList(tester);

    expect(find.text('快到期卡'), findsOneWidget);
    expect(find.text('即将到期'), findsOneWidget);
    // 没有已过期权益时「现存 = 全部」，生命周期筛选整行不显示（减少噪音）。
    expect(find.text('现存 1'), findsNothing);
    expect(find.text('已过期 0'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

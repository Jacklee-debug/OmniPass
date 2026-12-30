import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/lifecycle/asset_lifecycle.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<void> edit(AssetDetail before, {List<AssetItemsCompanion>? items}) =>
      service.updateAssetProfile(
        expected: before,
        asset: AssetBaseCompanion(
          id: Value(before.asset.id),
          bindingPhone: const Value('123'),
        ),
        items:
            items ??
            before.items
                .map((item) => AssetItemsCompanion(id: Value(item.id)))
                .toList(),
        operationId: 'edit-${before.asset.id}',
        admissionLease: SessionNotificationAction.captureBusinessLease(),
      );

  test(
    'partial expiry keeps valid amount and rejects expired redemption',
    () async {
      final id = await service.createPointsAsset(platformId: 1, name: 'points');
      final expired = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'old',
        unit: '积分',
        current: 100,
        expiresAt: DateTime(2020),
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'valid',
        unit: '积分',
        current: 50,
        expiresAt: DateTime(2090),
      );
      final facts = await service.getFactProjection(
        (await service.getAssetDetail(id))!.asset,
      );
      expect(
        facts.lifecycleAt(DateTime.now()),
        AssetLifecycle.partiallyExpired,
      );
      expect(facts.currentByTypeAndUnit['points']!['积分'], 50);
      expect(
        (await service.getRemainingRights()).single.lines.single.remaining,
        50,
      );
      await expectLater(
        service.recordChange(itemId: expired, txType: 'redeem', amount: 1),
        throwsStateError,
      );
      expect((await service.getItem(expired))!.current, 100);
    },
  );

  test(
    'new typed points never produce a legacy reconciliation conflict',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'new',
        typedItems: true,
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'points',
        unit: '分',
        current: 500,
      );
      final preview = await service.previewPointsReconciliation(id);
      expect(preview!.isCandidate, isFalse);
    },
  );

  test('metadata edit preserves old points batches and model', () async {
    final id = await service.createPointsAsset(
      platformId: 1,
      name: 'legacy',
      initialPoints: 100,
      effectiveUntil: DateTime(2090),
    );
    final before = (await service.getAssetDetail(id))!;
    final batches = (await service.getPointsBatchesForAsset(
      id,
    )).map((b) => b.toJson()).toList();
    await edit(before);
    final after = (await service.getAssetDetail(id))!;
    expect(after.asset.itemsAuthoritative, isFalse);
    expect(after.asset.remainingValue, 100);
    expect(
      (await service.getPointsBatchesForAsset(
        id,
      )).map((b) => b.toJson()).toList(),
      batches,
    );
  });

  test(
    'quantity correction has a noncash audit record, retry is idempotent',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'card',
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'visits',
        current: 5,
        unit: '次',
      );
      final before = (await service.getAssetDetail(id))!;
      final items = [
        AssetItemsCompanion(id: Value(item), current: const Value(3)),
      ];
      await edit(before, items: items);
      await edit(before, items: items);
      final after = (await service.getAssetDetail(id))!;
      expect(after.items.single.current, 3);
      expect(after.transactions.single.txType, 'adjust');
      expect(after.transactions.single.txDirection, 'out');
      expect(after.transactions.single.cashDirection, 'none');
      expect((await service.getPaidSummary()).pendingCount, 0);
    },
  );

  test('permanent subscription has no invented end or next renewal', () async {
    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: 'permanent',
    );
    final detail = (await service.getAssetDetail(id))!;
    final sub = detail.extension as AssetSubscriptionData;
    expect(detail.asset.effectiveUntil, isNull);
    expect(sub.currentPeriodEnd, isNull);
    expect(sub.nextRenewDate, isNull);
  });

  test(
    'explicit pending purchase and renewal survive and count once',
    () async {
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'pending',
        currentPeriodEnd: DateTime(2080),
        recordCashEvent: true,
        operationId: 'purchase',
      );
      await service.renewAssetExpiry(
        id,
        DateTime(2090),
        expectedExpiresAt: DateTime(2080),
        recordCashEvent: true,
        operationId: 'renew',
      );
      final summary = await service.getPaidSummary();
      expect(summary.pendingCount, 2);
      expect(summary.unknownCount, 0);
      expect(summary.knownByCurrency, isEmpty);
    },
  );

  test(
    'agreement totals group currencies and never relabel from merchant',
    () async {
      final a = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'USD',
        agreedPriceCents: 2000,
        agreedCurrency: 'USD',
      );
      await service.createSubscriptionAsset(
        platformId: 1,
        name: 'CNY',
        agreedPriceCents: 3000,
      );
      await service.updateMerchantCurrency(merchantId: 1, currency: 'JPY');
      final stats = await service.getStatistics();
      expect(stats['yearlyAgreementByCurrency'], {
        'USD': BigInt.from(24000),
        'CNY': BigInt.from(36000),
      });
      expect(stats['monthlyCost'], 30);
      expect(
        ((await service.getAssetDetail(a))!.extension as AssetSubscriptionData)
            .agreedCurrency,
        'USD',
      );
    },
  );

  test('currency survives JSON round trip with pending event', () async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: 'USD',
      agreedPriceCents: 2000,
      agreedCurrency: 'USD',
      recordCashEvent: true,
    );
    final json = await service.exportToJson();
    final other = AppDatabase.test(NativeDatabase.memory());
    addTearDown(other.close);
    final target = AssetService(other, currentUserId: () async => 'B');
    await target.importFromJson(json);
    final id = (await target.getAllAssetsWithPlatform()).single.asset.id;
    expect(
      ((await target.getAssetDetail(id))!.extension as AssetSubscriptionData)
          .agreedCurrency,
      'USD',
    );
    expect((await target.getPaidSummary()).pendingCount, 1);
    expect((jsonDecode(json) as Map)['schemaVersion'], 23);
  });

  test(
    'schema22 upgrade adds nullable currency and retains money and dates',
    () async {
      final dir = await Directory.systemTemp.createTemp('omnipass-audit23');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db');
      final fresh = AppDatabase.test(NativeDatabase(file));
      await fresh.customStatement(
        "INSERT INTO asset_subscription(asset_id, agreed_price_cents, current_period_end) VALUES(1, 19900, 1900000000)",
      );
      await fresh.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('ALTER TABLE asset_subscription DROP COLUMN agreed_currency');
      raw.execute('ALTER TABLE asset_points DROP COLUMN legacy_source');
      raw.execute('PRAGMA user_version=22');
      raw.close();
      final upgraded = AppDatabase.test(NativeDatabase(file));
      addTearDown(upgraded.close);
      final row =
          (await upgraded
                  .customSelect('SELECT * FROM asset_subscription')
                  .get())
              .single
              .data;
      expect(row['agreed_currency'], isNull);
      expect(row['agreed_price_cents'], 19900);
      expect(row['current_period_end'], 1900000000);
      expect(
        (await upgraded.customSelect('PRAGMA user_version').get())
            .single
            .data
            .values
            .single,
        23,
      );
    },
  );

  test('missed three-day renewal notice is rescheduled before expiry', () {
    final now = DateTime(2030, 10, 28, 16);
    final plans = buildReminderPlans(
      assets: [
        ExpiringAssetRef(
          assetId: 1,
          name: 'due',
          expireAt: DateTime(2030, 10, 30),
          autoRenew: true,
        ),
      ],
      days: 30,
      now: now,
      plannedFireAts: {},
    );
    expect(plans, hasLength(1));
    expect(plans.single.fireAt.isAfter(now), isTrue);
    expect(plans.single.fireAt.isBefore(DateTime(2030, 10, 30)), isTrue);
  });

  test('capacity gives one slot per asset before repeating notices', () {
    final now = DateTime(2030, 1, 1);
    final plans = buildReminderPlans(
      assets: [
        for (var id = 1; id <= 20; id++)
          ExpiringAssetRef(
            assetId: id,
            name: '$id',
            expireAt: DateTime(2030, 2, 1),
          ),
      ],
      days: 30,
      now: now,
      plannedFireAts: {},
      maxPlans: 20,
    );
    expect(plans.map((p) => p.assetId).toSet(), hasLength(20));
  });

  test(
    'bad backup folder retains last setting and reset remains accessible',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'omnipass-backup-audit',
      );
      addTearDown(() => dir.delete(recursive: true));
      final backup = BackupService();
      await backup.setBackupDirOverride(dir.path);
      final file = await File('${dir.path}/file').writeAsString('existing');
      await expectLater(
        backup.setBackupDirOverride(file.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(await backup.getBackupDirPath(), dir.path);
      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().singleWhere(
        (key) => key.contains('backup_dir_override'),
      );
      await prefs.setString(key, file.path);
      expect(await backup.getBackupDirPath(), file.path);
      await backup.setBackupDirOverride(null);
      expect(prefs.containsKey(key), isFalse);
    },
  );

  testWidgets(
    'renew then edit phone preserves service and independent expiry',
    (tester) async {
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'subscription',
        currentPeriodEnd: DateTime(2080),
        agreedPriceCents: 19900,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service',
        expiresAt: DateTime(2080),
        termInherited: true,
      );
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'independent',
        current: 2,
        baseline: 10,
        unit: '次',
        expiresAt: DateTime(2070),
      );
      await service.renewAssetExpiry(
        id,
        DateTime(2090),
        itemId: item,
        expectedExpiresAt: DateTime(2080),
      );
      tester.view.physicalSize = const Size(1500, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            assetServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(home: AddAssetPage(assetId: id)),
        ),
      );
      await tester.pumpAndSettle();
      final phone = find.widgetWithText(TextFormField, '绑定手机（可选）');
      expect(phone, findsOneWidget);
      await tester.enterText(phone, '123');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.bindingPhone, '123');
      expect(
        after.items.firstWhere((i) => i.id == item).expiresAt,
        DateTime(2090),
      );
      expect(
        after.items.firstWhere((i) => i.name == 'independent').expiresAt,
        DateTime(2070),
      );
      final sub = after.extension as AssetSubscriptionData;
      expect(sub.currentPeriodEnd, DateTime(2090));
      expect(sub.nextRenewDate, DateTime(2090));
    },
  );
  test(
    'new acquisition records paid 450 once without crediting 500 twice',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'card',
        initialBalance: 500,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'balance',
        unit: '元',
        baseline: 500,
        current: 500,
      );
      final lease = SessionNotificationAction.captureBusinessLease();
      for (var retry = 0; retry < 2; retry++) {
        await service.recordInitialAcquisition(
          assetId: id,
          operationId: 'acquisition',
          cashDirection: 'out',
          paidAmountCents: 45000,
          admissionLease: lease,
        );
      }
      expect((await service.getItem(item))!.current, 500);
      expect((await service.getPaidSummary()).knownCnyCents, 45000);
      expect((await service.getAssetDetail(id))!.transactions, hasLength(1));
    },
  );

  test(
    'current-schema provenance distinguishes historical zero balance conflicts',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'real old zero',
        initialPoints: 0,
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'old migrated',
        unit: '分',
        current: 500,
      );
      expect(
        (await service.previewPointsReconciliation(id))!.isCandidate,
        isTrue,
      );
    },
  );

  test('same-day automatic renewal after nine still schedules a reminder', () {
    final now = DateTime(2030, 10, 28, 16);
    final plans = buildReminderPlans(
      assets: [
        ExpiringAssetRef(
          assetId: 1,
          name: 'today',
          expireAt: DateTime(2030, 10, 28),
          autoRenew: true,
        ),
      ],
      days: 30,
      now: now,
      plannedFireAts: {},
    );
    expect(plans, hasLength(1));
    expect(plans.single.fireAt, now.add(const Duration(minutes: 1)));
  });

  testWidgets(
    'clearing existing current quantity cannot restore the baseline',
    (tester) async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'car',
      );
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'visits',
        unit: '次',
        current: 2,
        baseline: 10,
      );
      tester.view.physicalSize = const Size(1500, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            assetServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(home: AddAssetPage(assetId: id)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, '剩余次数'), '');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请填写剩余次数，已用完请填 0'), findsOneWidget);
      final after = (await service.getAssetDetail(id))!;
      expect(after.items.single.current, 2);
      expect(after.transactions, isEmpty);
    },
  );
}

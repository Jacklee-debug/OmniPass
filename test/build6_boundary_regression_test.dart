// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/lifecycle/asset_lifecycle.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'support/auth_secure_storage_backend.dart';
import 'support/temp_workspace.dart';

final class _HoldNextPreferenceRead extends InMemorySharedPreferencesStore {
  _HoldNextPreferenceRead() : super.withData({});

  final started = Completer<void>();
  final resume = Completer<void>();
  bool hold = false;

  @override
  Future<Map<String, Object>> getAll() async {
    if (hold) {
      hold = false;
      started.complete();
      await resume.future;
    }
    return super.getAll();
  }
}

AssetService forOwner(AppDatabase db, [String owner = 'synthetic-a']) =>
    AssetService(db, currentUserId: () async => owner);

AppDatabase encrypted(File file, String key) => AppDatabase.test(
  NativeDatabase(
    file,
    setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => SharedPreferences.setMockInitialValues({}));

  Future<void> detail(WidgetTester tester, AppDatabase db, int id) async {
    tester.view.physicalSize = const Size(430, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(forOwner(db)),
        ],
        child: MaterialApp(home: AssetDetailPage(assetId: id)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'M01 one legacy consumption confirmation debits once, a new one still works',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = forOwner(db);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'legacy card',
        initialBalance: 100,
      );
      await detail(tester, db, id);
      Future<VoidCallback> openConfirmation() async {
        final entry = find.text('消费');
        await tester.ensureVisible(entry);
        await tester.tap(entry);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == '数量',
          ),
          '10',
        );
        return tester
            .widget<TextButton>(find.widgetWithText(TextButton, '确认'))
            .onPressed!;
      }

      final confirm = await openConfirmation();
      confirm();
      confirm();
      await tester.pumpAndSettle();
      expect((await service.getAssetDetail(id))?.asset.remainingValue, 90);
      expect((await service.getTransactions(id)).single.txAmount, 10);
      expect((await service.getPaidSummary()).depletionYuan, 10);

      (await openConfirmation())();
      await tester.pumpAndSettle();
      expect((await service.getAssetDetail(id))?.asset.remainingValue, 80);
      expect(await service.getTransactions(id), hasLength(2));
    },
  );

  for (final outcome in ['saved', 'stale', 'retry']) {
    testWidgets(
      'M02 edit preserves all draft fields across delayed capture; outcome=$outcome',
      (tester) async {
        final backend = _HoldNextPreferenceRead();
        SharedPreferencesStorePlatform.instance = backend;
        await SharedPreferences.getInstance();
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final service = forOwner(db);
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'detail edit',
          remark: 'original audit note',
        );
        await detail(tester, db, id);
        await tester.tap(find.byIcon(Icons.edit_outlined));
        await tester.pumpAndSettle();
        final drafts = {
          '备注（可选）': 'new audit note',
          '绑定手机（可选）': '13800000000',
          '绑定邮箱（可选）': 'test@example.org',
          '登录账号 / 卡号（可选）': 'member-id-123',
        };
        for (final entry in drafts.entries) {
          final field = find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == entry.key,
          );
          await tester.ensureVisible(field);
          await tester.enterText(field, entry.value);
        }
        if (outcome == 'retry') {
          await db.customStatement(
            "CREATE TRIGGER reject_remark BEFORE UPDATE OF remark ON asset_base "
            "BEGIN SELECT RAISE(ABORT, 'test save failure'); END",
          );
        }
        backend.hold = true;
        await tester.tap(find.byKey(const ValueKey('save-asset')));
        try {
          await tester.pump(const Duration(milliseconds: 100));
          expect(backend.started.isCompleted, isTrue);
          expect(find.text('new audit note'), findsOneWidget);
          expect(
            tester
                .widget<ElevatedButton>(
                  find.byKey(const ValueKey('save-asset')),
                )
                .onPressed,
            isNull,
          );
          if (outcome == 'stale') SessionNotificationAction.invalidate();
        } finally {
          backend.resume.complete();
        }
        await tester.pumpAndSettle();
        if (outcome == 'retry') {
          expect(find.textContaining('保存失败'), findsOneWidget);
          expect(find.text('new audit note'), findsOneWidget);
          expect(
            (await service.getAssetDetail(id))!.asset.remark,
            'original audit note',
          );
          await db.customStatement('DROP TRIGGER reject_remark');
          await tester.tap(find.byKey(const ValueKey('save-asset')));
          await tester.pumpAndSettle();
        }
        final asset = (await service.getAssetDetail(id))!.asset;
        if (outcome == 'stale') {
          expect(find.text('会话已变更，请重新打开编辑'), findsOneWidget);
          expect(find.text('new audit note'), findsNothing);
          expect(find.text('original audit note'), findsNothing);
          expect(asset.remark, 'original audit note');
          expect(asset.bindingPhone, isNull);
          expect(asset.bindingEmail, isNull);
          expect(asset.cardNumber, isNull);
        } else {
          expect(find.textContaining('已保存'), findsOneWidget);
          expect(asset.remark, 'new audit note');
          expect(asset.bindingPhone, '13800000000');
          expect(asset.bindingEmail, 'test@example.org');
          expect(asset.cardNumber, 'member-id-123');
        }
      },
    );
  }

  for (final isPoints in [false, true]) {
    for (final isInflow in [false, true]) {
      testWidgets(
        'M01 stale legacy dialog writes nothing; points=$isPoints inflow=$isInflow',
        (tester) async {
          final db = AppDatabase.test(NativeDatabase.memory());
          addTearDown(db.close);
          final service = forOwner(db);
          final id = isPoints
              ? await service.createPointsAsset(
                  platformId: 1,
                  name: 'legacy',
                  initialPoints: 100,
                )
              : await service.createStoredValueAsset(
                  platformId: 1,
                  name: 'legacy',
                  initialBalance: 100,
                );
          final before = await service.getTransactions(id);
          await detail(tester, db, id);
          final entry = find.text(
            isPoints ? (isInflow ? '积分入账' : '积分消费') : (isInflow ? '充值' : '消费'),
          );
          await tester.ensureVisible(entry);
          await tester.tap(entry);
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byWidgetPredicate(
              (w) =>
                  w is TextField &&
                  w.decoration?.labelText == (isInflow ? '到账数量' : '数量'),
            ),
            '10',
          );
          SessionNotificationAction.invalidate();
          await tester.tap(find.widgetWithText(TextButton, '确认'));
          await tester.pumpAndSettle();
          expect(find.textContaining('会话已失效'), findsOneWidget);
          expect((await service.getAssetDetail(id))?.asset.remainingValue, 100);
          expect(await service.getTransactions(id), before);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  test(
    'M03 mixed units keep quantity without assigning an unsupported cost',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = forOwner(db);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'mixed quantities',
      );
      await db.insertTransaction(
        TransactionLedgerCompanion.insert(
          assetId: id,
          txType: 'purchase',
          txDirection: 'in',
          txAmount: 10,
          txUnit: const Value('次'),
          cashDirection: const Value('out'),
          paidAmountCents: const Value(12000),
          paidCurrency: const Value('CNY'),
        ),
        userId: 'synthetic-a',
      );
      final now = DateTime(2026, 11, 11);
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'expired visits',
        unit: '次',
        baseline: 10,
        current: 10,
        expiresAt: DateTime(2026, 11, 10),
      );
      final before = await service.getWasteAnalysis(now: now);
      expect(before.knownCents, 12000);
      await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'unrelated live points',
        unit: '积分',
        baseline: 990,
        current: 990,
        expiresAt: DateTime(2026, 11, 20),
      );
      final after = await service.getWasteAnalysis(now: now);
      expect(after.lines.single.name, 'expired visits');
      expect(after.lines.single.remaining, 10);
      expect(after.knownCents, 0);
      expect(after.lines.single.amountCents, isNull);
      expect(after.unknownCount, 1);
      expect(after.lines.single.estimated, isFalse);
      expect((await service.getPaidSummary()).knownCnyCents, 12000);
    },
  );

  test(
    'M04 each valid item survives a stale parent or expired sibling',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = forOwner(db);
      final now = DateTime(2026, 11, 11);
      final stale = await service.createStoredValueAsset(
        platformId: 1,
        name: 'old parent date',
        effectiveUntil: DateTime(2026, 11, 10),
      );
      final itemDate = DateTime(2026, 11, 28);
      await service.addItem(
        assetId: stale,
        itemType: 'balance',
        name: 'still usable balance',
        unit: '元',
        baseline: 80,
        current: 80,
        expiresAt: itemDate,
      );
      final control = await service.createStoredValueAsset(
        platformId: 1,
        name: 'matching parent date',
        effectiveUntil: itemDate,
      );
      await service.addItem(
        assetId: control,
        itemType: 'balance',
        name: 'matching live balance',
        unit: '元',
        baseline: 80,
        current: 80,
        expiresAt: itemDate,
      );
      final asset = (await service.getAssetDetail(stale))!.asset;
      expect((await service.getFactProjection(asset)).effectiveUntil, itemDate);
      await service.addItem(
        assetId: stale,
        itemType: 'balance',
        name: 'expired sibling',
        unit: '元',
        baseline: 20,
        current: 20,
        expiresAt: DateTime(2026, 11, 10),
      );
      final remaining = await service.getRemainingRights(now: now);
      expect(
        remaining.map((row) => row.assetId),
        unorderedEquals([stale, control]),
      );
      expect(remaining.map((row) => row.lines.single.remaining), [80, 80]);
      expect(remaining.map((row) => row.lifecycle), [
        AssetLifecycle.expiring,
        AssetLifecycle.expiring,
      ]);
    },
  );

  test(
    'M05 manually expired assets leave upcoming counts and reminder inputs',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = forOwner(db);
      final now = DateTime.now();
      final upcoming = DateTime(now.year, now.month, now.day + 5);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'manual expiry fixture',
        effectiveUntil: upcoming,
      );
      await service.updateAsset(
        AssetBaseCompanion(id: Value(id), status: const Value('expired')),
      );
      final asset = (await service.getAssetDetail(id))!.asset;
      expect(
        deriveAssetLifecycle(
          status: asset.status,
          isDeleted: asset.isDeleted,
          effectiveUntil: asset.effectiveUntil,
          now: now,
        ),
        AssetLifecycle.expired,
      );
      final noDate = await service.createStoredValueAsset(
        platformId: 1,
        name: 'manually expired without deadline',
      );
      await service.updateAsset(
        AssetBaseCompanion(id: Value(noDate), status: const Value('expired')),
      );
      expect(await service.getExpiringAssets(), isEmpty);
      expect(
        (await service.getExpiredAssets()).map((row) => row.asset.id),
        unorderedEquals([id, noDate]),
      );
      final stats = await service.getStatistics();
      expect(stats['expiringCount'], 0);
      expect(stats['expiredCount'], 2);
      expect(stats['expiryTimeline'], isEmpty);
      expect(await NotificationService.collectRefs(service), isEmpty);
    },
  );

  test(
    'M06 ancillary renewal leaves the service period, reminder and count intact',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = forOwner(db);
      final now = DateTime.now();
      final original = DateTime(now.year, now.month, now.day + 5);
      final next = DateTime(now.year, now.month, now.day + 35);
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'service with an ancillary credit item',
        currentPeriodEnd: original,
        nextRenewDate: original,
      );
      final period = await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'service period',
        expiresAt: original,
        termInherited: true,
      );
      final credit = await service.addItem(
        assetId: id,
        itemType: 'credit',
        name: 'ancillary credit',
        expiresAt: original,
        current: 30,
      );
      await service.renewAssetExpiry(
        id,
        next,
        expectedExpiresAt: original,
        itemId: credit,
        cashDirection: 'out',
        paidAmountCents: 2500,
      );
      expect((await service.getItem(credit))?.expiresAt, next);
      expect((await service.getItem(period))?.expiresAt, original);
      Future<AssetSubscriptionData?> agreement() =>
          db.getSubscriptionExtension(id, userId: 'synthetic-a');
      expect((await agreement())?.currentPeriodEnd, original);
      expect((await agreement())?.nextRenewDate, original);
      Future<DateTime?> reminder() async =>
          (await NotificationService.collectRefs(
            service,
          )).singleWhere((ref) => ref.name.contains('service period')).expireAt;
      expect(await reminder(), original);
      expect((await service.getPaidSummary()).paymentCount, 0);
      expect((await service.getPaidSummary()).knownCnyCents, 2500);

      // Simulate an attached renewal written by a previous build and retire it.
      await db.customStatement(
        "UPDATE transaction_ledger SET tx_unit = '期' WHERE item_id = ?",
        [credit],
      );
      await service.deleteItem(credit);
      expect((await service.getPaidSummary()).paymentCount, 0);
      expect((await service.getPaidSummary()).knownCnyCents, 2500);

      await service.renewAssetExpiry(
        id,
        next,
        expectedExpiresAt: original,
        itemId: period,
        cashDirection: 'out',
        paidAmountCents: 12000,
      );
      expect((await agreement())?.currentPeriodEnd, next);
      expect((await agreement())?.nextRenewDate, next);
      expect(await reminder(), next);
      await service.deleteItem(period);
      expect((await service.getPaidSummary()).paymentCount, 1);
      expect((await service.getPaidSummary()).knownCnyCents, 14500);
    },
  );

  for (final brokenLink in ['权益商户', '商户行业', '权益标签', '储值扩展']) {
    test(
      'M07 encrypted restore rejects $brokenLink before touching live files',
      () async {
        final root = await createTestDirectory(
          'omnipass-build6-restore-audit-',
        );
        addTearDown(() => root.delete(recursive: true));
        final support = await Directory('${root.path}/support').create();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        messenger.setMockMethodCallHandler(
          paths,
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? support.path
              : root.path,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
        SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
        addTearDown(SecureStorageService.resetBackendForTesting);
        final key = await DatabaseEncryptionService.getOrCreateKey();
        final live = File('${support.path}/OmniPass/omnipass.db');
        await live.parent.create();
        final active = encrypted(live, key);
        await forOwner(
          active,
        ).createStoredValueAsset(platformId: 1, name: 'before restore');
        await active.close();
        final liveBytes = await live.readAsBytes();
        final source = File('${root.path}/selected.db');
        final candidate = encrypted(source, key);
        final a = forOwner(candidate);
        final b = forOwner(candidate, 'synthetic-b');
        final asset = await a.createStoredValueAsset(
          platformId: 1,
          name: 'from backup',
        );
        switch (brokenLink) {
          case '权益商户':
            final foreign = await b.insertMerchant(
              MerchantsCompanion.insert(
                name: 'private foreign merchant',
                category: 'custom',
              ),
            );
            await candidate.customStatement(
              'UPDATE asset_base SET platform_id=? WHERE id=?',
              [foreign, asset],
            );
          case '商户行业':
            final foreignCategory = await candidate
                .into(candidate.platformCategory)
                .insert(
                  PlatformCategoryCompanion.insert(
                    name: 'foreign category',
                    userId: const Value('synthetic-b'),
                  ),
                );
            final merchant = await a.insertMerchant(
              MerchantsCompanion.insert(
                name: 'owner merchant',
                category: 'custom',
              ),
            );
            await candidate.customStatement(
              'UPDATE merchants SET platform_category_id=? WHERE id=?',
              [foreignCategory, merchant],
            );
          case '权益标签':
            final foreignTag = await candidate
                .into(candidate.tag)
                .insert(
                  TagCompanion.insert(
                    name: 'foreign tag',
                    userId: 'synthetic-b',
                  ),
                );
            await candidate.customStatement(
              'INSERT INTO asset_tag (asset_id, tag_id) VALUES (?, ?)',
              [asset, foreignTag],
            );
          case '储值扩展':
            await candidate
                .into(candidate.assetStoredValue)
                .insert(AssetStoredValueCompanion.insert(assetId: asset));
        }
        await candidate.close();
        final selectedBytes = await source.readAsBytes();

        var closeCount = 0;
        final backup = BackupService(
          lifecycle: BackupDatabaseLifecycle(
            checkpointAndClose: () async {
              closeCount++;
            },
            reopenAndVerify: () async {},
          ),
        );
        await expectLater(
          backup.restoreBackup(source.path),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(brokenLink),
            ),
          ),
        );
        expect(closeCount, 0);
        expect(await source.readAsBytes(), selectedBytes);
        expect(await live.readAsBytes(), liveBytes);
      },
    );
  }

  test('only subscription renewals count as subscription payments', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = forOwner(db);
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'non-subscription',
    );
    final now = DateTime.now();
    await service.renewAssetExpiry(
      id,
      DateTime(now.year, now.month, now.day + 20),
      expectedExpiresAt: null,
      cashDirection: 'out',
    );
    final summary = await service.getPaidSummary();
    expect(summary.unknownCount, 1);
    expect(summary.paymentCount, 0);
    expect(summary.unknownPaymentCount, 0);
  });
}

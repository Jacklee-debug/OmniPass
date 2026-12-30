import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'statistics stops showing account totals when its session expires',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      var owner = 'A';
      final service = AssetService(db, currentUserId: () async => owner);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await service.recharge(
        id,
        1,
        cashDirection: 'out',
        paidAmountCents: 782300,
      );
      final other = AssetService(db, currentUserId: () async => 'B');
      final otherId = await other.createStoredValueAsset(
        platformId: 1,
        name: 'other',
      );
      await other.recharge(
        otherId,
        1,
        cashDirection: 'out',
        paidAmountCents: 124500,
      );
      tester.view.physicalSize = const Size(1600, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            assetServiceProvider.overrideWithValue(service),
            isProProvider.overrideWithValue(true),
          ],
          child: const MaterialApp(home: StatisticsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('CNY ¥7823'), findsOneWidget);
      owner = 'B';
      SessionNotificationAction.invalidate();
      await tester.pump();
      expect(find.textContaining('CNY ¥7823'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('CNY ¥7823'), findsNothing);
      expect(find.textContaining('CNY ¥1245'), findsOneWidget);
    },
  );

  testWidgets('home discards cached activity on account switch', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'auto_backup_enabled': false,
      'expiry_reminder_enabled': false,
    });
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    var owner = 'A';
    final service = AssetService(db, currentUserId: () async => owner);
    final expiry = DateTime.now().add(const Duration(days: 5));
    await service.createStoredValueAsset(
      platformId: 1,
      name: 'old-account-name',
      effectiveUntil: expiry,
      initialBalance: 7841,
    );
    await AssetService(
      db,
      currentUserId: () async => 'B',
    ).createStoredValueAsset(
      platformId: 1,
      name: 'new-account-name',
      effectiveUntil: expiry,
      initialBalance: 1673,
    );
    tester.view.physicalSize = const Size(1600, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _LoggedIn(db);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
          sessionManagerProvider.overrideWithValue(session),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(find.text('7841 元'), findsWidgets);
    owner = 'B';
    SessionNotificationAction.invalidate();
    await tester.pump();
    expect(find.text('7841 元'), findsNothing);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(find.text('1673 元'), findsWidgets);
  });

  test(
    'large historical totals in one currency keep the whole summary readable',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      for (var i = 0; i < 2; i++) {
        await service.recharge(
          id,
          1,
          cashDirection: 'out',
          paidAmountCents: 100,
        );
      }
      await service.recharge(id, 1, cashDirection: 'out');
      await db.customStatement(
        'UPDATE transaction_ledger SET paid_amount_cents = ?, paid_base_cents = ? '
        'WHERE asset_id = ? AND paid_amount_cents IS NOT NULL',
        [5000000000000000000, 5000000000000000000, id],
      );
      final summary = await service.getAssetPaidSummary(id);
      expect(summary.exactBaseTotalCents, BigInt.parse('10000000000000000000'));
      expect(summary.exactKnownByCurrency, {
        'CNY': BigInt.parse('10000000000000000000'),
      });
      expect(summary.unknownCount, 1);
    },
  );

  test(
    'remaining rights exclude due batches before any other read sweeps them',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'fixture',
        initialPoints: 100,
        effectiveUntil: DateTime(2027, 12, 31),
      );
      final extension = (await db.getPointsExtension(id, userId: 'A'))!;
      await db.customStatement(
        "UPDATE points_batch SET original_amount = 60, remaining_amount = 60, expires_at = ?",
        [DateTime(2026, 11, 12).millisecondsSinceEpoch ~/ 1000],
      );
      await db
          .into(db.pointsBatch)
          .insert(
            PointsBatchCompanion.insert(
              assetPointsId: extension.id,
              originalAmount: 40,
              remainingAmount: 40,
            ),
          );
      final before = (await service.getRemainingRights(
        now: DateTime(2026, 11, 12, 23, 59),
      )).single;
      expect(before.lines.single.remaining, 100);
      final after = (await service.getRemainingRights(
        now: DateTime(2026, 11, 13),
      )).single;
      expect(after.lines.single.remaining, 40);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
      expect(
        (await db.getPointsBatches(
          extension.id,
          userId: 'A',
        )).map((b) => b.status),
        everyElement('active'),
      );
    },
  );

  test(
    'encrypted restore rejects infinite ledger quantities before installation',
    () async {
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      final root = await Directory.systemTemp.createTemp(
        'op-infinite-candidate-',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/candidate.db');
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final db = open();
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await service.recharge(id, 20);
      await db.close();
      await verifyDatabaseCandidate(file, key);
      final changed = open();
      await changed.customStatement(
        'UPDATE transaction_ledger SET tx_amount = 1e999',
      );
      expect(
        (await changed.getTransactionsByAsset(
          id,
          userId: 'A',
        )).single.txAmount.isInfinite,
        isTrue,
      );
      await changed.close();
      DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
      await expectLater(
        verifyDatabaseCandidate(file, key),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        verifyDatabaseCandidateStructure(file, key: key),
        throwsA(isA<FormatException>()),
      );
    },
  );
}

final class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);

  @override
  Future<bool> isLoggedIn() async => true;
}

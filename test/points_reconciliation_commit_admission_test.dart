import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';

import 'points_reconciliation_archive_validation_test.dart' show allRows;
import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

class _AdmissionPause extends QueryInterceptor {
  Future<void> Function()? beforeCommit;
  void Function()? afterCommit;
  int sends = 0;

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    final hook = beforeCommit;
    beforeCommit = null;
    if (hook != null) await hook();
    sends++;
    await inner.send();
    afterCommit?.call();
  }
}

class _ProductionAdmissionDatabase extends AppDatabase {
  _ProductionAdmissionDatabase(this.pause);
  final _AdmissionPause pause;
  late final _executor = super.executor.interceptWith(pause);
  @override
  QueryExecutor get executor => _executor;
}

Future<(AssetService, int, PointsReconciliationPlan)> _fixture(
  AppDatabase db,
) async {
  final session = SessionManager(db);
  await session.saveFixtureSession(db, 'A');
  final service = AssetService(db, currentUserId: session.getCurrentUserId);
  final asset = await service.createPointsAsset(
    platformId: 1,
    name: 'legacy',
    initialPoints: 100,
  );
  final item = await service.addItem(
    assetId: asset,
    itemType: 'points',
    unit: '分',
    name: 'zero',
    current: 0,
  );
  final request = PointsReconciliationPlan(
    operationId: 'admission',
    preview: (await service.previewPointsReconciliation(asset))!,
    changes: [PointsReconciliationChange(itemId: item, current: 80)],
  );
  return (service, item, request);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async {
            if (call.method == 'pendingNotificationRequests') {
              return <dynamic>[];
            }
            if (call.method == 'initialize' ||
                call.method == 'requestPermissions') {
              return true;
            }
            return null;
          },
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
  });

  for (final boundary in ['generation', 'item', 'parent', 'batch']) {
    test(
      'COMMIT admission $boundary rolls back every table then retries',
      () async {
        final pause = _AdmissionPause();
        final db = AppDatabase.test(
          NativeDatabase.memory().interceptWith(pause),
        );
        addTearDown(db.close);
        final now = CommitAdmissionClock.mutable(
          wallMilliseconds: DateTime(
            2030,
            1,
            1,
            23,
            59,
            59,
          ).millisecondsSinceEpoch,
        );
        final session = SessionManager(db);
        await session.saveFixtureSession(db, 'A');
        final service = AssetService(
          db,
          currentUserId: session.getCurrentUserId,
          reconciliationClock: now,
        );
        final asset = await service.createPointsAsset(
          platformId: 1,
          name: 'legacy evidence',
          initialPoints: 100,
        );
        final item = await service.addItem(
          assetId: asset,
          itemType: 'points',
          unit: '分',
          name: 'intentional discrepancy',
          // The batch-only case must still have a genuine discrepancy after
          // its expiry so retry can exercise the same native COMMIT path.
          current: boundary == 'batch' ? 10 : 0,
          baseline: 25,
          expiresAt: boundary == 'item' ? DateTime(2030, 1, 1) : null,
        );
        final epoch = DateTime(2030, 1, 1).millisecondsSinceEpoch ~/ 1000;
        if (boundary == 'parent') {
          await db.customStatement(
            'UPDATE asset_base SET effective_until=? WHERE id=?',
            [epoch, asset],
          );
        }
        if (boundary == 'batch') {
          await db.customStatement('UPDATE points_batch SET expires_at=?', [
            epoch,
          ]);
        }
        Future<PointsReconciliationPlan> plan() async =>
            PointsReconciliationPlan(
              operationId: 'retry-$boundary',
              preview: (await service.previewPointsReconciliation(asset))!,
              changes: [PointsReconciliationChange(itemId: item, current: 80)],
            );
        final request = await plan();
        final before = await allRows(db);
        final entered = Completer<void>(), release = Completer<void>();
        pause.beforeCommit = () async {
          entered.complete();
          await release.future;
        };
        final pending = service.applyPointsReconciliation(
          request,
          confirmed: true,
        );
        await entered.future.timeout(const Duration(seconds: 5));
        if (boundary == 'generation') {
          SessionManager(db);
        } else {
          now.wallMilliseconds = DateTime(2030, 1, 2).millisecondsSinceEpoch;
        }
        release.complete();
        expect(
          await pending,
          boundary == 'generation'
              ? PointsReconciliationStatus.rejected
              : PointsReconciliationStatus.staleSnapshot,
        );
        expect(await allRows(db), before);
        expect(
          await service.applyPointsReconciliation(
            await plan(),
            confirmed: true,
          ),
          PointsReconciliationStatus.applied,
        );
        expect((await service.getItem(item))!.current, 80);
        expect(
          await db.select(db.pointsReconciliationOperations).get(),
          hasLength(1),
        );
      },
    );
  }

  test(
    'nested reconciliation rejects an outer transaction without writing',
    () async {
      final pause = _AdmissionPause();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(pause));
      addTearDown(db.close);
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      final service = AssetService(db, currentUserId: session.getCurrentUserId);
      final asset = await service.createPointsAsset(
        platformId: 1,
        name: 'nested',
        initialPoints: 100,
      );
      final item = await service.addItem(
        assetId: asset,
        itemType: 'points',
        unit: '分',
        name: 'zero',
        current: 0,
      );
      final request = PointsReconciliationPlan(
        operationId: 'nested',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      );
      final before = await allRows(db);
      // An outer transaction makes every inner completion only RELEASE, not a
      // durable COMMIT: A10 must reject before any SQL or cross-store publish.
      final status = await db.transaction(
        () => service.applyPointsReconciliation(request, confirmed: true),
      );
      expect(status, PointsReconciliationStatus.unsupportedTransaction);
      expect(await allRows(db), before);
      // Ordinary nested transactions must remain usable.
      await db.transaction(() async {
        await db.transaction(
          () => db.customStatement(
            'UPDATE asset_items SET current=9 WHERE id=?',
            [item],
          ),
        );
      });
      expect(
        (await service.getItem(item))!.current,
        9,
        reason: 'ordinary nested transactions must remain usable',
      );
    },
  );

  test(
    'production lazy opener fences below an outer executor interceptor',
    () async {
      final directory = await createTestDirectory('a10-production-admission-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path,
          );
      final pause = _AdmissionPause();
      final db = _ProductionAdmissionDatabase(pause);
      try {
        final (service, _, request) = await _fixture(db);
        final before = await allRows(db);
        final entered = Completer<void>(), release = Completer<void>();
        pause.beforeCommit = () async {
          entered.complete();
          await release.future;
        };
        final pending = service.applyPointsReconciliation(
          request,
          confirmed: true,
        );
        await entered.future.timeout(const Duration(seconds: 5));
        SessionManager(db);
        release.complete();
        expect(await pending, PointsReconciliationStatus.rejected);
        expect(await allRows(db), before);
        await db.transaction(() async {
          await db.transaction(() => db.customStatement('SELECT 1'));
        });
      } finally {
        await db.close();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'invalidation after durable COMMIT does not pretend to roll it back',
    () async {
      final pause = _AdmissionPause();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(pause));
      addTearDown(db.close);
      final (service, item, request) = await _fixture(db);
      pause.afterCommit = () {
        SessionManager(db);
      };
      expect(
        await service.applyPointsReconciliation(request, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      pause.afterCommit = null;
      expect((await service.getItem(item))!.current, 80);
      expect(
        await db.select(db.pointsReconciliationOperations).get(),
        hasLength(1),
      );
    },
  );

  test(
    'nested scope rollback keeps A10 zero-write while outer write commits',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final (service, item, request) = await _fixture(db);
      await db.transaction(() async {
        await expectLater(
          db.transaction(() async {
            expect(
              await service.applyPointsReconciliation(request, confirmed: true),
              PointsReconciliationStatus.unsupportedTransaction,
            );
            throw StateError('rollback middle savepoint');
          }),
          throwsStateError,
        );
        SessionManager(db);
        await db.customStatement(
          'UPDATE asset_items SET current=7 WHERE id=?',
          [item],
        );
      });
      expect((await service.getItem(item))!.current, 7);
      expect(await db.select(db.pointsReconciliationOperations).get(), isEmpty);
    },
  );

  test(
    'unfenced opaque backend fails before business writes, never bypasses guard',
    () async {
      // Explicit Drift extension deliberately omits the native leaf adapter.
      final db = AppDatabase.test(
        ApplyInterceptor(
          NativeDatabase.memory(),
        ).interceptWith(_AdmissionPause()),
      );
      addTearDown(db.close);
      // Raw synthetic seed only: this executor must remain deliberately unfenced.
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      final service = AssetService(db, currentUserId: session.getCurrentUserId);
      final asset = await db
          .into(db.assetBase)
          .insert(
            AssetBaseCompanion(
              userId: const Value('A'),
              platformId: const Value(1),
              name: const Value('legacy'),
              assetType: const Value('points'),
              totalValue: const Value(100),
              remainingValue: const Value(100),
              itemsAuthoritative: const Value(true),
            ),
          );
      final extension = await db
          .into(db.assetPoints)
          .insert(AssetPointsCompanion(assetId: Value(asset)));
      await db
          .into(db.pointsBatch)
          .insert(
            PointsBatchCompanion(
              assetPointsId: Value(extension),
              originalAmount: const Value(100),
              remainingAmount: const Value(100),
              source: const Value('初始'),
            ),
          );
      final item = await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'A',
              assetId: asset,
              itemType: 'points',
              unit: const Value('分'),
              name: 'zero',
              current: const Value(0),
            ),
          );
      final request = PointsReconciliationPlan(
        operationId: 'admission',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      );
      final before = await allRows(db);
      await expectLater(
        service.applyPointsReconciliation(request, confirmed: true),
        throwsA(isA<SqliteException>()),
      );
      expect(await allRows(db), before);
      await db.transaction(() => db.customStatement('SELECT 1'));
    },
  );

  test(
    'A10 rejects an existing outer transaction before any SQL or cross-store publish',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final (service, _, request) = await _fixture(db);
      final before = await allRows(db);
      final status = await db.transaction(
        () => service.applyPointsReconciliation(request, confirmed: true),
      );
      expect(status, PointsReconciliationStatus.unsupportedTransaction);
      // Zero writes: nested RELEASE is not a durable COMMIT, so no item,
      // baseline or operation record may be persisted.
      expect(await allRows(db), before);
    },
  );
}

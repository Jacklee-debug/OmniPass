import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  test(
    'statistics groups item current by type and unit without legacy double counting',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'typed',
        initialBalance: 999,
      );
      for (final row in [
        ('balance', '元', 80.0),
        ('credit', '元', 900.0),
        ('debt', '元', 50.0),
        ('times', '次', 3.0),
        ('times', '张', 2.0),
        ('membership', '期', 0.0),
      ]) {
        final itemId = await service.addItem(
          assetId: id,
          itemType: row.$1,
          name: row.$1,
          unit: row.$2,
          baseline: row.$1 == 'credit' ? 1000 : 100,
          current: row.$3,
          state: row.$1 == 'membership' ? '有效' : null,
        );
        if (row.$1 == 'credit') {
          // Legacy fixture: an old import could have available 900, limit 100.
          // New records reject this, but existing facts must remain readable.
          await db.customStatement(
            'UPDATE asset_items SET baseline=100 WHERE id=?',
            [itemId],
          );
          await service.updateItem(
            itemId,
            const AssetItemsCompanion(name: Value('旧授信')),
          );
          final original = (await service.getItem(itemId))!;
          expect(original.name, '旧授信');
          expect(original.baseline, 100);
          expect(original.current, 900);
        }
      }
      await service.createStoredValueAsset(
        platformId: 1,
        name: 'legacy',
        initialBalance: 20,
      );
      final stats = await service.getStatistics();
      expect(stats['currentByTypeAndUnit'], {
        'balance': {'元': 100.0},
        'credit': {'元': 900.0},
        'debt': {'元': 50.0},
        'times': {'次': 3.0, '张': 2.0},
      });
      expect(stats['valueByUnit'], {'元': 100.0, '次': 3.0, '张': 2.0});
      expect(
        (await db.getAssetById(id, userId: 'A'))!.remainingValue,
        999,
        reason:
            'compatibility projection never writes item values into old parent fields',
      );
    },
  );
  test(
    'statistics reads legacy points after sweep rather than stale pre-expiry snapshot',
    () async {
      await service.createPointsAsset(
        platformId: 1,
        name: 'expired',
        initialPoints: 100,
        effectiveUntil: DateTime(2000, 1, 1),
      );
      final stats = await service.getStatistics();
      expect(stats['valueByUnit'], {'积分': 0.0});
      expect(stats['expiredLossByUnit'], {'积分': 100.0});
    },
  );
  test('legacy subscription refs carry autoRenew', () async {
    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: 'legacy auto',
      currentPeriodEnd: DateTime.now().add(const Duration(days: 90)),
      autoRenew: true,
    );
    final refs = await NotificationService.collectRefs(service);
    expect(refs.single.assetId, id);
    expect(refs.single.autoRenew, isTrue);
  });
  test(
    'concurrent manual expiry accounts for batch loss exactly once',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'manual',
        initialPoints: 100,
      );
      final batch = (await service.getPointsBatchesForAsset(id)).single;
      final results = await Future.wait([
        for (var i = 0; i < 2; i++)
          service
              .markBatchExpired(id, batch.id)
              .then<Object>((value) => value, onError: (Object e) => e),
      ]);
      expect(results.whereType<double>(), hasLength(1));
      expect((await db.getPointsExtension(id, userId: 'A'))!.totalExpired, 100);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 0);
    },
  );
  test(
    'item-backed points never resweep legacy batches or write parent compatibility fields',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'migrated',
        initialPoints: 100,
        effectiveUntil: DateTime(2000, 1, 1),
      );
      final itemId = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'fact',
        baseline: 100,
        current: 70,
        unit: '积分',
        expiresAt: DateTime(2000, 1, 1),
      );
      final batches = await service.getPointsBatchesForAsset(id);
      expect(
        batches.single.status,
        'active',
        reason: 'legacy batches are not current fact after item migration',
      );
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
      expect((await service.getItem(itemId))!.current, 70);
      await service.getStatistics();
      expect((await db.getPointsExtension(id, userId: 'A'))!.totalExpired, 0);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
    },
  );
  test(
    'legacy amount APIs reject item-backed accounts without writing parent balance',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'typed',
        initialBalance: 999,
      );
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
        unit: '元',
        current: 80,
      );
      for (final call in [
        () => service.recharge(id, 10),
        () => service.consume(id, 10),
        () => service.earnPoints(id, 10),
        () => service.redeemPoints(id, 10),
      ]) {
        await expectLater(call(), throwsStateError);
      }
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 999);
      expect((await service.getItems(id)).single.current, 80);
    },
  );
  test(
    'item facts suppress stale legacy parent and points batch reminder refs',
    () async {
      final now = DateTime.now();
      final expiry = DateTime(now.year, now.month, now.day + 90);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'migrated',
        initialPoints: 100,
        effectiveUntil: expiry,
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'new fact',
        unit: '积分',
        current: 70,
        expiresAt: expiry.add(const Duration(days: 365)),
      );
      final refs = await NotificationService.collectRefs(service);
      expect(refs, hasLength(1));
      expect(refs.single.name, 'migrated·new fact');
      expect(refs.single.expireAt, expiry.add(const Duration(days: 365)));
    },
  );
  tearDown(() => db.close());
  test(
    'same sweep conserves balance for multiple due batches and is idempotent',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'points',
        initialPoints: 1000,
      );
      final ext = (await db.getPointsExtension(id, userId: 'A'))!;
      final initial = (await db.getPointsBatches(ext.id, userId: 'A')).single;
      await db.deductPointsBatch(
        initial.id,
        remaining: 700,
        status: 'active',
        userId: 'A',
      );
      for (final amount in [100.0, 200.0]) {
        await db.insertPointsBatch(
          PointsBatchCompanion(
            assetPointsId: Value(ext.id),
            originalAmount: Value(amount),
            remainingAmount: Value(amount),
            expiresAt: Value(DateTime(2000, 1, 1)),
            source: const Value('due'),
          ),
          userId: 'A',
        );
      }
      await Future.wait([
        service.getPointsBatchesForAsset(id),
        service.getPointsBatchesForAsset(id),
      ]);
      final after = (await db.getAssetById(id, userId: 'A'))!;
      expect(after.remainingValue, 700);
      expect((await db.getPointsExtension(id, userId: 'A'))!.totalExpired, 300);
      final batches = await service.getPointsBatchesForAsset(id);
      expect(
        batches
            .where((b) => b.status == 'active')
            .fold<double>(0, (s, b) => s + b.remainingAmount),
        after.remainingValue,
      );
      expect((await db.getPointsExtension(id, userId: 'A'))!.totalExpired, 300);
    },
  );
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/utils/date_utils.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_notification_action.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  test(
    'renewal keeps item, subscription card and reminder on the same date',
    () async {
      final old = DateTime(2020), next = DateTime(2090);
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'subscription',
        currentPeriodEnd: old,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service',
        expiresAt: old,
      );
      await service.renewAssetExpiry(id, next, expectedExpiresAt: old);
      final detail = (await service.getAssetDetail(id))!;
      expect(detail.asset.effectiveUntil, next);
      expect((await service.getItem(item))!.expiresAt, next);
      final contract = detail.extension as AssetSubscriptionData;
      expect(contract.currentPeriodEnd, next);
      expect(contract.nextRenewDate, next);
      expect(
        (await service.getFactProjection(detail.asset)).effectiveUntil,
        next,
      );
      expect(
        (await NotificationService.collectRefs(service)).single.expireAt,
        next,
      );
    },
  );

  test(
    'multiple items require a target and do not change unrelated deadlines',
    () async {
      final old = DateTime(2020), next = DateTime(2090);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'multiple',
      );
      final first = await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'first',
        expiresAt: old,
      );
      final second = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'second',
        expiresAt: DateTime(2080),
      );
      await expectLater(
        service.renewAssetExpiry(id, next, expectedExpiresAt: old),
        throwsStateError,
      );
      expect((await service.getItem(first))!.expiresAt, old);
      await service.renewAssetExpiry(
        id,
        next,
        itemId: first,
        expectedExpiresAt: old,
      );
      expect((await service.getItem(first))!.expiresAt, next);
      expect((await service.getItem(second))!.expiresAt, DateTime(2080));
      expect(
        (await service.getFactProjection(
          (await service.getAssetDetail(id))!.asset,
        )).effectiveUntil,
        DateTime(2080),
      );
    },
  );

  test('stale or foreign renewal rejects before changing anything', () async {
    final old = DateTime(2020), next = DateTime(2090);
    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: 'stale',
      currentPeriodEnd: old,
    );
    final item = await service.addItem(
      assetId: id,
      itemType: 'service',
      name: 'service',
      expiresAt: old,
    );
    await service.updateItem(
      item,
      AssetItemsCompanion(expiresAt: Value(DateTime(2080))),
    );
    await expectLater(
      service.renewAssetExpiry(id, next, itemId: item, expectedExpiresAt: old),
      throwsStateError,
    );
    final foreign = AssetService(db, currentUserId: () async => 'B');
    await expectLater(
      foreign.renewAssetExpiry(
        id,
        next,
        itemId: item,
        expectedExpiresAt: DateTime(2080),
      ),
      throwsStateError,
    );
    expect((await service.getItem(item))!.expiresAt, DateTime(2080));
    expect(
      (await db.getSubscriptionExtension(id, userId: 'A'))!.currentPeriodEnd,
      old,
    );
  });

  test(
    'subscription update failure rolls back the item and parent too',
    () async {
      final old = DateTime(2020), next = DateTime(2090);
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'rollback',
        currentPeriodEnd: old,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service',
        expiresAt: old,
      );
      await db.customStatement(
        "CREATE TRIGGER reject_renew BEFORE UPDATE ON asset_subscription BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      await expectLater(
        service.renewAssetExpiry(id, next, expectedExpiresAt: old),
        throwsA(anything),
      );
      expect((await service.getItem(item))!.expiresAt, old);
      expect((await service.getAssetDetail(id))!.asset.effectiveUntil, old);
    },
  );

  test(
    'removed authoritative items are not revived by parent renewal',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'deleted',
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service',
      );
      await service.deleteItem(item);
      await expectLater(
        service.renewAssetExpiry(id, DateTime(2090), expectedExpiresAt: null),
        throwsStateError,
      );
      expect(await service.getItems(id), isEmpty);
    },
  );

  test('old business intent cannot renew after a session transition', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'lease',
    );
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.renewAssetExpiry(
        id,
        DateTime(2090),
        expectedExpiresAt: null,
        admissionLease: lease,
      ),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect((await service.getAssetDetail(id))!.asset.effectiveUntil, isNull);
  });

  test('expiry today remains available until the following midnight', () async {
    final now = DateTime.now(), today = DateTime.now();
    final date = DateTime(today.year, today.month, today.day);
    await service.createStoredValueAsset(
      platformId: 1,
      name: 'today',
      effectiveUntil: date,
    );
    final stats = await service.getStatistics();
    expect(stats['expiredCount'], 0);
    expect(stats['expiringCount'], 1);
    expect(await service.getExpiredAssets(), isEmpty);
    expect(await service.getExpiringAssets(), hasLength(1));
    expect(AppDateUtils.isExpiredAtDayEnd(date, now), isFalse);
    expect(
      AppDateUtils.isExpiredAtDayEnd(
        date,
        DateTime(date.year, date.month, date.day + 1),
      ),
      isTrue,
    );
  });

  test(
    'an outer transaction cannot publish a renewal before real commit',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'outer',
      );
      await expectLater(
        db.transaction(
          () => service.renewAssetExpiry(
            id,
            DateTime(2090),
            expectedExpiresAt: null,
          ),
        ),
        throwsStateError,
      );
      expect((await service.getAssetDetail(id))!.asset.effectiveUntil, isNull);
    },
  );

  test(
    'an overdue asset can renew through today without becoming expired',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'day pass',
        effectiveUntil: DateTime(2000),
      );
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      await service.renewAssetExpiry(
        id,
        today,
        expectedExpiresAt: DateTime(2000),
      );
      expect((await service.getStatistics())['expiredCount'], 0);
    },
  );

  test('renewal bases use today for overdue dates and clamp month ends', () {
    expect(
      AppDateUtils.renewalBase(DateTime(2020), DateTime(2030, 1, 31, 12)),
      DateTime(2030, 1, 31),
    );
    expect(
      AppDateUtils.addCalendarMonths(DateTime(2030, 1, 31), 1),
      DateTime(2030, 2, 28),
    );
    expect(
      AppDateUtils.addCalendarMonths(DateTime(2028, 2, 29), 12),
      DateTime(2029, 2, 28),
    );
  });
}

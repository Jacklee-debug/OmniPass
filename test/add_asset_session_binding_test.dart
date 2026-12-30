import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an add intent cannot write under a changed session lease', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.createStoredValueAsset(
        platformId: 1,
        name: 'stale add',
        admissionLease: lease,
      ),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect(await service.getAllAssetsWithPlatform(), isEmpty);
  });

  test('a stale add intent reports a typed error, not an unrelated StateError', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    Object? error;
    try {
      await service.createStoredValueAsset(
        platformId: 1,
        name: 'typed stale add',
        admissionLease: lease,
      );
    } catch (e) {
      error = e;
    }
    expect(error, isA<ExpiredBusinessIntent>());
    expect(error, isNot(isA<StateError>()));
  });

  test('a stale item deletion reports only the typed session error', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: 'item owner',
    );
    final item = await service.addItem(
      assetId: assetId,
      itemType: 'membership',
      name: 'target',
    );
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.deleteItem(item, admissionLease: lease),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect(await service.getItem(item), isNotNull);
  });

  test('a stale batch expiry reports only the typed session error', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final assetId = await service.createPointsAsset(
      platformId: 1,
      name: 'batch owner',
      initialPoints: 50,
    );
    final batch = (await service.getPointsBatchesForAsset(assetId)).single;
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.markBatchExpired(assetId, batch.id, admissionLease: lease),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect((await service.getPointsBatchesForAsset(assetId)).single.status, 'active');
  });
}

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'support/authenticated_fixture.dart';
import 'support/auth_secure_storage_backend.dart';

class BusinessCommitBoundary extends QueryInterceptor {
  Future<void> Function()? beforeSend;
  @override Future<void> commitTransaction(TransactionExecutor inner) async {
    final hook = beforeSend; beforeSend = null;
    await hook?.call();
    await inner.send();
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BusinessCommitBoundary gate;
  late SessionManager session;
  late AssetService service;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'), (call) async => call.method == 'pendingNotificationRequests' ? <dynamic>[] : null);
    gate = BusinessCommitBoundary();
    db = AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
    session = SessionManager(db);
    await session.saveFixtureSession(db, 'A');
    expect(await session.getCurrentUserId(), 'A');
    service = AssetService(db, currentUserId: session.getCurrentUserId);
  });
  tearDown(() async { await db.close(); SecureStorageService.resetBackendForTesting(); });
  for (final transition in ['logout', 'same-account-login', 'rebuild']) {
    test('DATA-01 typed consume final native COMMIT rejects $transition', () async {
      final id = await service.createStoredValueAsset(platformId: 1, name: 'private');
      final item = await service.addItem(assetId: id, itemType: 'balance', name: 'balance', current: 100);
      gate.beforeSend = () async {
        if (transition == 'logout') { await session.logout(); expect(await session.getCurrentUserId(), isNull); }
        if (transition == 'same-account-login') { await session.saveFixtureSession(db, 'A'); }
        if (transition == 'rebuild') { SessionManager(db); }
      };
      await expectLater(service.consumeItem(item, 10), throwsA(isA<ExpiredBusinessIntent>()));
      expect((await db.getItemById(item, userId: 'A'))!.current, 100);
    });
  }
  for (final operation in ['consume', 'recharge', 'earn', 'redeem', 'update', 'delete', 'batchDelete']) {
    test('DATA-01 legacy $operation rejects real logout at native COMMIT', () async {
      final id = operation == 'consume' || operation == 'recharge'
          ? await service.createStoredValueAsset(platformId: 1, name: 'legacy', initialBalance: 100)
          : await service.createPointsAsset(platformId: 1, name: 'legacy', initialPoints: 100);
      gate.beforeSend = () async { await session.logout(); };
      final Future<void> mutation = switch(operation) {
        'consume' => service.consume(id, 10),
        'recharge' => service.recharge(id, 10),
        'earn' => service.earnPoints(id, 10),
        'redeem' => service.redeemPoints(id, 10),
        'update' => service.updateAsset(AssetBaseCompanion(id: Value(id), name: const Value('changed'))),
        'delete' => service.deleteAsset(id),
        _ => service.batchDeleteAssets([id]),
      };
      await expectLater(mutation, throwsA(isA<ExpiredBusinessIntent>()));
      final row = (await db.getAssetById(id, userId: 'A'))!;
      expect(row.name, 'legacy'); expect(row.remainingValue, 100);
      expect(await db.getTransactionsByAsset(id, userId: 'A'), isEmpty);
    });
  }
  test('DATA-01 nested typed operation carries lease to outer durable COMMIT', () async {
    final id = await service.createStoredValueAsset(platformId: 1, name: 'nested');
    final item = await service.addItem(assetId: id, itemType: 'balance', name: 'balance', current: 100);
    await expectLater(db.transaction(() async {
      await service.consumeItem(item, 10);
      gate.beforeSend = () async { await session.logout(); };
    }), throwsA(isA<ExpiredBusinessIntent>()));
    expect((await db.getItemById(item, userId: 'A'))!.current, 100);
  });
  for (final operation in ['insertMerchant', 'insertCategory']) {
    test('DATA-01 shared dictionary $operation fences native COMMIT', () async {
      await db.customSelect('SELECT 1').get();
      final before = (await db.select(db.merchants).get()).length;
      final beforeCategories = (await db.select(db.platformCategory).get()).length;
      gate.beforeSend = () async { await session.logout(); };
      await expectLater(operation == 'insertMerchant'
          ? service.insertMerchant(MerchantsCompanion.insert(name: 'new-private', category: 'custom'))
          : service.insertPlatformCategory(PlatformCategoryCompanion.insert(name: 'new-private')), throwsA(isA<ExpiredBusinessIntent>()));
      expect((await db.select(db.merchants).get()).length, before);
      expect((await db.select(db.platformCategory).get()).length, beforeCategories);
    });
  }
  test('DATA-01 owner resolver ABA cannot rebaseline entry epoch', () async {
    final id = await service.createStoredValueAsset(platformId: 1, name: 'private');
    final item = await service.addItem(assetId: id, itemType: 'balance', name: 'balance', current: 100);
    final malicious = AssetService(db, currentUserId: () async { SessionManager(db); return 'A'; });
    await expectLater(malicious.consumeItem(item, 10), throwsA(isA<ExpiredBusinessIntent>()));
    expect((await db.getItemById(item, userId: 'A'))!.current, 100);
  });
}

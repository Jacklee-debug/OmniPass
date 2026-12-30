import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'support/authenticated_fixture.dart';
import 'support/auth_secure_storage_backend.dart';
import 'oct16_transfer_security_test.dart' show Gate;
import 'remediation_transfer_session_test.dart' show snapshot;

const csv = '名称,平台,分类,类型,余额,单位\nprivate,p,other,other,1,u';
const csvB = '名称,平台,分类,类型,余额,单位\nsecond,p,other,other,1,u';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (c) async => c.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
    );
  });
  tearDown(SecureStorageService.resetBackendForTesting);

  test('CSV positive controls top-level and nested COMMIT preserve owned imports and direct return', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      final svc = AssetService(db, currentUserId: session.getCurrentUserId);
      expect(await svc.importFromCsv(csv), 1);
      // 同一份内容重复导入收敛为无操作（不产生重复资产）
      expect(await svc.importFromCsv(csv), 1);
      expect((await db.getAllAssets(userId: 'A')).length, 1);
      // 嵌套事务里导入另一份内容仍然正常提交
      await db.transaction(() async {
        expect(await svc.importFromCsv(csvB), 1);
      });
      expect((await db.getAllAssets(userId: 'A')).length, 2);
      expect(await svc.exportToCsv(), contains('private'));
    } finally { await db.close(); }
  });

  for (final nested in [false, true]) {
    test('CSV import same-ID ABA at final COMMIT nested=$nested restores every table and sequence', () async {
      final gate = Gate();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
      try {
        final session = SessionManager(db);
        await session.saveFixtureSession(db, 'A');
        final svc = AssetService(db, currentUserId: session.getCurrentUserId);
        final before = await snapshot(db);
        var injected = false;
        Object? result;
        Future<void> aba() async {
          await session.logout();
          await session.saveFixtureSession(db, 'A');
          expect(await session.getCurrentUserId(), 'A');
          injected = true;
        }
        if (!nested) gate.beforeCommit = aba;
        Future<void> action() async {
          result = await svc.importFromCsv(csv);
          if (nested) gate.beforeCommit = aba; // after nested RELEASE, at parent COMMIT
        }
        await expectLater(nested ? db.transaction(action) : action(), throwsA(isA<StateError>()));
        expect(injected, isTrue);
        if (!nested) expect(result, isNull);
        expect(await snapshot(db), before);
      } finally { await db.close(); }
    });
  }

  for (final op in ['import', 'export']) {
    for (final phase in ['entry', 'tail']) {
      test('CSV $op rejects reentrant same-owner resolver at $phase without rebaselining', () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        try {
          final session = SessionManager(db);
          await session.saveFixtureSession(db, 'A');
          final seed = AssetService(db, currentUserId: session.getCurrentUserId);
          await seed.createStoredValueAsset(platformId: 1, name: 'private-payload');
          final before = await snapshot(db);
          var calls = 0, injected = false;
          final svc = AssetService(db, currentUserId: () async {
            if (++calls == (phase == 'entry' ? 1 : 2)) {
              SessionManager(db);
              injected = true;
            }
            return 'A';
          });
          Object? result, error;
          try { result = op == 'import' ? await svc.importFromCsv(csv) : await svc.exportToCsv(); }
          catch (e) { error = e; }
          expect(injected, isTrue);
          expect(error, isA<ExpiredBusinessIntent>());
          expect(result, isNull);
          expect(await snapshot(db), before);
        } finally { await db.close(); }
      });
    }
  }

  test('CSV outer body rollback after nested import restores all SQL and sequences', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      final svc = AssetService(db, currentUserId: session.getCurrentUserId);
      final before = await snapshot(db);
      await expectLater(db.transaction(() async {
        expect(await svc.importFromCsv(csv), 1);
        throw StateError('synthetic outer failure');
      }), throwsA(isA<StateError>()));
      expect(await snapshot(db), before);
    } finally { await db.close(); }
  });
}

import 'dart:convert';
import 'package:drift/drift.dart' hide isNull, isNotNull;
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

class CommitBoundary extends QueryInterceptor {
  Future<void> Function()? beforeSend;
  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    final hook = beforeSend;
    beforeSend = null;
    await hook?.call();
    await inner.send();
  }
}

Future<String> snapshot(AppDatabase db) async {
  final all = <String, dynamic>{};
  for (final t in db.allTables) {
    all[t.actualTableName] =
        (await db
                .customSelect(
                  'SELECT * FROM "${t.actualTableName}" ORDER BY rowid',
                )
                .get())
            .map((r) => r.data)
            .toList();
  }
  all['sqlite_sequence'] =
      (await db
              .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
              .get())
          .map((r) => r.data)
          .toList();
  return jsonEncode(all);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (c) async =>
              c.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
        );
  });
  tearDown(SecureStorageService.resetBackendForTesting);
  for (final op in ['import', 'export']) {
    test(
      'DATA02 $op real logout at native COMMIT rejects without delivery',
      () async {
        final gate = CommitBoundary();
        final db = AppDatabase.test(
          NativeDatabase.memory().interceptWith(gate),
        );
        try {
          final session = SessionManager(db);
          await session.saveFixtureSession(db, 'A');
          final service = AssetService(
            db,
            currentUserId: session.getCurrentUserId,
          );
          await service.createStoredValueAsset(
            platformId: 1,
            name: 'synthetic-secret',
            cardNumber: 'synthetic-private',
          );
          final doc = await service.exportToJson();
          final before = await snapshot(db);
          gate.beforeSend = () async {
            await session.logout();
            expect(await session.getCurrentUserId(), isNull);
          };
          Object? error, result;
          try {
            result = op == 'import'
                ? await service.importFromJson(doc)
                : await service.exportToJson();
          } catch (e) {
            error = e;
          }
          expect(error, isNotNull);
          expect(result, isNull);
          expect(await snapshot(db), before);
        } finally {
          await db.close();
        }
      },
    );
  }
  test(
    'DATA02 initial resolver cannot rebaseline a same-owner epoch change',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      try {
        final seed = AssetService(db, currentUserId: () async => 'A');
        await seed.createStoredValueAsset(platformId: 1, name: 'synthetic');
        final bad = AssetService(
          db,
          currentUserId: () async {
            SessionNotificationAction.invalidate();
            return 'A';
          },
        );
        await expectLater(bad.exportToJson(), throwsA(isA<ExpiredBusinessIntent>()));
      } finally {
        await db.close();
      }
    },
  );
}

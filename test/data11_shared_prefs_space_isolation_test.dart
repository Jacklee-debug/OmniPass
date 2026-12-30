import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';

// DATA11 首片首个行为 RED：两个独立数据库共用同一个 preferences backend 时，
// 会话 key `current_user_id` 是无命名空间全局 key，第二个库会串读到第一个库的
// 会话（同一进程两库的"串读"缺陷）。GREEN 目标 = space namespace 隔离。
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

  test(
    'DATA11 two independent spaces must not share one current_user_id key',
    () async {
      // Same preferences backend (setMockInitialValues is process-global).
      final dbA = AppDatabase.test(NativeDatabase.memory());
      final dbB = AppDatabase.test(NativeDatabase.memory());
      addTearDown(dbA.close);
      addTearDown(dbB.close);

      // Each independent database belongs to its own space.
      final contextA = DatabaseContext(DatabaseSpaceId.generate());
      final contextB = DatabaseContext(DatabaseSpaceId.generate());

      final sessionA = SessionManager(dbA, context: contextA);
      await sessionA.saveFixtureSession(dbA, 'alice');

      // A second independent space must not observe A's session.
      final sessionB = SessionManager(dbB, context: contextB);
      // RED: current global key lets B read A's user id (cross-space leak).
      final leaked = await sessionB.getCurrentUserId();
      expect(leaked, isNull, reason: '第二个空间不得串读到第一个空间的 current_user_id');
    },
  );
}

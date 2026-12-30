import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';

// DATA11 S2b 行为 RED：非 legacy space 下，SessionManager 写的是命名 key
// （omnipass.v2/db/<space>/current_user_id），但通知链（SessionNotificationAction）
// 仍读裸 key 'current_user_id'，读到 null → 通知授权惰性（切库后通知不刷新）。
// GREEN 目标 = 通知链读命名 key。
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
    'DATA11 non-legacy space notification capture reads the namespaced key',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final context = DatabaseContext(DatabaseSpaceId.generate());
      final session = SessionManager(db, context: context);
      await session.saveFixtureSession(db, 'alice');

      // Session manager wrote the namespaced key. The notification chain must
      // capture that same durable owner, not null from the bare legacy key.
      final action = await SessionNotificationAction.capture(
        operation: (_) async => true,
      );
      expect(
        action.userId,
        'alice',
        reason: '非 legacy space 下通知链不得读裸 key 而丢失当前会话 owner',
      );
    },
  );
}

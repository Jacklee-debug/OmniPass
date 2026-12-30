// 首页头像只用「会话展示名快照」：不读库、不作废信任租约。
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late SessionManager session;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async =>
              call.method == 'pendingNotificationRequests' ? [] : true,
        );
  });

  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });

  test('登录后快照等于用户名，登出后为 null', () async {
    expect(session.cachedDisplayName, isNull);
    expect(session.cachedUserId, isNull);

    final user = await session.authService.register(
      username: '头像账户',
      email: 'avatar@example.test',
      password: 'secret123',
    );
    await session.login('头像账户', 'secret123');

    expect(session.cachedDisplayName, '头像账户');
    expect(session.cachedUserId, user.id);

    await session.logout();
    expect(session.cachedDisplayName, isNull);
    expect(session.cachedUserId, isNull);
  });

  test('换账号后快照跟着换，不留上一个账号的名字', () async {
    await session.authService.register(
      username: 'first-account',
      email: 'first@example.test',
      password: 'secret123',
    );
    await session.authService.register(
      username: 'second-account',
      email: 'second@example.test',
      password: 'secret123',
    );

    await session.login('first-account', 'secret123');
    expect(session.cachedDisplayName, 'first-account');

    await session.logout();
    await session.login('second-account', 'secret123');
    expect(session.cachedDisplayName, 'second-account');
  });

  test('读快照不改变授权状态：反复读取后仍能正常取当前用户', () async {
    await session.authService.register(
      username: 'reader',
      email: 'reader@example.test',
      password: 'secret123',
    );
    await session.login('reader', 'secret123');

    for (var i = 0; i < 5; i++) {
      expect(session.cachedDisplayName, 'reader');
    }
    final current = await session.getCurrentUser();
    expect(current?.username, 'reader');
  });
}

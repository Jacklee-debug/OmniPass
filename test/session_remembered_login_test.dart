// 记住本设备：登录成功后免密冷启动；开关、退出均会失效。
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
  late MockSecureStorageBackend secrets;
  late User user;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secrets = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(secrets);
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    user = await session.authService.register(
      username: 'remember-account',
      email: 'remember@example.test',
      password: 'secret123',
    );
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
  });

  test('登录成功后冷启动免密恢复同一账户', () async {
    await session.login(user.username, 'secret123');
    await session.rememberThisDevice(user.id);
    expect(secrets.values, contains('remembered_session:${user.id}'));

    SessionManager.resetProcessStateForTesting();
    final cold = SessionManager(db);
    expect(await cold.getCurrentUser(), isNull);
    expect(await cold.tryRememberedSession(), isTrue);
    expect((await cold.getCurrentUser())?.id, user.id);
  });

  test('开启「每次打开需要密码」后令牌被清空，冷启动仍需密码', () async {
    await session.login(user.username, 'secret123');
    await session.rememberThisDevice(user.id);
    await session.setRequirePasswordOnLaunch(true);

    expect(
      secrets.values.keys.any((k) => k.startsWith('remembered_session:')),
      isFalse,
    );
    SessionManager.resetProcessStateForTesting();
    final cold = SessionManager(db);
    expect(await cold.tryRememberedSession(), isFalse);
    expect(await cold.getCurrentUser(), isNull);
  });

  test('退出登录后清掉令牌，冷启动不再免密', () async {
    await session.login(user.username, 'secret123');
    await session.rememberThisDevice(user.id);
    await session.forgetThisDevice(user.id);

    SessionManager.resetProcessStateForTesting();
    final cold = SessionManager(db);
    expect(await cold.tryRememberedSession(), isFalse);
  });

  test('没有令牌时不会免密', () async {
    SessionManager.resetProcessStateForTesting();
    final cold = SessionManager(db);
    expect(await cold.tryRememberedSession(), isFalse);
  });
}

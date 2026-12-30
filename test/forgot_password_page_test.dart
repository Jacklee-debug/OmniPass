import 'package:drift/native.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/auth/presentation/forgot_password_page.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/services/auth_service.dart';

class _MemorySecureStorage implements SecureStorageBackend {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> deleteAll() async => values.clear();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

void main() {
  late AppDatabase db;
  late AuthService authService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(_MemorySecureStorage());
    db = AppDatabase.test(NativeDatabase.memory());
    authService = AuthService(db);
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  testWidgets('pending without hash cannot enter password reset', (
    tester,
  ) async {
    final user = await authService.registerPending(
      username: 'pending',
      email: 'pending@example.test',
      password: 'original123',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: ForgotPasswordPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), user.username);
    await tester.enterText(find.byType(TextFormField).at(1), user.email);
    await tester.tap(find.widgetWithText(ElevatedButton, '核对本地信息'));
    await tester.pumpAndSettle();
    expect(find.text('请输入新密码'), findsNothing);
    expect(find.textContaining('请使用原密码登录继续注册'), findsOneWidget);
    expect((await db.getUserById(user.id))!.passwordHash, user.passwordHash);
  });

  testWidgets(
    'forgot-password submits the configured recovery code to the service',
    (tester) async {
      final user = await authService.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save(user.username, 'ABCD-EFGH-JKLM');
      final router = GoRouter(
        initialLocation: '/forgot-password',
        routes: [
          GoRoute(
            path: '/forgot-password',
            builder: (_, _) => const ForgotPasswordPage(),
          ),
          GoRoute(
            path: '/login',
            builder: (_, _) => const Scaffold(body: Text('test login')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(0), user.username);
      await tester.enterText(find.byType(TextFormField).at(1), user.email);
      await tester.tap(find.widgetWithText(ElevatedButton, '核对本地信息'));
      await tester.pumpAndSettle();
      expect(find.text('请输入账户恢复码'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'abcd-efgh-jklm');
      await tester.tap(find.widgetWithText(ElevatedButton, '验证恢复码'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(0), 'new-password');
      await tester.enterText(find.byType(TextFormField).at(1), 'new-password');
      await tester.ensureVisible(find.widgetWithText(ElevatedButton, '重置密码'));
      await tester.tap(find.widgetWithText(ElevatedButton, '重置密码'));
      await tester.pumpAndSettle();
      expect(find.text('test login'), findsOneWidget);
      final updated = (await db.getUserById(user.id))!;
      expect(
        authService.verifyPassword('new-password', updated.passwordHash),
        isTrue,
      );
    },
  );

  testWidgets('forgot-password verification accepts email case differences', (
    tester,
  ) async {
    final suffix = DateTime.now().microsecondsSinceEpoch.toString();
    final user = await authService.register(
      username: 'recover_$suffix',
      email: 'recover_$suffix@example.test',
      password: 'test-only-$suffix',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: ForgotPasswordPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('不会发送邮件验证码'), findsOneWidget);
    expect(find.text('请输入用户名和邮箱核对本地账户信息'), findsOneWidget);
    expect(find.textContaining('未设置恢复码的老账户仅核对本地用户名和邮箱'), findsOneWidget);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), user.username);
    await tester.enterText(fields.at(1), user.email.toUpperCase());
    await tester.tap(find.widgetWithText(ElevatedButton, '核对本地信息'));
    await tester.pumpAndSettle();

    expect(find.text('请输入新密码'), findsOneWidget);
    expect(find.text('请输入用户名和邮箱验证身份'), findsNothing);
  });
}

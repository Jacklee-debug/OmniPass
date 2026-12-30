// 切换账号后，账户页/个人资料页必须显示新账号。
//
// 回归背景（2026-11 真机反馈）：两个页面各自持有一个不监听会话的
// FutureProvider，整个进程只算一次；用另一个用户名登录后仍显示上一个账号的
// 用户名，用户以为「登进了别人的账户」。
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SessionManager session;
  late ProviderContainer container;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    container = ProviderContainer(
      overrides: [sessionManagerProvider.overrideWithValue(session)],
    );
    container.listen(currentUserProvider, (_, __) {});
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> addUser(String name, String password) =>
      session.authService.register(
        username: name,
        email: '$name@example.test',
        password: password,
      );

  Future<void> signIn(String name, String password) async {
    await session.login(name, password);
    container.read(authStateProvider.notifier).setAuthenticated(true);
  }

  Future<void> signOut() async {
    await session.logout();
    container.read(authStateProvider.notifier).setAuthenticated(false);
  }

  test('两个账号交替登录，页面读到的用户跟着切换', () async {
    await addUser('zhangsan', 'old-secret');
    await addUser('13627626666', 'new-secret');

    await signIn('zhangsan', 'old-secret');
    expect((await container.read(currentUserProvider.future))?.username,
        'zhangsan');

    await signOut();
    await signIn('13627626666', 'new-secret');
    expect((await container.read(currentUserProvider.future))?.username,
        '13627626666',
        reason: '换个用户名登录后仍显示上一个账号就是「登进别人账户」的观感');

    await signOut();
    await signIn('zhangsan', 'old-secret');
    expect((await container.read(currentUserProvider.future))?.username,
        'zhangsan');
  });

  test('登出后页面不再显示上一个账号', () async {
    await addUser('solo', 'solo-secret');
    await signIn('solo', 'solo-secret');
    expect((await container.read(currentUserProvider.future))?.username, 'solo');

    await signOut();
    expect(await container.read(currentUserProvider.future), isNull);
  });
}

import 'dart:async';
import 'dart:io';

import 'package:omnipass/core/app_info.dart';
import 'package:omnipass/features/settings/presentation/about_page.dart';
import 'package:omnipass/features/settings/presentation/catalog_reference_page.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/theme.dart';
import 'package:omnipass/database/app_database.dart' show User;
import 'package:omnipass/features/auth/presentation/profile_page.dart';
import 'package:omnipass/features/settings/presentation/item_names_manage.dart';
import 'package:omnipass/features/settings/presentation/settings_page.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/services/preferences_writer.dart';
import 'package:omnipass/services/reminder_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _RejectWrite extends InMemorySharedPreferencesStore {
  _RejectWrite(this.throwsOnWrite) : super.withData({});
  final bool throwsOnWrite;
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (throwsOnWrite) throw StateError('storage refused');
    return false;
  }
}

class _Backup extends BackupService {
  _Backup({super.context});
  @override
  Future<DateTime?> lastBackupTime() async => DateTime(2026, 1, 1);
  @override
  Future<String> getBackupDirPath() async => '/local/test-backups';
}

User _user(String id) => User(
  id: id,
  username: 'demo_$id',
  email: 'hidden@example.org',
  passwordHash: '',
  displayName: '小林',
  createdAt: DateTime(2025),
  updatedAt: DateTime(2025),
);
EquityCatalogService _catalog(String id) =>
    EquityCatalogService(currentUserId: () async => id);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => SharedPreferences.setMockInitialValues({}));

  test('同库自定义名称按不可变账户 ID 隔离，旧共享内容不读、不覆盖', () async {
    const legacy = 'balance=旧余额;points=旧积分';
    SharedPreferences.setMockInitialValues({'custom_item_names': legacy});
    final a = _catalog('a/b');
    final b = _catalog('a%2Fb');
    await a.addCustomItemName('balance', '甲的余额');
    await b.addCustomItemName('balance', '乙的余额');
    await b.removeCustomItemName('balance', '甲的余额');
    expect(await _catalog('a/b').customItemNames('balance'), ['甲的余额']);
    expect((await b.itemNameOptions())['balance'], isNot(contains('甲的余额')));
    expect(await b.customItemNames('balance'), ['乙的余额']);
    expect(await a.customItemNames('points'), isEmpty);
    expect((await b.itemNameOptions()).length, 10);
    expect(
      (await SharedPreferences.getInstance()).getString('custom_item_names'),
      legacy,
    );
    await expectLater(
      EquityCatalogService().addCustomItemName('balance', '无主'),
      throwsStateError,
    );
  });
  test('等待写入时身份变化会取消旧请求，重新登录同一账户也不能复用', () async {
    final writer = PreferencesWriter();
    final hold = Completer<void>();
    final first = writer.run(() => hold.future);
    String owner = 'A';
    final catalog = EquityCatalogService(
      currentUserId: () async => owner,
      writer: writer,
    );
    final request = catalog.addCustomItemName('balance', 'A-only');
    await Future<void>.delayed(Duration.zero);
    owner = 'B';
    hold.complete();
    await first;
    await expectLater(request, throwsA(isA<ExpiredBusinessIntent>()));
    expect(await catalog.customItemNames('balance'), isEmpty);
    final stale = catalog.addCustomItemName('balance', 'B-only');
    SessionNotificationAction.invalidate();
    await expectLater(stale, throwsA(isA<ExpiredBusinessIntent>()));
    expect(await catalog.customItemNames('balance'), isEmpty);
  });

  for (final throwing in [true, false]) {
    test('持久化失败后缓存回读原值，抛异常=$throwing', () async {
      SharedPreferencesStorePlatform.instance = _RejectWrite(throwing);
      final reminder = ReminderService();
      final b = BackupService();
      await expectLater(b.setAutoBackupEnabled(false), throwsStateError);
      await expectLater(reminder.setEnabled(false), throwsStateError);
      await expectLater(reminder.setReminderDays(45), throwsStateError);
      await expectLater(
        _catalog('A').addCustomItemName('times', '未写入'),
        throwsStateError,
      );
      expect(await b.isAutoBackupEnabled(), isTrue);
      expect(await reminder.isEnabled(), isTrue);
      expect(await reminder.getReminderDays(), 30);
      expect(await _catalog('A').customItemNames('times'), isEmpty);
    });
  }

  Future<void> show(
    WidgetTester t,
    Widget page, {
    double width = 360,
    double scale = 1,
    bool dark = false,
    bool fail = false,
    DatabaseContext? scope,
    GoRouter? router,
  }) async {
    t.view.physicalSize = Size(width, width >= 760 ? 632 : 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          if (scope != null)
            activeDatabaseContextProvider.overrideWithValue(scope),
          currentUserProvider.overrideWith((ref) async {
            if (fail) throw StateError('read failure');
            return _user('a');
          }),
          catalogServiceProvider.overrideWithValue(_catalog('a')),
          backupServiceProvider.overrideWithValue(_Backup(context: scope)),
        ],
        child: router == null
            ? MaterialApp(
                theme: theme,
                builder: (ctx, child) => MediaQuery(
                  data: MediaQuery.of(
                    ctx,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: page,
              )
            : MaterialApp.router(routerConfig: router),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('目录损坏时显示可重试状态且不覆写原始值', (t) async {
    const key = 'custom_item_names/v2/a';
    SharedPreferences.setMockInitialValues({key: '{bad'});
    await show(t, const ItemNamesManagePage());
    expect(find.text('重新读取'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(key), '{bad');
    await prefs.remove(key);
    await t.tap(find.text('重新读取'));
    await t.pumpAndSettle();
    expect(find.byTooltip('添加余额名称'), findsOneWidget);
  });

  testWidgets('大字号窄屏图表选择与提醒设置均可操作', (t) async {
    await show(
      t,
      const SettingsCenterPage(section: SettingsSection.display),
      width: 320,
      scale: 2,
    );
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.text('饼图'));
    await t.tap(find.text('饼图'));
    await t.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString('default_chart_type'),
      'pie',
    );
    await show(
      t,
      const SettingsCenterPage(section: SettingsSection.reminders),
      width: 320,
      scale: 2,
    );
    expect(t.takeException(), isNull);
  });
  testWidgets('深色旧入口可读，资料读取失败与退出登录分开处理', (t) async {
    await show(t, const SettingsCenterPage(), dark: true);
    final title = find.text('商户设置');
    final fg = DefaultTextStyle.of(t.element(title)).style.color!;
    final bg = Theme.of(t.element(title)).scaffoldBackgroundColor;
    expect(
      (fg.computeLuminance() + .05) / (bg.computeLuminance() + .05),
      greaterThan(4.5),
    );
    await show(t, const SettingsPage(), fail: true);
    expect(find.text('资料读取失败'), findsOneWidget);
    expect(find.text('未登录'), findsNothing);
  });

  testWidgets('桌面账户在右栏切换，备份与迁移区分影响范围', (t) async {
    await show(t, const SettingsPage(), width: 800);
    expect(find.text('编辑个人资料'), findsOneWidget);
    expect(find.text('hidden@example.org'), findsNothing);
    await t.tap(find.text('备份与迁移'));
    await t.pumpAndSettle();
    expect(find.text('本机数据库 · 所有账户'), findsOneWidget);
    expect(find.text('换机与导出 · 当前账户'), findsOneWidget);
    expect(find.text('清空当前账户的业务数据'), findsOneWidget);
    expect(find.text('/local/test-backups'), findsOneWidget);
  });
  testWidgets('手机资料从身份卡进入，返回保留来源', (t) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SettingsPage()),
        GoRoute(path: '/profile', builder: (_, _) => const ProfilePage()),
      ],
    );
    addTearDown(router.dispose);
    await show(t, const SettingsPage(), router: router);
    await t.tap(find.text('小林'));
    await t.pumpAndSettle();
    expect(find.text('修改登录密码'), findsOneWidget);
    expect(find.text('hidden@example.org'), findsNothing);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('商户与模板'), findsOneWidget);
  });
  testWidgets('非默认数据库从当前空间读写备份开关', (t) async {
    final scope = DatabaseContext(DatabaseSpaceId.generate());
    await BackupService(context: scope).setAutoBackupEnabled(false);
    await show(
      t,
      const SettingsCenterPage(section: SettingsSection.backup),
      scope: scope,
    );
    final toggle = find.widgetWithText(SwitchListTile, '自动备份');
    expect(t.widget<SwitchListTile>(toggle).value, isFalse);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(await BackupService(context: scope).isAutoBackupEnabled(), isTrue);
    expect(
      (await SharedPreferences.getInstance()).containsKey(
        'auto_backup_enabled',
      ),
      isFalse,
    );
  });

  test('默认版本与构建号和 pubspec 保持一致', () {
    expect(
      File('pubspec.yaml').readAsLinesSync(),
      contains('version: $kAppVersionWithBuild'),
    );
  });
  for (final page in const <Widget>[
    ProfilePage(),
    ItemNamesManagePage(),
    AboutPage(),
    CatalogReferencePage(),
    SettingsCenterPage(section: SettingsSection.privacy),
    SettingsCenterPage(section: SettingsSection.backup),
  ]) {
    testWidgets(
      '320 宽两倍字号深色账户内容 ${page is SettingsCenterPage ? page.section : page.runtimeType}',
      (t) async {
        await show(t, page, width: 320, scale: 2, dark: true);
        expect(t.takeException(), isNull);
        if (page is CatalogReferencePage) {
          await t.ensureVisible(find.text('条目类型'));
          await t.tap(find.text('条目类型'));
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        }
      },
    );
  }

  testWidgets('模拟写入被拒绝时，自动备份开关回退且提示失败', (t) async {
    SharedPreferencesStorePlatform.instance = _RejectWrite(false);
    await show(t, const SettingsCenterPage(section: SettingsSection.backup));
    final toggle = find.widgetWithText(SwitchListTile, '自动备份');
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(t.widget<SwitchListTile>(toggle).value, isTrue);
    expect(find.text('自动备份设置保存失败，请重试'), findsOneWidget);
  });

  testWidgets('macOS 窗口明确拒绝截屏保护时禁用开关，保留已存偏好', (t) async {
    const channel = MethodChannel('omnipass/secure_screen');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    int writes = 0;
    try {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'supportsCaptureGuard') return false;
        writes++;
        return null;
      });
      SharedPreferences.setMockInitialValues({'omnipass.block_capture': true});
      await show(t, const SettingsCenterPage(section: SettingsSection.privacy));
      final toggle = find.widgetWithText(SwitchListTile, '禁止截屏与后台预览');
      expect(t.widget<SwitchListTile>(toggle).onChanged, isNull);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          'omnipass.block_capture',
        ),
        isTrue,
      );
      expect(writes, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}

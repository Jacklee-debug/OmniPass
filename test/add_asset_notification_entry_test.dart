import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

// Real AddAssetPage and services; only storage/platform boundaries are synthetic.
// Record whether the first reload precedes the real business-owner resolver.
class _CaptureEntryStore extends InMemorySharedPreferencesStore {
  _CaptureEntryStore(super.data, this.revoke, this.beforeOwnerRead)
    : super.withData();
  final bool revoke;
  final bool Function() beforeOwnerRead;
  bool? firstReadBeforeOwner;
  bool armed = true;
  int captures = 0;

  @override
  Future<Map<String, Object>> getAll() async {
    if (armed) {
      armed = false;
      firstReadBeforeOwner = beforeOwnerRead();
      captures++;
      if (revoke) SessionNotificationAction.invalidate();
    }
    return super.getAll();
  }
}

Future<Map<String, List<Map<String, Object?>>>> _rows(AppDatabase db) async {
  final result = <String, List<Map<String, Object?>>>{};
  final tables = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
      )
      .get();
  for (final table in tables) {
    final name = table.read<String>('name');
    final escaped = name.replaceAll('"', '""');
    final rows = await db.customSelect('SELECT * FROM "$escaped"').get();
    final data = rows
        .map((row) => Map<String, Object?>.from(row.data))
        .toList();
    data.sort((a, b) => jsonEncode(a).compareTo(jsonEncode(b)));
    result[name] = data;
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late AppDatabase db;
  late SessionManager session;
  late AssetService service;
  final calls = <String>[];
  var ownerReads = 0;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'pendingNotificationRequests':
              return <Map<String, dynamic>>[];
            case 'cancelAll':
            case 'zonedSchedule':
              return null;
            default:
              throw MissingPluginException(call.method);
          }
        });
    await NotificationService.init();
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    await db
        .into(db.users)
        .insert(
          UsersCompanion.insert(
            id: 'A',
            username: 'entry-fixture',
            email: 'entry@example.test',
            passwordHash: session.authService.hashPassword('fixture-password'),
          ),
        );
    await session.saveUserSession('A', password: 'fixture-password');
    service = AssetService(
      db,
      currentUserId: () {
        ownerReads++;
        return session.getCurrentUserId();
      },
    );
    await service.insertMerchant(
      MerchantsCompanion.insert(name: '入口见证商户', category: 'custom'),
    );
  });

  tearDown(() async {
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> drive(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  for (final revoke in [false, true]) {
    testWidgets(
      'real add entry ${revoke ? 'rejects revoked capture without any persisted write' : 'saves valid input and completes its pushed route'}',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var returned = false;
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) =>
                  const Scaffold(body: Text('entry destination')),
            ),
            GoRoute(path: '/add', builder: (_, _) => const AddAssetPage()),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              assetServiceProvider.overrideWithValue(service),
              sessionManagerProvider.overrideWithValue(session),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.runAsync(() async {
          // Do not await push: its completion requires subsequent fake frames.
          router.push<void>('/add').then((_) => returned = true);
        });
        await drive(tester);
        final merchant = find.widgetWithText(
          DropdownButtonFormField<String>,
          '选择商户',
        );
        await tester.tap(merchant);
        await tester.pumpAndSettle();
        final witness = find.text('入口见证商户');
        if (witness.evaluate().isEmpty) {
          // 预置商户已过百，目标商户可能在菜单可视区之外：先滚到它出现。
          await tester.dragUntilVisible(
            witness,
            find.byType(Scrollable).last,
            const Offset(0, -160),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(witness.last);
        await drive(tester);
        await tester.tap(find.text('添加条目'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('item-current')), '8');
        await tester.tap(find.byKey(const ValueKey('equity-submit')));
        await tester.pumpAndSettle();
        final nameField = find.byWidgetPredicate(
          (w) =>
              w is TextField && w.decoration?.labelText == '权益名称（默认=商户+权益类型）',
        );
        await tester.enterText(nameField, '独立新增入口见证');
        expect(
          tester.widget<TextField>(nameField).controller!.text,
          '独立新增入口见证',
        );
        await tester.ensureVisible(find.text('保存'));
        await tester.pumpAndSettle();
        final before = await tester.runAsync(() => _rows(db));
        final backing = await SharedPreferencesStorePlatform.instance.getAll();
        ownerReads = 0;
        final store = _CaptureEntryStore(
          backing,
          revoke,
          () => ownerReads == 0,
        );
        SharedPreferencesStorePlatform.instance = store;
        final callsBefore = List<String>.of(calls);
        await tester.runAsync(() => tester.tap(find.text('保存')));
        await drive(tester);
        expect(
          store.captures,
          1,
          reason: 'the actual notification capture reload must be reached',
        );
        expect(
          store.firstReadBeforeOwner,
          isTrue,
          reason: 'notification capture must precede business owner resolution',
        );
        if (revoke) {
          expect(
            await tester.runAsync(() => _rows(db)),
            before,
            reason:
                'every memory DB table and sqlite_sequence must remain unchanged',
          );
          expect(
            await store.getAll(),
            backing,
            reason: 'no learning or reminder metadata write',
          );
          expect(
            calls,
            callsBefore,
            reason: 'no notification dispatch after rejection',
          );
          expect(find.text('会话已变更，此操作已失效；请重新打开并保存'), findsOneWidget);
          expect(find.textContaining('权益已添加'), findsNothing);
          expect(find.textContaining('添加失败'), findsNothing);
          expect(find.byType(AddAssetPage), findsOneWidget);
          expect(router.canPop(), isTrue);
          expect(returned, isFalse);
          expect(
            tester
                .widget<ElevatedButton>(
                  find.widgetWithText(ElevatedButton, '保存'),
                )
                .onPressed,
            isNotNull,
          );
          expect(find.byType(CircularProgressIndicator), findsNothing);
        } else {
          final assets = await tester.runAsync(
            () => db.getAllAssets(userId: 'A'),
          );
          expect(assets, hasLength(1));
          expect(assets!.single.name, '独立新增入口见证');
          expect(
            await tester.runAsync(() => db.select(db.assetItems).get()),
            hasLength(1),
          );
          expect(returned, isTrue);
          expect(router.canPop(), isFalse);
          expect(find.byType(AddAssetPage), findsNothing);
          expect(find.text('entry destination'), findsOneWidget);
          expect(find.textContaining('权益已添加'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}

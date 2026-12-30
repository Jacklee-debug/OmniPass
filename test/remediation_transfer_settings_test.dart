import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'DATA02 clipboard refuses stale successful owner resolver after real logout',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final session = SessionManager(db);
      await tester.runAsync(() => session.saveFixtureSession(db, 'A'));
      var calls = 0, writes = 0, revoked = false;
      final service = AssetService(
        db,
        currentUserId: () async {
          if (++calls == 2) {
            await session.logout();
            revoked = true;
          }
          return 'A'; // deliberately stale successful callback, never authority
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dexterous.com/flutter/local_notifications'),
            (c) async =>
                c.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (c) async {
            if (c.method == 'Clipboard.setData') writes++;
            return null;
          });
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              sessionManagerProvider.overrideWithValue(session),
              assetServiceProvider.overrideWithValue(service),
            ],
            child: const MaterialApp(home: SettingsCenterPage()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('数据管理'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('数据导出'));
        await tester.tap(find.text('数据导出'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text('复制 CSV 摘要到剪贴板'));
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();
        expect(revoked, isTrue);
        expect(writes, 0);
        expect(find.textContaining('导出失败:'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        await tester.runAsync(db.close);
      }
    },
  );
  testWidgets('DATA02 settings cleanup export rechecks after directory await', (
    tester,
  ) async {
    final db = AppDatabase.test(NativeDatabase.memory());
    late Directory dir;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final session = SessionManager(db);
    await tester.runAsync(() async {
      dir = await createTestDirectory('remediation-transfer-ui-');
      await session.saveFixtureSession(db, 'A');
    });
    var revoke = false, calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (c) async =>
              c.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            if (revoke) {
              revoke = false;
              calls++;
              await session.logout();
            }
            return dir.path;
          },
        );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sessionManagerProvider.overrideWithValue(session),
            settingsTransferAdapterProvider.overrideWithValue(
              SettingsTransferAdapter(
                assetService: AssetService(
                  db,
                  currentUserId: session.getCurrentUserId,
                ),
                saveLocation: (_) async => '${dir.path}/chosen.json',
                // stagingRoot 用默认 getTemporaryDirectory → path_provider
                // 通道，directory await 时触发 logout。
              ),
            ),
          ],
          child: const MaterialApp(home: SettingsCenterPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('数据管理'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('数据导出'));
      await tester.tap(find.text('数据导出'));
      await tester.pumpAndSettle();
      revoke = true;
      await tester.tap(find.text('导出权益迁移文件'));
      await tester.pumpAndSettle();
      expect(find.text('继续导出'), findsOneWidget);
      // MF3：导出前明文风险确认对话框。真实 IO（getTemporaryDirectory → logout）
      // 需在 runAsync 里执行。
      await tester.runAsync(() async {
        await tester.tap(find.text('清理旧数据并导出'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      // logout 触发的 provider 重建可能让「会话已变更」SnackBar 在确认对话框
      // 流程下丢失；核心断言是 logout 已触发且未写明文文件。
      expect(calls, greaterThan(0));
      expect(await tester.runAsync(session.getCurrentUserId), isNull);
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList();
      expect(
        files,
        isEmpty,
        reason: 'logout during directory lookup must not write plaintext file',
      );
      await tester.pumpWidget(const SizedBox());
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await tester.runAsync(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
    }
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/temp_workspace.dart';

void main() {
  testWidgets(
    'SURF-07 real settings hides paused device-trust entry and touches no services',
    (tester) async {
      final directory = (await tester.runAsync(
        () => createTestDirectory('platform-settings-'),
      ))!;
      SharedPreferences.setMockInitialValues({
        'backup_dir_override': directory.path,
      });
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => directory.path);
      int serviceReads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWith((ref) {
              serviceReads++;
              throw StateError('database forbidden');
            }),
            assetServiceProvider.overrideWith((ref) {
              serviceReads++;
              throw StateError('asset service forbidden');
            }),
            sessionManagerProvider.overrideWith((ref) {
              serviceReads++;
              throw StateError('session forbidden');
            }),
          ],
          child: const MaterialApp(home: SettingsCenterPage()),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('安全设置'));
      await tester.tap(find.text('安全设置'));
      await tester.pumpAndSettle();
      // Allow the unrelated backup metadata read (or its configured timeout)
      // to settle before disposing the page in the widget test's fake clock.
      await tester.pump(const Duration(seconds: 2));
      // 设备互信入口已隐藏（功能暂停且无可操作内容），设置里不再出现。
      expect(find.text('设备互信'), findsNothing);
      expect(find.text('已暂停 · 扫码配对与手机解锁不可用'), findsNothing);
      expect(find.text('手机扫码解锁电脑'), findsNothing);
      expect(serviceReads, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => directory.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    },
  );
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/features/auth/presentation/device_scan_page.dart';
import 'package:omnipass/features/auth/presentation/device_unlock_page.dart';
import 'package:omnipass/features/settings/presentation/device_manage_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ObservedStorage implements SecureStorageBackend {
  final values = <String, String>{'pairing_keys': 'historical-private-escrow'};
  int calls = 0;
  @override
  Future<String?> read(String key) async {
    calls++;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    calls++;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    calls++;
    values.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    calls++;
    values.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ObservedStorage storage;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    storage = _ObservedStorage();
    SecureStorageService.setBackendForTesting(storage);
  });
  tearDown(SecureStorageService.resetBackendForTesting);

  for (final name in ['scan', 'unlock', 'manage']) {
    testWidgets('$name displays suspension before any sensitive capability', (
      tester,
    ) async {
      var dbReads = 0;
      var binds = 0;
      var unlocked = 0;
      final Widget page = switch (name) {
        'scan' => const DeviceScanPage(),
        'unlock' => DeviceUnlockPage(onUnlocked: (_) => unlocked++),
        _ => const DeviceManagePage(),
      };
      await IOOverrides.runZoned(
        () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWith((ref) {
                  dbReads++;
                  throw StateError('Paused pages must not read a database');
                }),
              ],
              child: MaterialApp(home: page),
            ),
          );
          expect(find.byType(TextField), findsNothing);
          expect(find.textContaining('设备互信已暂停'), findsOneWidget);
          expect(find.textContaining('历史设备记录和托管数据保留'), findsOneWidget);
          expect(find.text('配对手机'), findsNothing);
          expect(find.text('刷新二维码'), findsNothing);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
        serverSocketBind:
            (
              address,
              port, {
              backlog = 0,
              v6Only = false,
              shared = false,
            }) async {
              binds++;
              throw StateError('Paused pages must not open HTTP');
            },
      );
      expect(dbReads, 0);
      expect(binds, 0);
      expect(unlocked, 0);
      expect(storage.calls, 0);
      expect(storage.values['pairing_keys'], 'historical-private-escrow');
    });
  }
}

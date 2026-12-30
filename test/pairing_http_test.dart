import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/pairing_service.dart';

/// Observes all legacy management access without reading a real database.
class _ObservedDatabase extends AppDatabase {
  _ObservedDatabase() : super.test(NativeDatabase.memory());
  int managementCalls = 0;

  Future<List<DeviceLink>> historicalLinks() => super.getAllDeviceLinks();

  @override
  Future<List<DeviceLink>> getAllDeviceLinks() {
    managementCalls++;
    return super.getAllDeviceLinks();
  }

  @override
  Future<void> revokeDeviceLink(String id) async {
    managementCalls++;
    await super.revokeDeviceLink(id);
  }

  @override
  Future<void> deleteDeviceLink(String id) async {
    managementCalls++;
    await super.deleteDeviceLink(id);
  }
}

/// The retired HTTP happy path is replaced by a fail-closed contract.
/// No network or production database is used, even in the RED run.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'paused management rejects every public entry and preserves historical links',
    () async {
      final db = _ObservedDatabase();
      addTearDown(db.close);
      await db.insertDeviceLink(
        DeviceLinksCompanion.insert(
          id: 'historical-no-owner',
          deviceName: 'private historical device',
          devicePubkey: 'pk',
          wrappedUnlockKey: 'historical-wrapped-secret',
          tokenHash: 'th',
          deviceType: const Value('android'),
        ),
      );
      for (final username in ['', 'alice', 'bob']) {
        final service = PairingService(db, currentUsername: username);
        await expectLater(
          service.listDeviceLinks(),
          throwsA(isA<UnsupportedError>()),
        );
        await expectLater(
          service.revokeLink('historical-no-owner'),
          throwsA(isA<UnsupportedError>()),
        );
        await expectLater(
          service.deleteLink('historical-no-owner'),
          throwsA(isA<UnsupportedError>()),
        );
      }
      expect(db.managementCalls, 0);
      final links = await db.historicalLinks();
      expect(links.single.status, 'active');
      expect(links.single.wrappedUnlockKey, 'historical-wrapped-secret');
    },
  );

  for (final unlockOnly in [false, true]) {
    test(
      'paused ${unlockOnly ? 'unlock' : 'pair'} never opens HTTP or calls back',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final service = PairingService(db, currentUsername: 'tester')
          ..unlockSecret = 'test-only-secret';
        var binds = 0;
        var callbacks = 0;
        await IOOverrides.runZoned(
          () async {
            await expectLater(
              service.startSession(
                unlockOnly: unlockOnly,
                desktopName: 'test desktop',
                localIpOverride: '127.0.0.1',
                onPair: (_) => callbacks++,
                onUnlock: (_) => callbacks++,
                onTimeout: () => callbacks++,
              ),
              throwsA(isA<UnsupportedError>()),
            );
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
                throw StateError('HTTP must not bind while pairing is paused');
              },
        );
        expect(binds, 0);
        expect(callbacks, 0);
      },
    );
  }
}

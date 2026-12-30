import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Object? sortKeys(Object? value) => switch (value) {
  Map() => {
    for (final key in (value.keys.cast<String>().toList()..sort()))
      key: sortKeys(value[key]),
  },
  List() => value.map(sortKeys).toList(),
  _ => value,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'B60-01 candidates reject contradictory FX and accept legacy precision',
    () async {
      final root = await Directory.systemTemp.createTemp('op-b60-fx-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/candidate.db');
      const key = 'fictional-audit-key-never-used-by-the-app';
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final db = open();
      try {
        final service = AssetService(db, currentUserId: () async => 'A');
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'fictional cash ledger',
        );
        await service.recharge(
          id,
          10,
          cashDirection: 'out',
          paidAmountCents: 10000,
          paidCurrency: 'USD',
          fxRateMicros: 7000000,
        );
        expect(
          (await service.getPaidSummary()).exactBaseTotalCents,
          BigInt.from(70000),
        );
        expect(await service.exportToJson(), contains('70000'));
        await service.recharge(
          id,
          1,
          cashDirection: 'out',
          paidAmountCents: 30000,
          paidCurrency: 'USD',
          fxRateMicros: 2333333,
        );
        await db.customStatement(
          'UPDATE transaction_ledger SET fx_rate_micros=2333300 '
          'WHERE paid_amount_cents=30000',
        );
        expect(await service.exportToJson(), contains('2333300'));
        await service.recharge(
          id,
          1,
          cashDirection: 'out',
          paidAmountCents: 1000,
          paidCurrency: 'USD',
          fxRateMicros: 7000000,
        );
        await db.customStatement(
          'UPDATE transaction_ledger SET paid_base_cents=NULL, fx_rate_micros=NULL '
          'WHERE paid_amount_cents=1000',
        );
      } finally {
        await db.close();
      }
      DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
      await verifyDatabaseCandidate(file, key);
      await verifyDatabaseCandidateStructure(file, key: key);
      final writer = open();
      try {
        await writer.customStatement(
          'UPDATE transaction_ledger SET paid_base_cents=2 WHERE paid_amount_cents=10000',
        );
      } finally {
        await writer.close();
      }
      DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
      for (final verify in [
        () => verifyDatabaseCandidate(file, key),
        () => verifyDatabaseCandidateStructure(file, key: key),
      ]) {
        await expectLater(
          verify(),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('折算'),
            ),
          ),
        );
      }
    },
  );

  test(
    'B60-02 reminder diagnostics redact both failure paths and discard the legacy log',
    () async {
      final root = await Directory.systemTemp.createTemp('op-b60-notif-');
      addTearDown(() => root.delete(recursive: true));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      SharedPreferences.setMockInitialValues({});
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(plugin, null);
      });
      messenger.setMockMethodCallHandler(paths, (_) async => root.path);
      const accountMarker = 'synthetic-account-only';
      const detailsMarker = 'synthetic-native-exception-details-only';
      final legacy = File('${root.path}/omnipass_exports/notif-debug.log');
      await legacy.parent.create(recursive: true);
      await legacy.writeAsString('legacy message $accountMarker\n');
      expect(await NotificationService.readRecentSyncFailures(), isEmpty);
      var failCancellation = true;
      messenger.setMockMethodCallHandler(plugin, (call) async {
        switch (call.method) {
          case 'initialize':
          case 'requestPermissions':
            return true;
          case 'pendingNotificationRequests':
            return [];
          case 'cancelAll' when !failCancellation:
            return null;
          case 'cancelAll':
          case 'zonedSchedule':
            throw PlatformException(
              code: call.method == 'zonedSchedule'
                  ? 'zonedSchedule_error'
                  : 'synthetic-native-code\nforged',
              message: '$accountMarker\nsynthetic-forged-log-line',
              details: {'key': detailsMarker},
            );
          default:
            throw MissingPluginException(call.method);
        }
      });
      await NotificationService.init();
      for (var attempt = 0; attempt < 50 && await legacy.exists(); attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await legacy.exists(), isFalse);
      expect(await NotificationService.syncNow(const []), isFalse);
      failCancellation = false;
      expect(
        await NotificationService.syncNow([
          ExpiringAssetRef(
            assetId: 1,
            name: 'fixture',
            expireAt: DateTime.now().add(const Duration(days: 90)),
          ),
        ]),
        isFalse,
      );
      final recent = await NotificationService.readRecentSyncFailures();
      final file = File('${root.path}/omnipass_exports/notif-debug-v2.log');
      final plaintext = await file.readAsString();
      expect(plaintext, isNot(contains(accountMarker)));
      expect(plaintext, isNot(contains(detailsMarker)));
      expect(plaintext, isNot(contains('forged')));
      expect(recent, hasLength(2));
      expect(recent.first, contains('enqueueException code=platform_error'));
      expect(
        recent.last,
        contains('schedulePartial code=zonedSchedule_error scheduled=0/'),
      );
      expect(await NotificationService.readLastSyncFailure(), recent.last);
    },
  );

  test(
    'B60-03 reconciliation rejects date and expiry-category contradictions atomically',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final source = AssetService(db, currentUserId: () async => 'A');
      final target = AssetService(db, currentUserId: () async => 'B');
      final asset = await source.createPointsAsset(
        platformId: 1,
        name: 'fixture',
        initialPoints: 100,
      );
      final item = await source.addItem(
        assetId: asset,
        itemType: 'points',
        unit: '积分',
        name: 'fixture item',
      );
      final preview = (await source.previewPointsReconciliation(asset))!;
      expect(
        await source.applyPointsReconciliation(
          PointsReconciliationPlan(
            operationId: 'synthetic-history',
            preview: preview,
            changes: [PointsReconciliationChange(itemId: item, current: 80)],
          ),
          confirmed: true,
        ),
        PointsReconciliationStatus.applied,
      );

      final exported = await source.exportToJson();
      for (final kind in ['parent', 'items', 'batches']) {
        for (final missingDate in [true, false]) {
          final doc = jsonDecode(exported) as Map;
          final archive =
              (doc['tables']['points_reconciliation_operations'] as List).single
                  as Map;
          final evidence =
              jsonDecode(archive['evidence_json'] as String) as Map;
          final plan = jsonDecode(archive['plan_json'] as String) as Map;
          final dateKey = kind == 'parent' ? 'effective_until' : 'expires_at';
          expect(evidence[kind][0][dateKey], isNull);
          if (missingDate) {
            if (kind == 'parent') {
              evidence['expiry'][kind] = 'expired';
            } else {
              evidence['expiry'][kind][0][1] = 'expired';
            }
          } else {
            evidence[kind][0][dateKey] = 1800000000;
          }
          final body = jsonEncode(sortKeys(evidence));
          archive['evidence_json'] = body;
          plan['digest'] = sha256.convert(utf8.encode(body)).toString();
          archive['plan_json'] = jsonEncode(sortKeys(plan));
          await expectLater(
            target.importFromJson(jsonEncode(doc)),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains('到期类别'),
              ),
            ),
            reason: '$kind missingDate=$missingDate',
          );
          expect(await target.getAllAssetsWithPlatform(), isEmpty);
        }
      }
      expect(await target.importFromJson(exported), 1);
      final stored = await (db.select(
        db.pointsReconciliationOperations,
      )..where((row) => row.userId.equals('B'))).getSingle();
      final imported = jsonDecode(stored.evidenceJson) as Map;
      expect(imported['items'][0]['expires_at'], isNull);
      expect(imported['expiry']['items'][0][1], 'undated');
      expect(
        (await target.getItems(
          (await target.getAllAssetsWithPlatform()).single.asset.id,
        )).single.current,
        80,
      );
    },
  );
}

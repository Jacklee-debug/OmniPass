import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/authenticated_fixture.dart';

class _AuditSecrets implements SecureStorageBackend {
  final values = <String, String>{};
  String? waitForWrite;
  String? rejectWrite;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    if (key == rejectWrite) throw StateError('synthetic write failure');
    if (key == waitForWrite) {
      entered.complete();
      await release.future;
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> deleteAll() async => values.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory support;
  late _AuditSecrets secrets;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('omnipass-b64-full-probe-');
    support = Directory('${root.path}/support')..createSync();
    secrets = _AuditSecrets();
    SecureStorageService.setBackendForTesting(secrets);
    SharedPreferences.setMockInitialValues({'auto_backup_enabled': true});
    messenger.setMockMethodCallHandler(
      paths,
      (call) async => call.method == 'getApplicationSupportDirectory'
          ? support.path
          : root.path,
    );
  });

  tearDown(() async {
    if (secrets.entered.isCompleted && !secrets.release.isCompleted) {
      secrets.release.complete();
    }
    SecureStorageService.resetBackendForTesting();
    messenger.setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'B64-01 invalid backups cannot count as restorable or suppress the next backup',
    () async {
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create();
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          live,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final database = open();
      try {
        final service = AssetService(database, currentUserId: () async => 'A');
        final asset = await service.createStoredValueAsset(
          platformId: 1,
          name: 'fixture',
        );
        await service.recharge(
          asset,
          10,
          cashDirection: 'out',
          paidCurrency: 'USD',
          paidAmountCents: 10000,
          fxRateMicros: 7000000,
        );
        await database.customStatement(
          "UPDATE transaction_ledger SET paid_base_cents=2 WHERE paid_currency='USD'",
        );
      } finally {
        await database.close();
      }
      final liveDigest = sha256.convert(await live.readAsBytes());
      var closes = 0;
      final backups = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => closes++,
          reopenAndVerify: () async {},
        ),
      );
      final invalidCash = throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('实付折算无效'),
        ),
      );
      await expectLater(backups.createBackup(), invalidCash);
      final directory = Directory(await backups.getBackupDirPath());
      expect(await directory.list().toList(), isEmpty);
      // Model a previously generated, newer backup that was never validated.
      final stamp = DateFormat(
        'yyyyMMdd_HHmmss_SSS',
      ).format(DateTime.now().add(const Duration(minutes: 1)));
      final old = await live.copy('${directory.path}/omnipass_$stamp.db');
      final management = (await backups.getBackupManagementEntries()).single;
      expect(management.file.path, old.path);
      expect(management.restorable, isFalse);
      expect(await backups.getRestoreCandidates(), isEmpty);
      expect(await backups.lastBackupTime(), isNull);
      expect(await backups.maybeAutoBackup(), isNull);
      expect(
        closes,
        2,
        reason: 'auto backup attempted despite the newer invalid copy',
      );
      await expectLater(backups.restoreBackup(old.path), invalidCash);
      expect(closes, 2);
      expect(sha256.convert(await live.readAsBytes()), liveDigest);
      expect(sha256.convert(await old.readAsBytes()), liveDigest);

      final writer = open();
      try {
        await writer.customStatement(
          "UPDATE transaction_ledger SET paid_base_cents=70000 WHERE paid_currency='USD'",
        );
      } finally {
        await writer.close();
      }
      final usable = await backups.createBackup();
      expect(
        {
          for (final entry in await backups.getBackupManagementEntries())
            entry.file.path: entry.restorable,
        },
        {usable: true, old.path: false},
      );
      expect((await backups.getRestoreCandidates()).single.path, usable);
      expect(
        await backups.lastBackupTime(),
        BackupService.parseBackupTimestamp(usable),
      );
      expect(await backups.maybeAutoBackup(), isNull);
      expect(closes, 3);
      await backups.restoreBackup(usable);
      expect(closes, 4);
    },
  );

  testWidgets(
    'B64-02 Settings drafts, cancellation and failures preserve the active recovery code',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      const owner = 'A';
      const username = 'fixture-A';
      const oldCode = 'ABCD-EFGH-JKLM';
      const storageKey = 'recovery_code_hash:$username';
      await tester.runAsync(() async {
        await session.saveFixtureSession(db, owner);
        expect(await session.getCurrentUserId(), owner);
        await RecoveryCodeService.save(username, oldCode);
        expect(await RecoveryCodeService.verify(username, oldCode), isTrue);
      });
      final oldHash = secrets.values[storageKey];
      expect(oldHash, isNotNull);
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sessionManagerProvider.overrideWithValue(session),
            assetServiceProvider.overrideWithValue(
              AssetService(db, currentUserId: session.getCurrentUserId),
            ),
          ],
          child: const MaterialApp(home: SettingsCenterPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('安全设置'));
      await tester.pumpAndSettle();
      final codePattern = RegExp(r'^[A-Z2-9]{4}(-[A-Z2-9]{4}){2}$');
      final draft = find.byWidgetPredicate(
        (widget) => widget is Text && codePattern.hasMatch(widget.data ?? ''),
      );
      final confirm = find.widgetWithText(FilledButton, '我已保存，启用新码');
      Future<void> generateDraft() async {
        await tester.tap(find.text('恢复码'));
        await tester.runAsync(() async {
          for (var i = 0; i < 40 && find.text('重新生成').evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump(const Duration(milliseconds: 10));
          }
        });
        await tester.tap(find.text('重新生成'));
        await tester.pumpAndSettle();
        expect(draft, findsOneWidget);
      }

      await generateDraft();
      expect(secrets.values[storageKey], oldHash);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(draft, findsNothing);
      expect(secrets.values[storageKey], oldHash);

      await generateDraft();
      final staleConfirm = tester.widget<FilledButton>(confirm).onPressed!;
      SessionNotificationAction.invalidate();
      await tester.runAsync(
        () async => await Function.apply(staleConfirm, const []),
      );
      await tester.pumpAndSettle();
      expect(draft, findsNothing);
      expect(secrets.values[storageKey], oldHash);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await session.saveFixtureSession(db, owner);
        expect(await session.getCurrentUserId(), owner);
      });
      await generateDraft();
      final newCode = tester.widget<Text>(draft).data!;
      expect(secrets.values[storageKey], oldHash);

      secrets.rejectWrite = storageKey;
      await tester.runAsync(() async {
        await Function.apply(
          tester.widget<FilledButton>(confirm).onPressed!,
          const [],
        );
      });
      await tester.pumpAndSettle();
      expect(draft, findsOneWidget);
      expect(secrets.values[storageKey], oldHash);
      secrets.rejectWrite = null;
      secrets.waitForWrite = storageKey;
      final enable = tester.widget<FilledButton>(confirm).onPressed!;
      late Future<void> completed;
      await tester.runAsync(() async {
        completed = Function.apply(enable, const []) as Future<void>;
        await secrets.entered.future;
        await Function.apply(enable, const []);
      });
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(
        draft,
        findsOneWidget,
        reason: 'activation cannot dismiss the visible new code',
      );
      expect(secrets.values[storageKey], oldHash);
      await tester.runAsync(() async {
        secrets.release.complete();
        await completed;
        expect(secrets.values[storageKey], isNot(oldHash));
        expect(await RecoveryCodeService.verify(username, oldCode), isFalse);
        expect(await RecoveryCodeService.verify(username, newCode), isTrue);
      });
      await tester.pumpAndSettle();
      expect(draft, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );
}

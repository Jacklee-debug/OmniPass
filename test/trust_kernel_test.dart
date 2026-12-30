// ignore_for_file: unnecessary_library_name
library omnipass_session;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:omnipass/services/reminder_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/trust_lifecycle.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/trust_signature_profile.dart';
import 'package:omnipass/services/database_context.dart';
import 'support/auth_secure_storage_backend.dart';
part '../lib/services/session_manager_impl.dart';
part '../lib/services/trust_kernel.dart';
part 'trust_admission_regressions.dart';
part 'support/private_session_notifications.dart';

Uint8List b(int n) => Uint8List.fromList(List.filled(32, n));
String hex(List<int> bytes) =>
    bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
void main() {
  group('Trust admission hardening', _trustAdmissionRegressions);
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late MockSecureStorageBackend backend;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    db = AppDatabase.test(NativeDatabase.memory());
    _TrustKernel._unsafeOwners.clear();
  });
  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });
  test(
    'remote tombstones remain distinct when two local accounts hold the same remote IDs',
    () async {
      final auth = AuthService(db);
      final p = await auth.register(
        username: 'phone-scope-P',
        email: 'P@example.test',
        password: 'test-password',
      );
      final r = await auth.register(
        username: 'phone-scope-R',
        email: 'R@example.test',
        password: 'test-password',
      );
      for (final user in [p, r]) {
        await db.customStatement(
          "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
          [user.id],
        );
        final ref =
            'trust:v2/${hex(b(5))}/remote/${base64Url.encode(utf8.encode(user.id))}.${hex(b(21))}.${hex(b(30))}/approver/1';
        backend.values[ref] = 'synthetic-secret';
        await db.customStatement(
          "INSERT INTO trust_remote_credentials VALUES (?,?,?,?,?,?,?,1,1,1,1,1,?,?,'active')",
          [user.id, b(21), b(30), b(2), b(3), b(4), b(6), ref, b(7)],
        );
      }
      await auth.deleteAccount(userId: p.id, password: 'test-password');
      await auth.deleteAccount(userId: r.id, password: 'test-password');
      expect(
        await db
            .customSelect(
              'SELECT * FROM trust_tombstones WHERE namespace_kind=2',
            )
            .get(),
        hasLength(2),
      );
    },
  );
  test('state projection exact independent Python CBOR digest', () async {
    final owner = Uint8List.fromList(List.generate(32, (i) => i));
    await db.customStatement(
      "INSERT INTO trust_account_fences VALUES ('local-A',1,'active',NULL)",
    );
    await db.customStatement(
      "INSERT INTO trust_owners VALUES (?,'local-A',?,?,?,1,1,1,?,'pending',?,?,?)",
      [
        owner,
        b(2),
        b(3),
        b(4),
        b(0),
        b(5),
        'trust:v2/i/owner/o/root/1',
        'trust:v2/i/owner/o/target/1',
      ],
    );
    final snapshot = await _TrustKernel(db)._snapshot(owner);
    expect(
      hex(await snapshot.digest()),
      '079b0d48443e223a6c5e437138ce707757b64a43d7c94edb7f57771572bd416c',
    );
  });
  test('8 simultaneous signed grants consume one durable receipt', () async {
    final f = await _Fixture.create(db, backend);
    final results = await Future.wait(
      List.generate(8, (_) => f.kernel._consume(f.attempt, f.grant)),
    );
    expect(
      results.where((r) => r.status == TrustGrantStatus.consumed),
      hasLength(1),
    );
    expect(
      results.where((r) => r.status == TrustGrantStatus.alreadyConsumed),
      hasLength(7),
    );
    expect(
      await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
      hasLength(1),
    );
    expect(
      (await db
              .customSelect('SELECT state FROM trust_login_challenges')
              .getSingle())
          .data['state'],
      'consumed',
    );
  });
  test(
    'receipt publishes actual process identity once, never replays after logout',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      expect(await manager.getCurrentUserId(), f.userId);
      await manager.logout();
      expect(await manager.getCurrentUserId(), isNull);
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        isNot(TrustGrantStatus.published),
      );
    },
  );
  test(
    'account security admission synchronously terminates grant lease before storage await',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      final suspension = TrustLifecycle.suspendAccount(
        db,
        f.userId,
        reason: 'password',
      );
      try {
        expect(SessionManager._authenticatedUserId, isNull);
      } finally {
        await suspension;
      }
      expect(await manager.getCurrentUserId(), isNull);
    },
  );
  test(
    'local password reauth revoke persists tombstone and immediately kills issuer grant lease',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      expect(
        await manager.revokeTrustApprover(
          deviceId: b(4),
          password: 'test-password',
        ),
        isTrue,
      );
      expect(await manager.getCurrentUserId(), isNull);
      expect(
        (await db.customSelect('SELECT * FROM trust_tombstones').get())
            .single
            .data['reason'],
        'revoked',
      );
      expect(
        (await db
                .customSelect('SELECT revocation_epoch FROM trust_owners')
                .getSingle())
            .data['revocation_epoch'],
        2,
      );
    },
  );
  test(
    'deleting owner retires evidence and deletes only its v2 keys, not old escrow',
    () async {
      final f = await _Fixture.create(db, backend);
      backend.values['pairing_keys'] = 'old-isolated';
      await AuthService(
        db,
      ).deleteAccount(userId: f.userId, password: 'test-password');
      expect(
        (await db.customSelect('SELECT status FROM trust_owners').getSingle())
            .data['status'],
        'retired',
      );
      expect(
        (await db
            .customSelect("SELECT * FROM trust_devices WHERE state='revoked'")
            .get()),
        hasLength(2),
      );
      expect(
        await db.customSelect('SELECT * FROM trust_tombstones').get(),
        hasLength(2),
      );
      expect(
        backend.values.keys.where(
          (k) => k.contains('/root/') || k.contains('/target/'),
        ),
        isEmpty,
      );
      expect(backend.values['pairing_keys'], 'old-isolated');
    },
  );
  test(
    'approver account deletion disables all remote namespaces, not other local accounts or namesakes',
    () async {
      final auth = AuthService(db);
      final p = await auth.register(
        username: 'phone-user',
        email: 'phone@example.test',
        password: 'test-password',
      );
      final r = await auth.register(
        username: 'other-user',
        email: 'other@example.test',
        password: 'test-password',
      );
      for (final user in [p, r]) {
        await db.customStatement(
          "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
          [user.id],
        );
      }
      final refs = <String>[];
      for (final entry in [(p.id, 21), (p.id, 22), (r.id, 23)]) {
        final owner = b(entry.$2), device = b(30);
        final ref =
            'trust:v2/${hex(b(5))}/remote/${base64Url.encode(utf8.encode(entry.$1))}.${hex(owner)}.${hex(device)}/approver/1';
        refs.add(ref);
        backend.values[ref] = 'synthetic-secret';
        final row = <String, Object>{
          'approver_local_user_id': entry.$1,
          'owner_id': owner,
          'approver_device_id': device,
          'authority_id': b(2),
          'root_public_key': b(3),
          'target_device_id': b(4),
          'target_public_key': b(6),
          'device_generation': 1,
          'key_generation': 1,
          'credential_generation': 1,
          'authority_epoch': 1,
          'revocation_epoch': 1,
          'key_ref': ref,
          'certificate_bytes': b(7),
          'state': 'active',
        };
        await db.customStatement(
          'INSERT INTO trust_remote_credentials (${row.keys.join(',')}) VALUES (${List.filled(row.length, '?').join(',')})',
          row.values.toList(),
        );
      }
      await auth.deleteAccount(userId: p.id, password: 'test-password');
      expect(
        (await db
            .customSelect(
              "SELECT * FROM trust_remote_credentials WHERE state='revoked'",
            )
            .get()),
        hasLength(2),
      );
      expect(backend.values[refs[0]], isNull);
      expect(backend.values[refs[1]], isNull);
      expect(backend.values[refs[2]], 'synthetic-secret');
      final q = await auth.register(
        username: p.username,
        email: p.email,
        password: 'test-password',
      );
      expect(q.id, isNot(p.id));
      expect(
        await db
            .customSelect(
              'SELECT * FROM trust_remote_credentials WHERE approver_local_user_id=?',
              variables: [Variable.withString(q.id)],
            )
            .get(),
        isEmpty,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_owners').get(),
        isEmpty,
      );
    },
  );
  for (final time in [999, 60999, 61000, 61001]) {
    test('wall boundary $time has no expiry grace', () async {
      final f = await _Fixture.create(db, backend, wall: time);
      expect(
        (await f.kernel._consume(f.attempt, f.grant)).status,
        time == 60999 ? TrustGrantStatus.consumed : TrustGrantStatus.expired,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        hasLength(time == 60999 ? 1 : 0),
      );
    });
  }
  for (final index in [
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    15,
    16,
    17,
    18,
    19,
    20,
  ]) {
    test(
      'valid signature wrong grant field $index rejects with zero writes',
      () async {
        final f = await _Fixture.create(db, backend);
        final fields = TrustSignatureProfile.payload(f.grant, kind: 3).toList();
        fields[index] = fields[index] is int
            ? (fields[index] as int) + 1
            : b(90);
        final changed = await signed(fields, f.approver);
        expect(
          (await f.kernel._consume(f.attempt, changed)).status,
          isNot(TrustGrantStatus.consumed),
        );
        expect(
          await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
          isEmpty,
        );
        expect(
          (await db
                  .customSelect('SELECT state FROM trust_login_challenges')
                  .getSingle())
              .data['state'],
          'pending',
        );
      },
    );
  }
  for (final failure in [
    'missing-anchor',
    'prepared-anchor',
    'lost-root',
    'mismatched-root',
    'wrong-install',
    'rollback',
  ]) {
    test('$failure failclosed without key recreation', () async {
      final f = await _Fixture.create(db, backend);
      final anchor = f.kernel._anchorKey(b(1), b(5));
      switch (failure) {
        case 'missing-anchor':
          backend.values.remove(anchor);
        case 'prepared-anchor':
          backend.values[anchor] = 'prepared';
        case 'lost-root':
          backend.values.removeWhere((k, v) => k.contains('/root/'));
        case 'mismatched-root':
          backend.values.updateAll(
            (k, v) => k.contains('/root/') ? base64Url.encode(b(0)) : v,
          );
        case 'wrong-install':
          await db.customStatement('UPDATE trust_owners SET install_id=?', [
            b(99),
          ]);
        case 'rollback':
          await db.customStatement(
            'UPDATE trust_owners SET revocation_epoch=2',
          );
      }
      final before = Map.of(backend.values);
      expect(
        (await f.kernel._consume(f.attempt, f.grant)).status,
        TrustGrantStatus.secureStateUnknown,
      );
      expect(backend.values, before);
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        isEmpty,
      );
    });
  }
  test(
    'actual SQLite COMMIT rejection rolls receipt back and leaves prepared deny',
    () async {
      await db.close();
      final raw = sqlite.sqlite3.openInMemory();
      db = AppDatabase.test(NativeDatabase.opened(raw));
      final f = await _Fixture.create(db, backend);
      var commits = 0;
      raw.commitFilter = () {
        commits++;
        return false;
      };
      final result = await f.kernel._consume(f.attempt, f.grant);
      raw.commitFilter = null;
      expect(commits, 1);
      expect(result.status, TrustGrantStatus.storageFailure);
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        isEmpty,
      );
      expect(
        (await db
                .customSelect('SELECT state FROM trust_login_challenges')
                .getSingle())
            .data['state'],
        'pending',
      );
      expect(
        backend.values[f.kernel._anchorKey(b(1), b(5))],
        contains('prepared'),
      );
    },
  );
  test('late receipt SQL failure rolls challenge and journal back', () async {
    final f = await _Fixture.create(db, backend);
    await db.customStatement(
      "CREATE TRIGGER reject_receipt BEFORE INSERT ON trust_grant_receipts BEGIN SELECT RAISE(ABORT,'test receipt failure'); END",
    );
    expect(
      (await f.kernel._consume(f.attempt, f.grant)).status,
      TrustGrantStatus.storageFailure,
    );
    expect(
      await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
      isEmpty,
    );
    expect(
      await db.customSelect('SELECT * FROM trust_mutations').get(),
      isEmpty,
    );
    expect(
      (await db
              .customSelect('SELECT state FROM trust_login_challenges')
              .getSingle())
          .data['state'],
      'pending',
    );
  });
  test(
    'provider reconstruction kills grant source but leaves independent password login working',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      final rebuilt = SessionManager(db);
      expect(await rebuilt.getCurrentUserId(), isNull);
      await rebuilt.login('target-account', 'test-password');
      expect(
        rebuilt.authenticationSource,
        SessionAuthenticationSource.password,
      );
      expect(await rebuilt.getCurrentUserId(), f.userId);
    },
  );
  test('password source survives issuer revocation', () async {
    final manager = SessionManager(db);
    final f = await _Fixture.create(db, backend);
    manager._trust = f.kernel;
    await manager.login('target-account', 'test-password');
    expect(
      await manager.revokeTrustApprover(
        deviceId: b(4),
        password: 'test-password',
      ),
      isTrue,
    );
    expect(await manager.getCurrentUserId(), f.userId);
    expect(manager.authenticationSource, SessionAuthenticationSource.password);
  });
  test(
    'owner composite foreign keys reject device borrowed from another owner',
    () async {
      final f = await _Fixture.create(db, backend);
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES ('B',1,'active',NULL)",
      );
      await db.customStatement(
        "INSERT INTO trust_owners SELECT ?, 'B', ?,root_public_key,target_device_id,1,1,1,state_digest,'pending',install_id,root_key_ref,target_key_ref FROM trust_owners WHERE owner_id=?",
        [b(80), b(81), b(1)],
      );
      await expectLater(
        db.customStatement(
          "INSERT INTO trust_login_challenges SELECT ?,challenge_id,approver_device_id,nonce,request_bytes,request_digest,1,1,1,boot_id,attempt_fence,channel_binding,issued_at,expires_at,'pending' FROM trust_login_challenges WHERE owner_id=?",
          [b(80), b(1)],
        ),
        throwsA(isA<sqlite.SqliteException>()),
      );
      expect(
        (await db.customSelect('SELECT * FROM trust_login_challenges').get()),
        hasLength(1),
      );
      expect(
        (await f.kernel._consume(f.attempt, f.grant)).status,
        TrustGrantStatus.consumed,
      );
    },
  );
  test(
    'confirmed registration publishes registration source, not password or grant',
    () async {
      final manager = SessionManager(db);
      final user = await manager.register(
        username: 'confirmed-source',
        email: 'source@example.test',
        password: 'test-password',
        confirmRecovery: (_) async => true,
      );
      expect(await manager.getCurrentUserId(), user.id);
      expect(
        manager.authenticationSource,
        SessionAuthenticationSource.registration,
      );
    },
  );
  test(
    '8 simultaneous application submissions publish exactly one lease',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      final results = await Future.wait(
        List.generate(
          8,
          (_) => manager.acceptTrustLoginGrant(
            attempt: f.attempt,
            coseSign1: f.grant,
          ),
        ),
      );
      expect(
        results.where((r) => r == TrustGrantStatus.published),
        hasLength(1),
      );
      expect(
        results.where((r) => r == TrustGrantStatus.alreadyConsumed),
        hasLength(7),
      );
      expect(await manager.getCurrentUserId(), f.userId);
    },
  );
  test(
    'consumed challenge rejects a different valid signed grant ID',
    () async {
      final f = await _Fixture.create(db, backend);
      expect(
        (await f.kernel._consume(f.attempt, f.grant)).status,
        TrustGrantStatus.consumed,
      );
      final fields = TrustSignatureProfile.payload(f.grant, kind: 3).toList();
      fields[14] = b(88);
      expect(
        (await f.kernel._consume(
          f.attempt,
          await signed(fields, f.approver),
        )).status,
        TrustGrantStatus.conflict,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        hasLength(1),
      );
    },
  );
  for (final mode in [
    'prepared-throw',
    'prepared-ignore',
    'committed-throw',
    'committed-ignore',
    'read-throw',
  ]) {
    test(
      'secure $mode no lease; durable receipt never refunded; persistent-only reload reconciles',
      () async {
        final controlled = _ControlledSecrets();
        backend = controlled;
        SecureStorageService.setBackendForTesting(backend);
        final manager = SessionManager(db);
        final f = await _Fixture.create(db, backend);
        manager._trust = f.kernel;
        controlled.mode = mode;
        expect(
          await manager.acceptTrustLoginGrant(
            attempt: f.attempt,
            coseSign1: f.grant,
          ),
          TrustGrantStatus.storageFailure,
        );
        expect(await manager.getCurrentUserId(), isNull);
        final receipts = await db
            .customSelect('SELECT * FROM trust_grant_receipts')
            .get();
        expect(receipts, hasLength(mode.startsWith('committed') ? 1 : 0));
        final persisted = Map<String, String>.of(controlled.values);
        final fresh = MockSecureStorageBackend()..values.addAll(persisted);
        SecureStorageService.setBackendForTesting(fresh);
        _TrustKernel._unsafeOwners.clear();
        final next = _TrustKernel(
          db,
          installationMarker: b(5),
          clock: CommitAdmissionClock.mutable(
            wallMilliseconds: 1001,
            monotonicMilliseconds: 1001,
          ),
          bootId: b(11),
        );
        final attempt = PendingTrustLogin._(
          next,
          b(1),
          b(9),
          b(11),
          b(12),
          b(13),
          SessionNotificationAction.generationChanges.value,
          61000,
          1000,
        );
        final status = (await next._consume(attempt, f.grant)).status;
        if (mode == 'prepared-throw' ||
            mode == 'prepared-ignore' ||
            mode == 'read-throw') {
          // No durable mutation exists: previous complete state can be reused in
          // a simulated same-boot reload; this is not durable new revocation.
          expect(status, TrustGrantStatus.consumed);
        } else {
          expect(status, TrustGrantStatus.secureStateUnknown);
        }
      },
    );
  }
  for (final mono in [999, 60999, 61000, 61001]) {
    test(
      'monotonic boundary $mono enforced independently of valid wall clock',
      () async {
        final f = await _Fixture.create(db, backend, mono: mono);
        expect(
          (await f.kernel._consume(f.attempt, f.grant)).status,
          mono == 60999 ? TrustGrantStatus.consumed : TrustGrantStatus.expired,
        );
      },
    );
  }
  test('real new boot cannot consume persisted pending challenge', () async {
    final f = await _Fixture.create(db, backend);
    final next = _TrustKernel(
      db,
      installationMarker: b(5),
      clock: CommitAdmissionClock.mutable(
        wallMilliseconds: 1001,
        monotonicMilliseconds: 1001,
      ),
      bootId: b(99),
    );
    final oldBootAttempt = PendingTrustLogin._(
      next,
      b(1),
      b(9),
      b(11),
      b(12),
      b(13),
      SessionNotificationAction.generationChanges.value,
      61000,
      1000,
    );
    expect(
      (await next._consume(oldBootAttempt, f.grant)).status,
      TrustGrantStatus.staleAttempt,
    );
    final freshBootAttempt = PendingTrustLogin._(
      next,
      b(1),
      b(9),
      b(99),
      b(12),
      b(13),
      SessionNotificationAction.generationChanges.value,
      61000,
      1000,
    );
    expect(
      (await next._consume(freshBootAttempt, f.grant)).status,
      TrustGrantStatus.wrongScope,
    );
  });
  test(
    'root key cannot sign approver grant despite valid cryptographic signature',
    () async {
      final f = await _Fixture.create(db, backend);
      final root = await Ed25519().newKeyPairFromSeed(b(101));
      expect(
        (await f.kernel._consume(
          f.attempt,
          await signed(TrustSignatureProfile.payload(f.grant, kind: 3), root),
        )).status,
        TrustGrantStatus.invalidSignature,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        isEmpty,
      );
    },
  );
  test(
    'revocation storage failure cannot retain grant source lease or claim success',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      backend.writeError = StateError('all writes unavailable');
      expect(
        await manager.revokeTrustApprover(
          deviceId: b(4),
          password: 'test-password',
        ),
        isFalse,
      );
      expect(await manager.getCurrentUserId(), isNull);
      expect(
        await db.customSelect('SELECT * FROM trust_tombstones').get(),
        isEmpty,
      );
    },
  );
  test(
    'expiry after durable consumption prevents late publication but never refunds receipt',
    () async {
      final now = CommitAdmissionClock.mutable(
        wallMilliseconds: 1001,
        monotonicMilliseconds: 1001,
      );
      final controlled = _ControlledSecrets();
      backend = controlled;
      SecureStorageService.setBackendForTesting(backend);
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend, clock: now);
      manager._trust = f.kernel;
      controlled.afterWrite = (key, value) async {
        if (value.contains('committed')) now.wallMilliseconds = 61000;
      };
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        isNot(TrustGrantStatus.published),
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        hasLength(1),
      );
      expect(await manager.getCurrentUserId(), isNull);
    },
  );
  test(
    'expiry reached during prepared readback cannot consume a pending challenge',
    () async {
      final now = CommitAdmissionClock.mutable(
        wallMilliseconds: 1001,
        monotonicMilliseconds: 1001,
      );
      final controlled = _ControlledSecrets();
      backend = controlled;
      SecureStorageService.setBackendForTesting(backend);
      final f = await _Fixture.create(db, backend, clock: now);
      controlled.afterWrite = (key, value) async {
        if (value.contains('prepared')) now.wallMilliseconds = 61000;
      };
      expect(
        (await f.kernel._consume(f.attempt, f.grant)).status,
        TrustGrantStatus.expired,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        isEmpty,
      );
      expect(
        (await db
                .customSelect('SELECT state FROM trust_login_challenges')
                .getSingle())
            .data['state'],
        'pending',
      );
    },
  );
  test(
    'revocation admitted after DB commit before anchor readback prevents late lease and commits tombstone',
    () async {
      final controlled = _ControlledSecrets();
      backend = controlled;
      SecureStorageService.setBackendForTesting(backend);
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      Future<bool>? revocation;
      var triggered = false;
      controlled.afterWrite = (key, value) async {
        if (!triggered &&
            key.endsWith('/anchor/1') &&
            value.contains('committed')) {
          triggered = true;
          final user = (await db.getUserById(f.userId))!;
          final cap = _LocalTrustReauth(
            user.id,
            user.passwordHash,
            SessionNotificationAction.generationChanges.value,
            TrustLifecycle.accountGeneration(user.id),
            TrustLifecycle.restoreGeneration,
            31000,
          );
          revocation = f.kernel._revoke(b(1), b(4), cap);
        }
      };
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        isNot(TrustGrantStatus.published),
      );
      expect(triggered, isTrue);
      expect(await revocation!, isTrue);
      expect(await manager.getCurrentUserId(), isNull);
      expect(
        await db.customSelect('SELECT * FROM trust_tombstones').get(),
        hasLength(1),
      );
    },
  );
}

class _ControlledSecrets extends MockSecureStorageBackend {
  Future<void> Function(String, String)? afterWrite;
  String? mode;
  @override
  Future<String?> read(String key) async {
    if (mode == 'read-throw' && key.endsWith('/anchor/1')) {
      throw StateError('synthetic read failure');
    }
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    final phase = value.contains('prepared')
        ? 'prepared'
        : value.contains('committed')
        ? 'committed'
        : '';
    if (mode == '$phase-throw') {
      throw StateError('synthetic secure write failure');
    }
    if (mode == '$phase-ignore') return;
    await super.write(key, value);
    await afterWrite?.call(key, value);
  }
}

class _Fixture {
  _Fixture(
    this.kernel,
    this.attempt,
    this.grant,
    this.approver,
    this.challenge,
    this.userId,
  );
  final _TrustKernel kernel;
  final PendingTrustLogin attempt;
  Uint8List grant;
  final SimpleKeyPair approver;
  final List<Object> challenge;
  final String userId;
  static Future<_Fixture> create(
    AppDatabase db,
    MockSecureStorageBackend backend, {
    int? wall,
    int? mono,
    CommitAdmissionClock? clock,
  }) async {
    final ed = Ed25519();
    final root = await ed.newKeyPairFromSeed(b(101));
    final target = await ed.newKeyPairFromSeed(b(102));
    final approver = await ed.newKeyPairFromSeed(b(103));
    final rootPub = Uint8List.fromList((await root.extractPublicKey()).bytes),
        targetPub = Uint8List.fromList((await target.extractPublicKey()).bytes),
        approverPub = Uint8List.fromList(
          (await approver.extractPublicKey()).bytes,
        );
    final user = await AuthService(db).register(
      username: 'target-account',
      email: 'target@example.test',
      password: 'test-password',
    );
    final rootRef = 'trust:v2/${hex(b(5))}/owner/${hex(b(1))}/root/1';
    final targetRef = 'trust:v2/${hex(b(5))}/owner/${hex(b(1))}/target/1';
    backend.values[rootRef] = base64Url.encode(b(101));
    backend.values[targetRef] = base64Url.encode(b(102));
    final targetCert = await signed([
      2,
      1,
      b(1),
      b(2),
      1,
      b(3),
      b(3),
      b(3),
      1,
      1,
      1,
      targetPub,
      1,
      b(41),
      [1],
      Uint8List(0),
      b(42),
    ], root);
    final approverCert = await signed([
      2,
      1,
      b(1),
      b(2),
      1,
      b(3),
      b(3),
      b(4),
      2,
      1,
      1,
      approverPub,
      1,
      b(43),
      [2],
      b(44),
      b(42),
    ], root);
    final challenge = <Object>[
      2,
      2,
      b(1),
      b(2),
      1,
      1,
      b(3),
      1,
      b(4),
      1,
      b(9),
      b(10),
      1000,
      61000,
      b(11),
      b(12),
      b(13),
      2,
    ];
    final request = await signed(challenge, target);
    final requestDigest = Uint8List.fromList(
      (await Sha256().hash(request)).bytes,
    );
    await db.customStatement(
      "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
      [user.id],
    );
    await db.customStatement(
      "INSERT INTO trust_owners VALUES (?,?,?,?,?,1,1,1,?,'active',?,?,?)",
      [b(1), user.id, b(2), rootPub, b(3), b(0), b(5), rootRef, targetRef],
    );
    for (final d in [
      [b(3), 1, targetPub, targetCert],
      [b(4), 2, approverPub, approverCert],
    ]) {
      await db.customStatement(
        "INSERT INTO trust_devices VALUES (?,?,?,1,1,?,?,?,'active')",
        [
          b(1),
          d[0],
          d[1],
          d[2],
          d[3],
          Uint8List.fromList((await Sha256().hash(d[3] as Uint8List)).bytes),
        ],
      );
    }
    await db.customStatement(
      "INSERT INTO trust_login_challenges VALUES (?,?,?,?,?,?,1,1,1,?,?,?,?,?,'pending')",
      [
        b(1),
        b(9),
        b(4),
        b(10),
        request,
        requestDigest,
        b(11),
        b(12),
        b(13),
        1000,
        61000,
      ],
    );
    final kernel = _TrustKernel(
      db,
      installationMarker: b(5),
      clock:
          clock ??
          CommitAdmissionClock.mutable(
            wallMilliseconds: wall ?? 1001,
            monotonicMilliseconds: mono ?? 1001,
          ),
      bootId: b(11),
    );
    final snapshot = await kernel._snapshot(b(1));
    final digest = await snapshot.digest();
    await db.customStatement('UPDATE trust_owners SET state_digest=?', [
      digest,
    ]);
    backend.values[kernel._anchorKey(b(1), b(5))] = kernel._anchor(
      b(1),
      b(5),
      1,
      digest,
    );
    final attempt = PendingTrustLogin._(
      kernel,
      b(1),
      b(9),
      b(11),
      b(12),
      b(13),
      SessionNotificationAction.generationChanges.value,
      61000,
      1000,
    );
    final grant = await signed([
      2,
      3,
      b(1),
      b(2),
      1,
      1,
      b(3),
      b(4),
      1,
      1,
      1,
      b(9),
      b(10),
      requestDigest,
      b(15),
      1000,
      61000,
      b(11),
      b(12),
      b(13),
      2,
    ], approver);
    return _Fixture(kernel, attempt, grant, approver, challenge, user.id);
  }
}

Future<Uint8List> signed(List<Object> fields, SimpleKeyPair key) async {
  final payload = TrustSignatureProfile.encode(fields),
      protected = Uint8List.fromList([0xa1, 1, 0x32]);
  final signature = await Ed25519().sign(
    TrustSignatureProfile.encode([
      'Signature1',
      protected,
      Uint8List.fromList(utf8.encode('OmniPass.Trust.v2')),
      payload,
    ]),
    keyPair: key,
  );
  return TrustSignatureProfile.encode([
    protected,
    <Object, Object>{},
    payload,
    Uint8List.fromList(signature.bytes),
  ]);
}

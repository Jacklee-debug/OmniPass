import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:drift/drift.dart';
import '../database/app_database.dart';
import '../core/security/secure_storage_service.dart';

/// Denial-only account/restore boundary; never creates identity, keys or leases.
/// Generations advance synchronously, before waiting for either store.
abstract final class TrustLifecycle {
  static final denialChanges = ValueNotifier<int>(0);
  static final restoreEpoch = CommitAdmissionEpoch();
  static int get restoreGeneration => restoreEpoch.value;
  static final _accountEpochs = <String, CommitAdmissionEpoch>{};
  static CommitAdmissionEpoch accountEpoch(String id) =>
      _accountEpochs.putIfAbsent(id, CommitAdmissionEpoch.new);
  static int accountGeneration(String id) => accountEpoch(id).value;
  static String accountDenyKey(String id) =>
      'trust:v2/account/${base64Url.encode(utf8.encode(id))}/deny';
  static const restoreDenyKey = 'trust:v2/restore/deny';
  static String _mutation() => base64Url.encode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  static Future<void> beginRestore() {
    restoreEpoch.invalidate();
    denialChanges.value++;
    return SecureStorageService.writeStrict(
      restoreDenyKey,
      jsonEncode([2, 'prepared', _mutation()]),
    );
  }

  static Future<void> completeRestore() => SecureStorageService.writeStrict(
    restoreDenyKey,
    jsonEncode([2, 'committedDisabled', _mutation()]),
  );
  static Future<void> disableRestoredDatabase(
    AppDatabase db,
  ) => db.transaction(() async {
    await db.customStatement(
      "UPDATE trust_account_fences SET status='suspended',auth_generation=auth_generation+1 WHERE status='active'",
    );
    await db.customStatement(
      "UPDATE trust_owners SET status='suspended',revocation_epoch=revocation_epoch+1 WHERE status IN ('active','pending')",
    );
    await db.customStatement(
      "UPDATE trust_remote_credentials SET state='suspended',credential_generation=credential_generation+1 WHERE state IN ('active','pending')",
    );
    await db.customStatement(
      "UPDATE trust_login_challenges SET state='cancelled' WHERE state='pending'",
    );
  });

  static Future<void> suspendAccount(
    AppDatabase db,
    String id, {
    required String reason,
  }) {
    accountEpoch(id).invalidate();
    denialChanges.value++;
    return _suspend(db, id, reason);
  }

  static Future<void> _suspend(AppDatabase db, String id, String reason) async {
    final exists = await db
        .customSelect(
          'SELECT local_user_id FROM trust_account_fences WHERE local_user_id=?',
          variables: [Variable.withString(id)],
        )
        .get();
    // Legacy local-only accounts have no v2 material. Do not create trust on
    // password change/reset or alter their independent cold-start contract.
    if (exists.isEmpty) return;
    await SecureStorageService.writeStrict(accountDenyKey(id), _mutation());
    await db.transaction(() async {
      final deleting = reason == 'account';
      await db.customStatement(
        'UPDATE trust_account_fences SET auth_generation=auth_generation+1,status=? WHERE local_user_id=?',
        [deleting ? 'deleting' : 'suspended', id],
      );
      await db.customStatement(
        "UPDATE trust_owners SET status=?,revocation_epoch=revocation_epoch+1 WHERE local_user_id=? AND status!='retired'",
        [deleting ? 'retired' : 'suspended', id],
      );
      await db.customStatement(
        "UPDATE trust_remote_credentials SET state=?,credential_generation=credential_generation+1 WHERE approver_local_user_id=? AND state!='revoked'",
        [deleting ? 'revoked' : 'suspended', id],
      );
      await db.customStatement(
        "UPDATE trust_login_challenges SET state='cancelled' WHERE owner_id IN (SELECT owner_id FROM trust_owners WHERE local_user_id=?) AND state='pending'",
        [id],
      );
      if (deleting) {
        await db.customStatement(
          "INSERT OR IGNORE INTO trust_tombstones SELECT 1,d.owner_id,d.device_id,d.device_generation,o.authority_epoch,o.revocation_epoch,'account','' FROM trust_devices d JOIN trust_owners o ON o.owner_id=d.owner_id WHERE o.local_user_id=?",
          [id],
        );
        await db.customStatement(
          "UPDATE trust_devices SET state='revoked' WHERE owner_id IN (SELECT owner_id FROM trust_owners WHERE local_user_id=?)",
          [id],
        );
        await db.customStatement(
          "INSERT OR IGNORE INTO trust_tombstones SELECT 2,owner_id,approver_device_id,device_generation,authority_epoch,revocation_epoch,'account',approver_local_user_id FROM trust_remote_credentials WHERE approver_local_user_id=?",
          [id],
        );
      }
    });
  }

  static Future<void> finishAccountDeletion(AppDatabase db, String id) async {
    String hex(List<int> b) =>
        b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    final owners = await db
        .customSelect(
          'SELECT * FROM trust_owners WHERE local_user_id=?',
          variables: [Variable.withString(id)],
        )
        .get();
    final refs = <String>{};
    for (final row in owners) {
      final d = row.data;
      for (final purpose in ['root', 'target']) {
        final ref = d['${purpose}_key_ref'] as String;
        final prefix =
            'trust:v2/${hex(d['install_id'] as List<int>)}/owner/${hex(d['owner_id'] as List<int>)}/$purpose/';
        if (!ref.startsWith(prefix) ||
            !RegExp(
              r'^[1-9][0-9]{0,15}$',
            ).hasMatch(ref.substring(prefix.length))) {
          throw StateError('unsafe trust key reference; deletion pending');
        }
        refs.add(ref);
      }
    }
    final remote = await db
        .customSelect(
          'SELECT * FROM trust_remote_credentials WHERE approver_local_user_id=?',
          variables: [Variable.withString(id)],
        )
        .get();
    for (final row in remote) {
      final d = row.data, ref = row.data['key_ref'] as String;
      final scope =
          '${base64Url.encode(utf8.encode(id))}.${hex(d['owner_id'] as List<int>)}.${hex(d['approver_device_id'] as List<int>)}';
      final pattern = RegExp(
        '^trust:v2/[0-9a-f]{64}/remote/${RegExp.escape(scope)}/approver/[1-9][0-9]{0,15}\$',
      );
      if (!pattern.hasMatch(ref)) {
        throw StateError('unsafe remote key reference; deletion pending');
      }
      refs.add(ref);
    }
    for (final ref in refs) {
      await SecureStorageService.deleteStrict(ref);
    }
    await db.customStatement(
      "UPDATE trust_account_fences SET status='deleted' WHERE local_user_id=?",
      [id],
    );
  }
}

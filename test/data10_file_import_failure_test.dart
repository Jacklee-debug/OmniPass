import 'dart:convert';
import 'support/historical_transfer_fixture.dart';
import 'dart:io';
import 'dart:math';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'support/temp_workspace.dart';
import 'remediation_transfer_session_test.dart' show snapshot;

class _CommitFault extends QueryInterceptor {
  bool loseAck = false;
  void Function()? before;
  int sent = 0;
  @override
  Future<void> commitTransaction(TransactionExecutor e) async {
    final hook = before;
    before = null;
    hook?.call();
    await e.send();
    sent++;
    if (loseAck) {
      loseAck = false;
      throw StateError('synthetic acknowledgement loss after actual send');
    }
  }
}

// Caller-owned synthetic staging port; real deletion and epoch still execute.
class _CleanupDirectory implements Directory {
  _CleanupDirectory(this.inner, this.afterDelete);
  final Directory inner;
  final void Function() afterDelete;
  @override
  String get path => inner.path;
  @override
  Future<FileStat> stat() => inner.stat();
  @override
  Future<Directory> createTemp([String? prefix]) async =>
      _CleanupDirectory(await inner.createTemp(prefix), afterDelete);
  @override
  Future<Directory> delete({bool recursive = false}) async {
    await inner.delete(recursive: recursive);
    afterDelete();
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Stream<List<int>> chunks(String text, {int size = 17}) async* {
  final bytes = utf8.encode(text);
  for (var i = 0; i < bytes.length; i += size) {
    yield bytes.sublist(i, min(i + size, bytes.length));
  }
}

Future<String> document(AppDatabase db) async {
  final s = AssetService(db, currentUserId: () async => 'source');
  final id = await s.createPointsAsset(
    platformId: 1,
    name: 'Unicode📦\\"\n',
    initialPoints: 12,
  );
  await s.addItem(assetId: id, itemType: 'points', unit: '分', name: '子', current: 5);
  return s.exportToJson();
}

Future<Directory> root() async {
  final dir = await createTestDirectory('data10-file-fault-');
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final bad in [
    'bad-final-reference',
    'truncated',
    'trailing',
    'duplicate-envelope',
    'duplicate-table',
    'unknown-table',
    'bad-utf8',
    'cancelled-stream',
  ]) {
    test(
      'DATA10 file $bad rejects before target writes and cleans stage',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        var text = await document(db);
        if (bad == 'bad-final-reference') {
          final doc = jsonDecode(text);
          doc['tables']['asset_items'][0]['asset_id'] = 999999;
          text = jsonEncode(doc);
        }
        if (bad == 'truncated') text = text.substring(0, text.length - 1);
        if (bad == 'trailing') text = '$text true';
        if (bad == 'duplicate-envelope') {
          text = text.replaceFirst('{', '{"format":"omnipass-assets",');
        }
        if (bad == 'duplicate-table') {
          text = text.replaceFirst('"tables":{', '"tables":{"asset_base":[],');
        }
        if (bad == 'unknown-table') {
          text = text.replaceFirst('"tables":{', '"tables":{"users":[],');
        }
        final before = await snapshot(db), dir = await root();
        final service = AssetService(db, currentUserId: () async => 'target');
        Stream<List<int>> input() async* {
          yield* chunks(text, size: 1);
          if (bad == 'bad-utf8') yield [0xc3];
          if (bad == 'cancelled-stream') {
            throw const FileSystemException('synthetic source cancellation');
          }
        }

        await expectLater(
          service.importFromJsonStream(input(), stagingRoot: dir),
          throwsA(isNot(isA<AssetFileTransferNeedsCheck>())),
        );
        expect(await snapshot(db), before);
        expect(await dir.list().toList(), isEmpty);
      },
    );
  }
  test('DATA10 file schema15 remains readable after receipt upgrade', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final doc = jsonDecode(await document(db));
    useHistoricalTransferSchema(doc, 15);
    final dir = await root();
    final service = AssetService(db, currentUserId: () async => 'target');
    expect(
      (await service.importFromJsonStream(
        chunks(jsonEncode(doc)),
        stagingRoot: dir,
      )).assetCount,
      1,
    );
  });
  test(
    'DATA10 file late receipt INSERT failure rolls back all tables and sequences then retry',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final text = await document(db), dir = await root();
      final service = AssetService(db, currentUserId: () async => 'target');
      await db.customStatement(
        "CREATE TRIGGER data10_late BEFORE INSERT ON asset_transfer_receipts BEGIN SELECT RAISE(ABORT,'synthetic late receipt failure'); END",
      );
      final before = await snapshot(db);
      await expectLater(
        service.importFromJsonStream(chunks(text), stagingRoot: dir),
        throwsA(isA<AssetFileTransferNeedsCheck>()),
      );
      expect(await snapshot(db), before);
      expect(await dir.list().toList(), isEmpty);
      await db.customStatement('DROP TRIGGER data10_late');
      expect(
        (await service.importFromJsonStream(
          chunks(text),
          stagingRoot: dir,
        )).assetCount,
        1,
      );
    },
  );
  test(
    'DATA10 file real native COMMIT veto restores all tables and sequences',
    () async {
      final raw = sqlite.sqlite3.openInMemory();
      final db = AppDatabase.test(NativeDatabase.opened(raw));
      addTearDown(() async {
        raw.commitFilter = null;
        await db.close();
      });
      final text = await document(db), dir = await root();
      final before = await snapshot(db);
      var vetoes = 0;
      raw.commitFilter = () {
        vetoes++;
        return false;
      };
      final service = AssetService(db, currentUserId: () async => 'target');
      await expectLater(
        service.importFromJsonStream(chunks(text), stagingRoot: dir),
        throwsA(isA<AssetFileTransferNeedsCheck>()),
      );
      raw.commitFilter = null;
      expect(vetoes, 1);
      expect(await snapshot(db), before);
      expect(await dir.list().toList(), isEmpty);
      expect(
        (await service.importFromJsonStream(
          chunks(text),
          stagingRoot: dir,
        )).assetCount,
        1,
      );
    },
  );
  for (final phase in ['stream', 'commit']) {
    test(
      'DATA10 file same-owner epoch revoked at $phase does not rebaseline',
      () async {
        final fault = _CommitFault();
        final db = AppDatabase.test(
          NativeDatabase.memory().interceptWith(fault),
        );
        addTearDown(db.close);
        final text = await document(db), dir = await root();
        final before = await snapshot(db);
        final service = AssetService(db, currentUserId: () async => 'target');
        if (phase == 'commit') {
          fault.before = () {
            SessionManager(db);
          };
        }
        Stream<List<int>> input() async* {
          yield* chunks(text);
          if (phase == 'stream') {
            SessionManager(db); // same resolver owner, new epoch
          }
        }

        await expectLater(
          service.importFromJsonStream(input(), stagingRoot: dir),
          throwsA(anything),
        );
        expect(await snapshot(db), before);
        expect(await dir.list().toList(), isEmpty);
      },
    );
  }
  test(
    'DATA10 ack loss checks exact durable operation read-only without replay',
    () async {
      final fault = _CommitFault();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(fault));
      addTearDown(db.close);
      final text = await document(db), dir = await root();
      final service = AssetService(db, currentUserId: () async => 'target');
      fault.loseAck = true;
      Object? error;
      try {
        await service.importFromJsonStream(chunks(text), stagingRoot: dir);
      } catch (e) {
        error = e;
      }
      expect(error, isA<AssetFileTransferNeedsCheck>());
      final operation = (error as AssetFileTransferNeedsCheck).operationId;
      final committed = await snapshot(db), sent = fault.sent;
      expect(
        (await db
                .customSelect("SELECT * FROM asset_base WHERE user_id='target'")
                .get())
            .length,
        1,
      );
      expect(
        await service.checkFileTransfer(operation),
        AssetFileTransferCheck.committed,
      );
      expect(
        await service.checkFileTransfer('0' * 48),
        AssetFileTransferCheck.notFoundNeedsCheck,
      );
      expect(await snapshot(db), committed);
      expect(fault.sent, sent);
      expect(await dir.list().toList(), isEmpty);
    },
  );
  test(
    'DATA10 stage contains ciphertext while streaming and is removed after return',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final text = await document(db), dir = await root();
      var observed = false;
      Stream<List<int>> input() async* {
        yield utf8.encode(text.substring(0, text.length - 1));
        final op = (await dir.list().toList()).single as Directory;
        final stage = File('${op.path}/stage.db');
        final head = await stage.openRead(0, 16).first;
        expect(latin1.decode(head), isNot('SQLite format 3\u0000'));
        expect(
          (await op.list().toList())
              .map((f) => f.path.split('/').last)
              .toList(),
          ['stage.db'],
        );
        observed = true;
        yield utf8.encode(text.substring(text.length - 1));
      }

      final service = AssetService(db, currentUserId: () async => 'target');
      await service.importFromJsonStream(input(), stagingRoot: dir);
      expect(observed, isTrue);
      expect(await dir.list().toList(), isEmpty);
    },
  );
  test(
    'DATA10 revocation during final cleanup retains exact-operation needs-check',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final text = await document(db), dir = await root();
      final service = AssetService(db, currentUserId: () async => 'target');
      final wrapped = _CleanupDirectory(dir, () {
        SessionManager(db);
      });
      Object? error;
      try {
        await service.importFromJsonStream(chunks(text), stagingRoot: wrapped);
      } catch (e) {
        error = e;
      }
      expect(error, isA<AssetFileTransferNeedsCheck>());
      expect(await dir.list().toList(), isEmpty);
      expect(
        await service.checkFileTransfer(
          (error as AssetFileTransferNeedsCheck).operationId,
        ),
        AssetFileTransferCheck.committed,
      );
    },
  );
  for (final schema in [12, 13, 14, 15]) {
    for (final version in [1, 2]) {
      test(
        'DATA10 file readonly compatibility v$version schema$schema',
        () async {
          final db = AppDatabase.test(NativeDatabase.memory());
          addTearDown(db.close);
          final doc = jsonDecode(await document(db));
          useHistoricalTransferSchema(doc, schema);
          doc['version'] = version;
          final dir = await root();
          final service = AssetService(db, currentUserId: () async => 'target');
          expect(
            (await service.importFromJsonStream(
              chunks(jsonEncode(doc), size: 1),
              stagingRoot: dir,
            )).assetCount,
            1,
          );
          expect(await dir.list().toList(), isEmpty);
        },
      );
    }
  }
  for (final corruption in ['digest', 'owner', 'raw-nested-budget']) {
    test(
      'DATA10 file v2 $corruption rejects original archive before rebinding',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        await document(db);
        final s = AssetService(db, currentUserId: () async => 'source');
        final parent =
            (await db
                    .customSelect(
                      "SELECT id FROM asset_base WHERE user_id='source'",
                    )
                    .getSingle())
                .read<int>('id');
        final item =
            (await db
                    .customSelect(
                      "SELECT id FROM asset_items WHERE user_id='source'",
                    )
                    .getSingle())
                .read<int>('id');
        final preview = (await s.previewPointsReconciliation(parent))!;
        await s.applyPointsReconciliation(
          PointsReconciliationPlan(
            operationId: 'synthetic-file-history',
            preview: preview,
            changes: [PointsReconciliationChange(itemId: item, current: 7)],
          ),
          confirmed: true,
        );
        final doc = jsonDecode(await s.exportToJson());
        final row = doc['tables']['points_reconciliation_operations'][0];
        if (corruption == 'digest') {
          final plan = jsonDecode(row['plan_json']);
          plan['digest'] = 'forged';
          row['plan_json'] = jsonEncode(plan);
        } else if (corruption == 'owner') {
          final evidence = jsonDecode(row['evidence_json']);
          evidence['owner'] = 'source';
          row['evidence_json'] = jsonEncode(evidence);
        } else {
          // Raw duplicate key is invisible after jsonDecode, but its depth must
          // still be checked on the original embedded text before canonicalizing.
          row['plan_json'] =
              '{"hidden":${'[' * 33}0${']' * 33},"hidden":0,${(row['plan_json'] as String).substring(1)}';
        }
        final before = await snapshot(db), dir = await root();
        final target = AssetService(db, currentUserId: () async => 'target');
        Object? rejected;
        try {
          await target.importFromJsonStream(
            chunks(jsonEncode(doc)),
            stagingRoot: dir,
          );
        } catch (e) {
          rejected = e;
        }
        expect(rejected, isA<FormatException>());
        expect(await snapshot(db), before);
        expect(await dir.list().toList(), isEmpty);
      },
    );
  }
  test(
    'DATA10 clearUserData removes only that owners internal receipts',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      for (final owner in ['A', 'B']) {
        await db.customStatement(
          'INSERT INTO asset_transfer_receipts(operation_id,user_id,source_version,source_schema,source_digest,counts_json) VALUES(?,?,2,15,?,?)',
          [owner, owner, '0' * 64, '{}'],
        );
      }
      await db.clearUserData('A');
      expect(
        (await db
                .customSelect(
                  'SELECT user_id FROM asset_transfer_receipts ORDER BY user_id',
                )
                .get())
            .map((r) => r.data['user_id'])
            .toList(),
        ['B'],
      );
    },
  );
}

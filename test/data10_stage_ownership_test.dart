import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';

import 'data10_file_import_failure_test.dart' show chunks, document;
import 'remediation_transfer_session_test.dart' show snapshot;
import 'support/temp_workspace.dart';

// Observe only the public filesystem seam. These counts do not prove native
// statement/connection close counts, and no production timing hook is added.
final class _Faults {
  Object? createError, statError, deleteError;
  Future<void> Function(Directory)? beforeStat;
  void Function()? afterStat;
  Completer<void>? deleteEntered, deleteRelease;
  int creates = 0, stats = 0, deletes = 0, deleted = 0;
}

final class _DirectoryPort implements Directory {
  _DirectoryPort(this.inner, this.faults);
  final Directory inner;
  final _Faults faults;

  @override
  String get path => inner.path;

  @override
  Future<Directory> createTemp([String? prefix]) async {
    faults.creates++;
    final error = faults.createError;
    if (error != null) throw error;
    return _DirectoryPort(await inner.createTemp(prefix), faults);
  }

  @override
  Future<FileStat> stat() async {
    faults.stats++;
    final error = faults.statError;
    if (error != null) throw error;
    await faults.beforeStat?.call(inner);
    final result = await inner.stat();
    faults.afterStat?.call();
    return result;
  }

  @override
  Future<Directory> delete({bool recursive = false}) async {
    faults.deletes++;
    final entered = faults.deleteEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final release = faults.deleteRelease;
    if (release != null) await release.future;
    final error = faults.deleteError;
    if (error != null) throw error;
    await inner.delete(recursive: recursive);
    faults.deleted++;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Fixture {
  _Fixture(this.db, this.service, this.dir, this.text);
  final AppDatabase db;
  final AssetService service;
  final Directory dir;
  final String text;

  static Future<_Fixture> open() async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final dir = await createTestDirectory('data10-ownership-');
    // Bypass the deliberately failing Directory port only in fixture teardown.
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final text = await document(db);
    return _Fixture(
      db,
      AssetService(db, currentUserId: () async => 'target'),
      dir,
      text,
    );
  }

  Future<String> committedOperation() async {
    final receipts = await db
        .customSelect(
          "SELECT operation_id FROM asset_transfer_receipts WHERE user_id='target'",
        )
        .get();
    expect(receipts, hasLength(1));
    final id = receipts.single.read<String>('operation_id');
    expect(id, matches(RegExp(r'^[0-9a-f]{48}$')));
    return id;
  }
}

final class _Outcome {
  _Outcome(this.result, this.error);
  final AssetFileTransferResult? result;
  final Object? error;

  static Future<_Outcome> capture(Future<AssetFileTransferResult> operation) =>
      operation.then<_Outcome>(
        (result) => _Outcome(result, null),
        onError: (Object error, StackTrace stack) => _Outcome(null, error),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('O1 createTemp rejection never transfers a cleanup handle', () async {
    final f = await _Fixture.open();
    final before = await snapshot(f.db);
    const failure = FileSystemException('synthetic create rejection');
    final faults = _Faults()..createError = failure;
    await expectLater(
      f.service.importFromJsonStream(
        chunks(f.text),
        stagingRoot: _DirectoryPort(f.dir, faults),
      ),
      throwsA(same(failure)),
    );
    expect([faults.creates, faults.stats, faults.deletes], [1, 0, 0]);
    expect(await snapshot(f.db), before);
    expect(await f.dir.list().toList(), isEmpty);
  });

  test('O1 rejects a 0755 stage before import and cleans it once', () async {
    final f = await _Fixture.open();
    final before = await snapshot(f.db);
    final faults = _Faults()
      ..beforeStat = (dir) async {
        // Only the newly created, empty test directory is made non-private.
        expect(dir.parent.path, f.dir.path);
        expect(await dir.list().toList(), isEmpty);
        final result = await Process.run('chmod', ['0755', dir.path]);
        expect(result.exitCode, 0);
        expect((await dir.stat()).mode & 0x1ff, 0x1ed);
      };
    await expectLater(
      f.service.importFromJsonStream(
        chunks(f.text),
        stagingRoot: _DirectoryPort(f.dir, faults),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Stage directory is not private',
        ),
      ),
    );
    expect(
      [faults.creates, faults.stats, faults.deletes, faults.deleted],
      [1, 1, 1, 1],
    );
    expect(await snapshot(f.db), before);
    expect(await f.dir.list().toList(), isEmpty);
  });

  test('O1 stat rejection cleans the directory in acquisition once', () async {
    final f = await _Fixture.open();
    final before = await snapshot(f.db);
    const failure = FileSystemException('synthetic stat rejection');
    final faults = _Faults()..statError = failure;
    await expectLater(
      f.service.importFromJsonStream(
        chunks(f.text),
        stagingRoot: _DirectoryPort(f.dir, faults),
      ),
      throwsA(same(failure)),
    );
    expect(
      [faults.creates, faults.stats, faults.deletes, faults.deleted],
      [1, 1, 1, 1],
    );
    expect(await snapshot(f.db), before);
    expect(await f.dir.list().toList(), isEmpty);
  });

  test(
    'O1 epoch revoked during open still closes the acquired stage',
    () async {
      final f = await _Fixture.open();
      final before = await snapshot(f.db);
      var revoked = 0;
      final faults = _Faults()
        ..afterStat = () {
          revoked++;
          SessionManager(f.db);
        };
      await expectLater(
        f.service.importFromJsonStream(
          chunks(f.text),
          stagingRoot: _DirectoryPort(f.dir, faults),
        ),
        throwsA(isA<StateError>()),
      );
      expect(revoked, 1);
      expect([faults.deletes, faults.deleted], [1, 1]);
      expect(await snapshot(f.db), before);
      expect(await f.dir.list().toList(), isEmpty);
    },
  );

  test('O1 pre-admission body error survives successful cleanup', () async {
    final f = await _Fixture.open();
    final before = await snapshot(f.db);
    const body = FormatException('synthetic source rejection');
    final faults = _Faults();
    await expectLater(
      f.service.importFromJsonStream(
        Stream<List<int>>.error(body),
        stagingRoot: _DirectoryPort(f.dir, faults),
      ),
      throwsA(same(body)),
    );
    expect([faults.deletes, faults.deleted], [1, 1]);
    expect(await snapshot(f.db), before);
    expect(await f.dir.list().toList(), isEmpty);
  });

  test(
    'O1 pre-admission dual failure retains cleanup error precedence',
    () async {
      final f = await _Fixture.open();
      final before = await snapshot(f.db);
      const body = FormatException('synthetic source rejection');
      const cleanup = FileSystemException('synthetic cleanup rejection');
      final faults = _Faults()..deleteError = cleanup;
      await expectLater(
        f.service.importFromJsonStream(
          Stream<List<int>>.error(body),
          stagingRoot: _DirectoryPort(f.dir, faults),
        ),
        throwsA(same(cleanup)),
      );
      expect([faults.deletes, faults.deleted], [1, 0]);
      expect(await snapshot(f.db), before);
      expect(await f.dir.list().toList(), hasLength(1));
    },
  );

  test(
    'O1 committed cleanup error keeps exact-operation read-only check',
    () async {
      final f = await _Fixture.open();
      const cleanup = FileSystemException(
        'synthetic committed cleanup rejection',
      );
      final faults = _Faults()..deleteError = cleanup;
      final outcome = await _Outcome.capture(
        f.service.importFromJsonStream(
          chunks(f.text),
          stagingRoot: _DirectoryPort(f.dir, faults),
        ),
      );
      expect(outcome.result, isNull);
      expect(outcome.error, isA<AssetFileTransferNeedsCheck>());
      final id = await f.committedOperation();
      expect((outcome.error as AssetFileTransferNeedsCheck).operationId, id);
      final committed = await snapshot(f.db);
      expect(
        await f.service.checkFileTransfer(id),
        AssetFileTransferCheck.committed,
      );
      expect(await snapshot(f.db), committed);
      expect([faults.deletes, faults.deleted], [1, 0]);
      expect(await f.dir.list().toList(), hasLength(1));
    },
  );

  test('O1 admitted rollback plus cleanup failure remains unresolved', () async {
    final f = await _Fixture.open();
    await f.db.customStatement(
      "CREATE TRIGGER ownership_late BEFORE INSERT ON asset_transfer_receipts BEGIN SELECT RAISE(ABORT,'synthetic receipt failure'); END",
    );
    final before = await snapshot(f.db);
    final faults = _Faults()
      ..deleteError = const FileSystemException(
        'synthetic rollback cleanup rejection',
      );
    final outcome = await _Outcome.capture(
      f.service.importFromJsonStream(
        chunks(f.text),
        stagingRoot: _DirectoryPort(f.dir, faults),
      ),
    );
    expect(outcome.result, isNull);
    expect(outcome.error, isA<AssetFileTransferNeedsCheck>());
    final id = (outcome.error as AssetFileTransferNeedsCheck).operationId;
    expect(id, matches(RegExp(r'^[0-9a-f]{48}$')));
    expect(await snapshot(f.db), before);
    expect(
      await f.service.checkFileTransfer(id),
      AssetFileTransferCheck.notFoundNeedsCheck,
    );
    expect(await snapshot(f.db), before);
    expect([faults.deletes, faults.deleted], [1, 0]);
    expect(await f.dir.list().toList(), hasLength(1));
  });

  for (final revoke in [false, true]) {
    test(
      'O1 waits for cleanup before ${revoke ? 'revoked' : 'valid'} delivery',
      () async {
        final f = await _Fixture.open();
        final entered = Completer<void>(), release = Completer<void>();
        final faults = _Faults()
          ..deleteEntered = entered
          ..deleteRelease = release;
        var settled = false;
        final outcomeFuture =
            _Outcome.capture(
              f.service.importFromJsonStream(
                chunks(f.text),
                stagingRoot: _DirectoryPort(f.dir, faults),
              ),
            ).then((outcome) {
              settled = true;
              return outcome;
            });
        String? id, committed;
        try {
          await entered.future.timeout(const Duration(seconds: 5));
          id = await f.committedOperation();
          committed = await snapshot(f.db);
          expect(settled, isFalse);
          expect([faults.deletes, faults.deleted], [1, 0]);
          expect(await f.dir.list().toList(), hasLength(1));
          if (revoke) SessionManager(f.db);
          expect(settled, isFalse);
        } finally {
          release.complete();
        }
        final outcome = await outcomeFuture;
        expect(settled, isTrue);
        expect([faults.deletes, faults.deleted], [1, 1]);
        expect(await f.dir.list().toList(), isEmpty);
        expect(await snapshot(f.db), committed);
        if (revoke) {
          expect(outcome.result, isNull);
          expect(outcome.error, isA<AssetFileTransferNeedsCheck>());
          expect(
            (outcome.error as AssetFileTransferNeedsCheck).operationId,
            id,
          );
          expect(
            await f.service.checkFileTransfer(id),
            AssetFileTransferCheck.committed,
          );
        } else {
          expect(outcome.error, isNull);
          expect(outcome.result!.operationId, id);
          expect(outcome.result!.assetCount, 1);
        }
        expect(await snapshot(f.db), committed);
      },
    );
  }
}

// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

import 'data10_file_import_failure_test.dart' show chunks;
import 'remediation_transfer_session_test.dart' show snapshot;
import 'support/temp_workspace.dart';

String _canonical(Object? value) {
  Object? sorted(Object? v) {
    if (v is Map) {
      final keys = v.keys.cast<String>().toList()..sort();
      return {for (final k in keys) k: sorted(v[k])};
    }
    if (v is List) return v.map(sorted).toList();
    return v;
  }

  return jsonEncode(sorted(value));
}

// Observe the real target executor before forwarding, so a rolled-back write
// still counts. The encrypted disposable stage uses a different connection.
final class _TargetWrites extends QueryInterceptor {
  int attempts = 0;
  int transactions = 0;

  void _custom(String sql) {
    if (RegExp(
      r'^\s*(INSERT|UPDATE|DELETE|REPLACE)\b',
      caseSensitive: false,
    ).hasMatch(sql)) {
      attempts++;
    }
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    transactions++;
    return parent.beginTransaction();
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _custom(statement);
    return executor.runCustom(statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    attempts++;
    return executor.runInsert(statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    attempts++;
    return executor.runUpdate(statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    attempts++;
    return executor.runDelete(statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    for (final args in statements.arguments) {
      _custom(statements.statements[args.statementIndex]);
    }
    return executor.runBatched(statements);
  }

  void reset() {
    attempts = 0;
    transactions = 0;
  }
}

final class _StageEvents {
  int creates = 0;
  int deletes = 0;
}

// The existing public filesystem seam observes acquisition/deletion only. It
// does not claim exact native statement or connection close counts.
final class _StageRoot implements Directory {
  _StageRoot(this.inner, this.events);
  final Directory inner;
  final _StageEvents events;

  @override
  String get path => inner.path;

  @override
  Future<Directory> createTemp([String? prefix]) async {
    final child = await inner.createTemp(prefix);
    events.creates++;
    return _StageRoot(child, events);
  }

  @override
  Future<FileStat> stat() => inner.stat();

  @override
  Future<Directory> delete({bool recursive = false}) async {
    await inner.delete(recursive: recursive);
    events.deletes++;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Fixture {
  _Fixture(this.db, this.target, this.doc, this.writes, this.root);
  final AppDatabase db;
  final AssetService target;
  final Map<String, dynamic> doc;
  final _TargetWrites writes;
  final Directory root;
  final events = _StageEvents();

  static Future<_Fixture> open({int version = 2}) async {
    final writes = _TargetWrites();
    final db = AppDatabase.test(NativeDatabase.memory().interceptWith(writes));
    addTearDown(db.close);
    final root = await createTestDirectory('data10-f01-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = AssetService(db, currentUserId: () async => 'source');
    final asset = await source.createPointsAsset(
      platformId: 1,
      name: 'synthetic F01 对账📦',
      initialPoints: 12,
    );
    final item = await source.addItem(
      assetId: asset,
      itemType: 'points',
      unit: '分',
      name: 'synthetic item',
      current: 5,
    );
    final preview = (await source.previewPointsReconciliation(asset))!;
    await source.applyPointsReconciliation(
      PointsReconciliationPlan(
        operationId: 'synthetic-f01-operation',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 7)],
      ),
      confirmed: true,
    );
    final doc = jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
    if (version == 1) {
      doc['version'] = 1;
      final stored = await db
          .customSelect(
            "SELECT * FROM points_reconciliation_operations WHERE user_id='source' AND operation_id='synthetic-f01-operation'",
          )
          .getSingle();
      final row =
          (doc['tables']['points_reconciliation_operations'] as List).single
              as Map<String, dynamic>;
      for (final field in ['evidence_json', 'plan_json', 'result_json']) {
        row[field] = stored.data[field];
      }
    }
    return _Fixture(
      db,
      AssetService(db, currentUserId: () async => 'target'),
      doc,
      writes,
      root,
    );
  }

  void duplicateOperation() {
    final rows = doc['tables']['points_reconciliation_operations'] as List;
    final first = rows.single as Map<String, dynamic>;
    final second = Map<String, dynamic>.from(first);
    second['id'] = (first['id'] as int) + 1000;
    rows.add(second);
    expect(second['id'], isNot(first['id']));
    expect(second['operation_id'], first['operation_id']);
  }

  Future<Object?> captureImport({required bool file}) async {
    try {
      final text = jsonEncode(doc);
      if (file) {
        await target.importFromJsonStream(
          chunks(text),
          stagingRoot: _StageRoot(root, events),
        );
      } else {
        await target.importFromJson(text);
      }
      return null;
    } catch (error) {
      return error;
    }
  }

  Future<void> expectPreflightRejection({
    required bool file,
    Matcher? errorMatcher,
  }) async {
    final before = await snapshot(db);
    writes.reset();
    final error = await captureImport(file: file);
    final unchanged = await snapshot(db) == before;
    final empty = await root.list().isEmpty;
    print(
      'DATA10_F01 ${jsonEncode({'version': doc['version'], 'entry': file ? 'file' : 'memory', 'errorType': error.runtimeType.toString(), 'targetDmlAttempts': writes.attempts, 'targetTransactions': writes.transactions, 'snapshotUnchanged': unchanged, 'stageCreates': events.creates, 'stageDeletes': events.deletes, 'stageEmpty': empty})}',
    );
    expect(unchanged, isTrue);
    expect(empty, isTrue);
    if (file) {
      expect([events.creates, events.deletes], [1, 1]);
    }
    expect(
      error,
      errorMatcher ?? isA<FormatException>(),
      reason: 'reject in graph preflight',
    );
    expect(writes.attempts, 0, reason: 'rollback is not preflight rejection');
    expect(writes.transactions, 0, reason: 'reject before target transaction');
  }

  Future<void> expectSuccessfulImport({
    required bool file,
    int operations = 1,
  }) async {
    writes.reset();
    final text = jsonEncode(doc);
    if (file) {
      final result = await target.importFromJsonStream(
        chunks(text),
        stagingRoot: _StageRoot(root, events),
      );
      expect(result.assetCount, 1);
      expect(result.operationId, matches(RegExp(r'^[0-9a-f]{48}$')));
      final attempts = writes.attempts;
      expect(
        await target.checkFileTransfer(result.operationId),
        AssetFileTransferCheck.committed,
      );
      expect(
        writes.attempts,
        attempts,
        reason: 'receipt check stays read-only',
      );
      expect([events.creates, events.deletes], [1, 1]);
    } else {
      expect(await target.importFromJson(text), 1);
    }
    expect(
      writes.attempts,
      greaterThan(0),
      reason: 'live observer positive control',
    );
    expect(writes.transactions, greaterThan(0));
    expect(await root.list().toList(), isEmpty);
    final rows = await db
        .customSelect(
          "SELECT * FROM points_reconciliation_operations WHERE user_id='target' ORDER BY operation_id",
        )
        .get();
    expect(rows, hasLength(operations));
    expect(
      rows.map((r) => r.data['operation_id']).toSet(),
      hasLength(operations),
    );
    // The source retains the same operation ID: uniqueness is not global across
    // accounts. Stored archives must still bind owner and digest to the target.
    expect(
      (await db
              .customSelect(
                "SELECT COUNT(*) n FROM points_reconciliation_operations WHERE user_id='source' AND operation_id='synthetic-f01-operation'",
              )
              .getSingle())
          .read<int>('n'),
      1,
    );
    for (final row in rows) {
      final evidence = jsonDecode(row.data['evidence_json'] as String);
      final plan = jsonDecode(row.data['plan_json'] as String);
      expect(evidence['owner'], 'target');
      expect(
        plan['digest'],
        sha256.convert(utf8.encode(_canonical(evidence))).toString(),
      );
    }
    expect(
      (await db
              .customSelect(
                "SELECT COUNT(*) n FROM asset_transfer_receipts WHERE user_id='target'",
              )
              .getSingle())
          .read<int>('n'),
      1, // Both public entry points persist the same replay protection.
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('F01 file v2 duplicate operation rejects before target DML', () async {
    final f = await _Fixture.open();
    f.duplicateOperation();
    await f.expectPreflightRejection(file: true);
  });

  for (final version in [1, 2]) {
    for (final file in [false, true]) {
      final entry = file ? 'file' : 'memory';
      if (!(version == 2 && file)) {
        test(
          'F01 $entry v$version duplicate operation rejects before target DML',
          () async {
            final f = await _Fixture.open(version: version);
            f.duplicateOperation();
            await f.expectPreflightRejection(file: file);
          },
        );
      }
      test(
        'F01 $entry v$version distinct operations preserve target owner and digest',
        () async {
          final f = await _Fixture.open(version: version);
          f.duplicateOperation();
          final rows =
              f.doc['tables']['points_reconciliation_operations'] as List;
          rows[1]['operation_id'] = 'synthetic-f01-operation-2';
          await f.expectSuccessfulImport(file: file, operations: 2);
        },
      );
    }
  }

  for (final field in ['evidence_json', 'plan_json', 'result_json']) {
    final key = switch (field) {
      'evidence_json' => 'schemaVersion',
      'plan_json' => 'assetId',
      _ => 'status',
    };
    for (final budget in ['depth', 'rows']) {
      test('G01 file v2 raw $field $budget rejects only for budget', () async {
        final f = await _Fixture.open();
        final row =
            (f.doc['tables']['points_reconciliation_operations'] as List).single
                as Map<String, dynamic>;
        final original = row[field] as String;
        final hidden = budget == 'depth'
            ? '${'[' * 33}0${']' * 33}'
            : '[${List.filled(10001, '0').join(',')}]';
        // No unknown field: the later existing key wins, so every decoded
        // field, graph and digest remains exactly valid without raw preflight.
        row[field] = '{"$key":$hidden,${original.substring(1)}';
        expect(jsonDecode(row[field]), jsonDecode(original));
        await f.expectPreflightRejection(
          file: true,
          errorMatcher: isA<FormatException>().having(
            (e) => e.message,
            'raw nested budget',
            contains(budget == 'depth' ? '32' : '10000'),
          ),
        );
      });
    }
    test(
      'G01 file v2 raw $field within-budget duplicate allowed key imports',
      () async {
        final f = await _Fixture.open();
        final row =
            (f.doc['tables']['points_reconciliation_operations'] as List).single
                as Map<String, dynamic>;
        final original = row[field] as String;
        row[field] = '{"$key":[0],${original.substring(1)}';
        expect(jsonDecode(row[field]), jsonDecode(original));
        await f.expectSuccessfulImport(file: true);
      },
    );
  }
}

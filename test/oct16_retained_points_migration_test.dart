import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

Map<String, Object?> _snapshot(sqlite.Database raw) => {
  'schema': raw
      .select(
        'SELECT type,name,tbl_name,sql FROM sqlite_master ORDER BY type,name',
      )
      .map((r) => Map<String, Object?>.from(r))
      .toList(),
  for (final row in raw.select(
    "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
  ))
    row['name'] as String: raw
        .select('SELECT * FROM "${row['name']}" ORDER BY rowid')
        .map((r) => Map<String, Object?>.from(r))
        .toList(),
  'version': raw.select('PRAGMA user_version').single['user_version'],
};

Future<List<int>> _legacyFixture(
  File file, {
  required bool retained,
  required bool batches,
}) async {
  final db = AppDatabase.test(NativeDatabase(file));
  final ids = <int>[];
  try {
    for (final owner in ['A', 'B']) {
      final scale = owner == 'A' ? 1.0 : 2.0;
      final id = await db.insertAsset(
        AssetBaseCompanion(
          userId: Value(owner),
          platformId: const Value(1),
          name: Value('legacy $owner'),
          assetType: const Value('points'),
          totalValue: Value(90 * scale),
          remainingValue: Value(70 * scale),
          effectiveUntil: Value(DateTime(2027, 9, 1)),
          isDeleted: Value(retained),
        ),
      );
      ids.add(id);
      final ext = await db
          .into(db.assetPoints)
          .insert(
            AssetPointsCompanion(
              assetId: Value(id),
              // The fresh conversion must use authoritative quantities, not defaults.
              totalEarned: const Value(0),
              totalConsumed: const Value(0),
            ),
          );
      if (batches) {
        for (var n = 0; n < 2; n++) {
          await db
              .into(db.pointsBatch)
              .insert(
                PointsBatchCompanion(
                  assetPointsId: Value(ext),
                  originalAmount: Value((n == 0 ? 40 : 50) * scale),
                  remainingAmount: Value((n == 0 ? 30 : 40) * scale),
                  expiresAt: Value(DateTime(2027, n + 1, 1)),
                ),
              );
        }
        await db
            .into(db.pointsBatch)
            .insert(
              PointsBatchCompanion(
                assetPointsId: Value(ext),
                originalAmount: const Value(999),
                remainingAmount: const Value(999),
                status: const Value('expired'),
                expiresAt: Value(DateTime(2020)),
              ),
            );
      }
    }
  } finally {
    await db.close();
  }
  final raw = sqlite.sqlite3.open(file.path);
  try {
    // Restore the physical pre-v9 shape, not merely its version number.
    raw.execute('DROP TABLE asset_items');
    raw.execute('ALTER TABLE asset_base DROP COLUMN sub_category');
    raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
    raw.execute('ALTER TABLE transaction_ledger DROP COLUMN item_id');
    raw.execute('DROP TABLE points_reconciliation_operations');
    for (final row
        in raw
            .select(
              "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'trust_%'",
            )
            .toList()) {
      raw.execute('DROP TABLE "${row['name']}"');
    }
    raw.execute('PRAGMA user_version=8');
    expect(
      raw.select('PRAGMA table_info(asset_base)').map((r) => r['name']),
      isNot(contains('sub_category')),
    );
    expect(
      raw.select('PRAGMA table_info(asset_base)').map((r) => r['name']),
      isNot(contains('items_authoritative')),
    );
    expect(
      raw.select('PRAGMA table_info(transaction_ledger)').map((r) => r['name']),
      isNot(contains('item_id')),
    );
    expect(
      raw
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .map((r) => r['name']),
      isNot(contains('asset_items')),
    );
  } finally {
    raw.close();
  }
  return ids;
}

Future<void> _assertConverted(
  AppDatabase db,
  List<int> ids, {
  required bool retained,
  required bool batches,
}) async {
  final parents = await db.select(db.assetBase).get();
  final items = await db.select(db.assetItems).get();
  expect(items, hasLength(batches ? 4 : 2));
  for (var n = 0; n < ids.length; n++) {
    final owner = n == 0 ? 'A' : 'B';
    final scale = n == 0 ? 1.0 : 2.0;
    final parent = parents.singleWhere((p) => p.id == ids[n]);
    expect(parent.userId, owner);
    expect(parent.isDeleted, retained);
    expect(parent.itemsAuthoritative, isTrue);
    expect(parent.totalValue, 90 * scale);
    expect(parent.remainingValue, 70 * scale);
    final own = items.where((i) => i.assetId == ids[n]).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    expect(own.every((i) => i.userId == owner), isTrue);
    expect(
      own.map((i) => i.current).toList(),
      batches ? [30 * scale, 40 * scale] : [70 * scale],
    );
    expect(
      own.map((i) => i.baseline).toList(),
      batches ? [40 * scale, 50 * scale] : [90 * scale],
    );
    expect(
      own.map((i) => i.expiresAt).toList(),
      batches
          ? [DateTime(2027, 1, 1), DateTime(2027, 2, 1)]
          : [DateTime(2027, 9, 1)],
    );
    expect(
      await db.getAssetById(ids[n], userId: owner),
      retained ? isNull : isNotNull,
    );
    await expectLater(
      db.insertItem(
        AssetItemsCompanion.insert(
          userId: n == 0 ? 'B' : 'A',
          assetId: ids[n],
          itemType: 'points',
          name: 'foreign',
        ),
      ),
      throwsStateError,
    );
    if (retained) {
      await expectLater(
        db.insertItem(
          AssetItemsCompanion.insert(
            userId: owner,
            assetId: ids[n],
            itemType: 'points',
            name: 'live rejected',
          ),
        ),
        throwsStateError,
      );
    }
  }
}

// Test-only startup instrumentation. All injected records/triggers remain in
// disposable synthetic SQLite files; no public migration hook is added.
class _MigrationProbe extends AppDatabase {
  _MigrationProbe(super.executor, {this.extraOwner, this.sqlFault = false})
    : super.test();
  final String? extraOwner;
  final bool sqlFault;
  bool instrumented = false;
  List<AssetItem>? inserted;

  @override
  Future<int> insertItem(AssetItemsCompanion item) =>
      throw StateError('migration must not call the live insertItem DAO');

  @override
  Future<void> customStatement(String statement, [List<Object?>? args]) async {
    await super.customStatement(statement, args);
    if (!instrumented &&
        statement.contains('UPDATE asset_items SET baseline = total')) {
      instrumented = true;
      if (extraOwner != null) {
        await into(assetItems).insert(
          AssetItemsCompanion.insert(
            userId: extraOwner!,
            assetId: 1,
            itemType: 'points',
            name: 'unrelated candidate',
            current: const Value(11),
            baseline: const Value(12),
          ),
        );
        inserted = await select(assetItems).get();
      }
      if (sqlFault) {
        await super.customStatement(
          'CREATE TABLE retained_fault_gate(flag INTEGER)',
        );
        await super.customStatement('''
          CREATE TRIGGER retained_record_delete AFTER DELETE ON asset_items
          BEGIN
            INSERT INTO retained_fault_gate VALUES (1);
            SELECT retained_after_delete(OLD.asset_id);
          END
        ''');
        await super.customStatement('''
          CREATE TRIGGER retained_reject_insert BEFORE INSERT ON asset_items
          WHEN EXISTS(SELECT 1 FROM retained_fault_gate)
          BEGIN SELECT RAISE(ABORT, 'retained post-delete SQL fault'); END
        ''');
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh repair considers only exact owner candidates', () async {
    final dir = await createTestDirectory('retained-owner-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/legacy.sqlite');
    await _legacyFixture(file, retained: true, batches: false);
    final db = _MigrationProbe(NativeDatabase(file), extraOwner: 'B');
    try {
      final rows = await db.select(db.assetItems).get();
      expect(db.instrumented, isTrue);
      expect(
        rows.singleWhere((i) => i.assetId == 1 && i.userId == 'A').current,
        70,
      );
      expect(
        rows.singleWhere((i) => i.assetId == 1 && i.userId == 'B'),
        db.inserted!.singleWhere((i) => i.assetId == 1 && i.userId == 'B'),
        reason: 'foreign-owned candidate must not be deleted or reassigned',
      );
      expect(rows.singleWhere((i) => i.assetId == 2).current, 140);
    } finally {
      await db.close();
    }
  });

  test('multiple exact-owner points candidates remain ambiguous', () async {
    final dir = await createTestDirectory('retained-ambiguous-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/legacy.sqlite');
    await _legacyFixture(file, retained: true, batches: false);
    final db = _MigrationProbe(NativeDatabase(file), extraOwner: 'A');
    try {
      final rows = await db.select(db.assetItems).get();
      expect(db.instrumented, isTrue);
      expect(
        rows.where((i) => i.assetId == 1).toList(),
        db.inserted!.where((i) => i.assetId == 1).toList(),
      );
    } finally {
      await db.close();
    }
  });

  test('conflicting batch and parent quantities are not guessed', () async {
    final dir = await createTestDirectory('retained-conflict-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/legacy.sqlite');
    await _legacyFixture(file, retained: true, batches: true);
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('UPDATE asset_base SET remaining_value=71 WHERE id=1');
    raw.close();
    final db = _MigrationProbe(NativeDatabase(file));
    try {
      final rows = await db.select(db.assetItems).get();
      expect(rows.where((i) => i.assetId == 1).single.current, 0);
      expect(rows.where((i) => i.assetId == 1).single.userId, 'A');
      expect(rows.where((i) => i.assetId == 2).map((i) => i.current), [
        60.0,
        80.0,
      ]);
      expect((await db.select(db.assetBase).get()).first.remainingValue, 71);
    } finally {
      await db.close();
    }
  });

  for (final batches in [false, true]) {
    test(
      'retained post-delete SQL fault full rollback retry batches=$batches',
      () async {
        final dir = await createTestDirectory('retained-fault-');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/legacy.sqlite');
        final ids = await _legacyFixture(
          file,
          retained: true,
          batches: batches,
        );
        final raw = sqlite.sqlite3.open(file.path);
        final before = _snapshot(raw);
        var deletes = 0;
        int? remainingTargetRows;
        raw.createFunction(
          functionName: 'retained_after_delete',
          directOnly: false,
          argumentCount: const sqlite.AllowedArgumentCount(1),
          function: (args) {
            deletes++;
            remainingTargetRows =
                raw.select(
                      'SELECT count(*) AS n FROM asset_items WHERE asset_id = ?',
                      [args[0]],
                    ).single['n']
                    as int;
            return 0;
          },
        );
        final fault = _MigrationProbe(
          NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
          sqlFault: true,
        );
        try {
          await expectLater(
            fault.select(fault.assetItems).get(),
            throwsA(
              isA<sqlite.SqliteException>().having(
                (e) => e.message,
                'actual SQL fault',
                contains('retained post-delete SQL fault'),
              ),
            ),
          );
          expect(fault.instrumented, isTrue);
          expect(deletes, 1);
          expect(
            remainingTargetRows,
            0,
            reason: 'SQLite witness must run after original conversion DELETE',
          );
        } finally {
          await fault.close();
        }
        try {
          expect(
            _snapshot(raw),
            before,
            reason:
                'entire schema, every table, sqlite_sequence and user_version',
          );
        } finally {
          raw.close();
        }
        var retry = AppDatabase.test(NativeDatabase(file));
        try {
          await _assertConverted(retry, ids, retained: true, batches: batches);
          final converted = await retry.select(retry.assetItems).get();
          await retry.close();
          retry = AppDatabase.test(NativeDatabase(file));
          expect(await retry.select(retry.assetItems).get(), converted);
        } finally {
          await retry.close();
        }
      },
    );
  }

  for (final version in [9, 10, 11]) {
    test(
      'physical v$version intentional zero is never restored from retained parent',
      () async {
        final dir = await createTestDirectory('retained-zero-');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/legacy.sqlite');
        final ids = await _legacyFixture(file, retained: true, batches: false);
        var db = AppDatabase.test(NativeDatabase(file));
        await db.customStatement(
          'UPDATE asset_items SET total=0, used=0, baseline=0, current=0',
        );
        final itemIds = (await db.select(db.assetItems).get())
            .map((i) => i.id)
            .toList();
        await db.close();
        final raw = sqlite.sqlite3.open(file.path);
        try {
          raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
          raw.execute('DROP TABLE points_reconciliation_operations');
          for (final row
              in raw
                  .select(
                    "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'trust_%'",
                  )
                  .toList()) {
            raw.execute('DROP TABLE "${row['name']}"');
          }
          if (version == 9) {
            for (final column in [
              'baseline',
              'current',
              'state',
              'start_at',
              'billing_day',
              'due_day',
              'renew_cycle',
              'auto_renew',
              'scene',
              'variety',
            ]) {
              raw.execute('ALTER TABLE asset_items DROP COLUMN "$column"');
            }
            raw.execute('ALTER TABLE transaction_ledger DROP COLUMN item_id');
          }
          raw.execute('PRAGMA user_version=$version');
        } finally {
          raw.close();
        }
        db = _MigrationProbe(NativeDatabase(file));
        try {
          final rows = await db.select(db.assetItems).get();
          expect(rows.map((i) => i.id), itemIds);
          expect(rows.map((i) => i.current), [0.0, 0.0]);
          expect(rows.map((i) => i.baseline), [0.0, 0.0]);
          expect(rows.map((i) => i.userId), ['A', 'B']);
          expect(rows.map((i) => i.assetId), ids);
          expect(
            (await db.select(db.assetBase).get()).map((p) => p.remainingValue),
            [70.0, 140.0],
          );
        } finally {
          await db.close();
        }
      },
    );
  }
  for (final retained in [true, false]) {
    for (final batches in [false, true]) {
      test(
        'physical v8 owner A/B retained=$retained activeBatches=$batches',
        () async {
          final dir = await createTestDirectory('retained-v8-');
          addTearDown(() => dir.delete(recursive: true));
          final file = File('${dir.path}/legacy.sqlite');
          final ids = await _legacyFixture(
            file,
            retained: retained,
            batches: batches,
          );
          var db = AppDatabase.test(NativeDatabase(file));
          try {
            await _assertConverted(
              db,
              ids,
              retained: retained,
              batches: batches,
            );
            final first = await db.select(db.assetItems).get();
            await db.close();
            db = AppDatabase.test(NativeDatabase(file));
            expect(
              await db.select(db.assetItems).get(),
              first,
              reason: 'reopen must not duplicate or replace converted rows',
            );
          } finally {
            await db.close();
          }
        },
      );
    }
  }
}

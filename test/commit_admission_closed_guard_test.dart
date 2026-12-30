import 'dart:async';
import 'dart:collection';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

CommitAdmissionClock clockAt(DateTime date) =>
    CommitAdmissionClock.mutable(wallMilliseconds: date.millisecondsSinceEpoch);
CommitAdmissionGuard guard({
  CommitAdmissionEpoch? epoch,
  List<CommitAdmissionLease>? leases,
  List<CommitAdmissionRange> ranges = const [],
}) => CommitAdmissionGuard(
  leases: leases ?? [if (epoch != null) epoch.capture(epoch.value)],
  ranges: ranges,
  invalidLease: StateError('lease'),
  invalidTime: StateError('time'),
);
Future<(AssetService, PointsReconciliationPlan)> seed(
  AppDatabase db,
  CommitAdmissionClock clock,
  String operation,
) async {
  final s = AssetService(
    db,
    currentUserId: () async => 'A',
    reconciliationClock: clock,
  );
  final id = await s.createPointsAsset(
    platformId: 1,
    name: operation,
    initialPoints: 100,
  );
  final item = await s.addItem(
    assetId: id,
    itemType: 'points',
    unit: '分',
    name: 'zero',
    current: 0,
    expiresAt: DateTime(2030, 1, 1),
  );
  return (
    s,
    PointsReconciliationPlan(
      operationId: operation,
      preview: (await s.previewPointsReconciliation(id))!,
      changes: [PointsReconciliationChange(itemId: item, current: 80)],
    ),
  );
}

// A legitimate extension may run code while constructing inputs, but never in
// the closed final guard. This also reaches reentrant registration from code
// that really executes, rather than treating a compile error as a safety proof.
class InputList extends ListBase<CommitAdmissionLease> {
  InputList(this.lease, this.effect);
  final CommitAdmissionLease lease;
  final void Function() effect;
  bool fired = false;
  @override
  int get length => 1;
  @override
  set length(int value) => throw UnsupportedError('fixed');
  @override
  CommitAdmissionLease operator [](int index) {
    if (!fired) {
      fired = true;
      effect();
    }
    return lease;
  }

  @override
  void operator []=(int index, CommitAdmissionLease value) =>
      throw UnsupportedError('fixed');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  for (final kind in ['noop', 'reentrant', 'oscillating-clock']) {
    test('public callback $kind rejects before side effects or SQL', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement('CREATE TABLE closed_fixture(x INTEGER)');
      final before = await allRows(db);
      var calls = 0, clock = 0;
      Future<void>? reentrant;
      await expectLater(
        db.transaction(() async {
          await db.requireCommitAdmission(() {
            calls++;
            if (kind == 'reentrant') {
              reentrant = db.requireCommitAdmission(() {
                calls++;
              });
              unawaited(reentrant!.catchError((Object _) {}));
            }
            if (kind == 'oscillating-clock') clock = 1 - clock;
          });
          await db.customStatement('INSERT INTO closed_fixture VALUES(1)');
        }),
        throwsStateError,
      );
      expect(calls, 0);
      expect(clock, 0);
      expect(reentrant, isNull);
      expect(await allRows(db), before);
    });
  }

  for (final passes in [2, 3]) {
    test(
      'nested A10 rejects a callback designed to evade $passes predicate traversals',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final time = clockAt(DateTime(2030, 1, 1, 23, 59, 59));
        final (s, p) = await seed(db, time, 'pass-evader');
        final before = await allRows(db);
        var calls = 0;
        await expectLater(
          db.transaction(() async {
            expect(
              await s.applyPointsReconciliation(p, confirmed: true),
              PointsReconciliationStatus.unsupportedTransaction,
            );
            await db.requireCommitAdmission(() {
              calls++;
              // The final callback of any fixed pass count can still invalidate a
              // preceding predicate; rollback between calls can hide the crossing.
              time.wallMilliseconds =
                  (calls == passes
                          ? DateTime(2030, 1, 2)
                          : DateTime(2030, 1, 1, 23, 59, 59))
                      .millisecondsSinceEpoch;
            });
          }),
          throwsStateError,
        );
        expect(calls, 0);
        expect(await allRows(db), before);
      },
    );
  }

  for (final position in ['before', 'after']) {
    for (final boundary in ['generation', 'expiry']) {
      for (final preEffect in [false, true]) {
        test(
          'nested A10 callback $position $boundary sideEffectBefore=$preEffect zero writes',
          () async {
            final db = AppDatabase.test(NativeDatabase.memory());
            addTearDown(db.close);
            final time = clockAt(DateTime(2030, 1, 1, 23, 59, 59));
            final (s, p) = await seed(db, time, 'callback');
            final before = await allRows(db);
            var body = 0, nestedReleased = false;
            void invalidate() {
              if (boundary == 'generation') {
                SessionManager(db);
              } else {
                time.wallMilliseconds = DateTime(
                  2030,
                  1,
                  2,
                ).millisecondsSinceEpoch;
              }
            }

            await expectLater(
              db.transaction(() async {
                if (position == 'after') {
                  expect(
                    await s.applyPointsReconciliation(p, confirmed: true),
                    PointsReconciliationStatus.unsupportedTransaction,
                  );
                  nestedReleased = true;
                }
                if (preEffect) invalidate();
                await db.requireCommitAdmission(() {
                  body++;
                  invalidate();
                });
                if (position == 'before') {
                  expect(
                    await s.applyPointsReconciliation(p, confirmed: true),
                    PointsReconciliationStatus.unsupportedTransaction,
                  );
                }
              }),
              throwsStateError,
            );
            expect(nestedReleased, position == 'after');
            expect(body, 0);
            expect(await allRows(db), before);
          },
        );
      }
    }
  }

  for (final slot in [0, 1]) {
    for (final boundary in ['generation', 'expiry']) {
      test(
        'two same-family A10 guards slot=$slot $boundary rejected before nested writes',
        () async {
          final db = AppDatabase.test(NativeDatabase.memory());
          addTearDown(db.close);
          final times = [
            clockAt(DateTime(2030, 1, 1, 23, 59, 59)),
            clockAt(DateTime(2030, 1, 1, 23, 59, 59)),
          ];
          final fixtures = [
            await seed(db, times[0], 'first'),
            await seed(db, times[1], 'second'),
          ];
          final before = await allRows(db);
          var released = 0;
          await db.transaction(() async {
            for (final (s, p) in fixtures) {
              expect(
                await s.applyPointsReconciliation(p, confirmed: true),
                PointsReconciliationStatus.unsupportedTransaction,
              );
              released++;
            }
            if (boundary == 'generation') {
              SessionManager(db);
            } else {
              times[slot].wallMilliseconds = DateTime(
                2030,
                1,
                2,
              ).millisecondsSinceEpoch;
            }
          });
          expect(released, 2);
          expect(await allRows(db), before);
        },
      );
    }
  }

  test(
    'clock rollback across expired category rejected before nested writes',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final time = clockAt(DateTime(2030, 1, 2));
      final (s, p) = await seed(db, time, 'rollback');
      final before = await allRows(db);
      var released = false;
      await db.transaction(() async {
        expect(
          await s.applyPointsReconciliation(p, confirmed: true),
          PointsReconciliationStatus.unsupportedTransaction,
        );
        released = true;
        time.wallMilliseconds = DateTime(2030, 1, 1).millisecondsSinceEpoch;
      });
      expect(released, isTrue);
      expect(await allRows(db), before);
    },
  );

  for (final extension in ['callback', 'closed-guard']) {
    test(
      'executing input callback reenters $extension registration without invalidating final safety',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        await db.customStatement('CREATE TABLE closed_fixture(x INTEGER)');
        final before = await allRows(db), epoch = CommitAdmissionEpoch();
        Future<void>? registration;
        var inputCalls = 0, bodyCalls = 0;
        await expectLater(
          db.transaction(() async {
            await db.requireCommitAdmission(guard(epoch: epoch));
            await db.customStatement('INSERT INTO closed_fixture VALUES(1)');
            final input = InputList(epoch.capture(epoch.value), () {
              inputCalls++;
              registration = db.requireCommitAdmission(
                extension == 'callback'
                    ? () {
                        bodyCalls++;
                      }
                    : guard(),
              );
              unawaited(registration!.catchError((Object _) {}));
              epoch.invalidate();
            });
            await db.requireCommitAdmission(guard(leases: input));
          }),
          throwsStateError,
        );
        await registration!.catchError((Object _) {});
        expect(inputCalls, 1);
        expect(bodyCalls, 0);
        expect(await allRows(db), before);
        await db.transaction(() async {
          await db.requireCommitAdmission(guard());
        });
      },
    );
  }

  for (final mutate in ['leases', 'ranges']) {
    test(
      'defensive copies prevent external $mutate list clearing from granting',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        await db.customStatement('CREATE TABLE closed_fixture(x INTEGER)');
        final before = await allRows(db), epoch = CommitAdmissionEpoch();
        final time = CommitAdmissionClock.mutable(wallMilliseconds: 1001);
        final leases = [epoch.capture(epoch.value)];
        final ranges = [
          CommitAdmissionRange.wall(time, minimum: 1000, maximum: 2000),
        ];
        await expectLater(
          db.transaction(() async {
            await db.requireCommitAdmission(
              guard(leases: leases, ranges: ranges),
            );
            await db.customStatement('INSERT INTO closed_fixture VALUES(1)');
            if (mutate == 'leases') {
              leases.clear();
              epoch.invalidate();
            } else {
              ranges.clear();
              time.wallMilliseconds = 2000;
            }
          }),
          throwsStateError,
        );
        expect(await allRows(db), before);
      },
    );
  }

  test('system clock cannot be replaced through mutable setters', () {
    expect(
      () => CommitAdmissionClock.system.wallMilliseconds = 1,
      throwsStateError,
    );
    expect(
      () => CommitAdmissionClock.system.monotonicMilliseconds = 1,
      throwsStateError,
    );
    final epoch = CommitAdmissionEpoch(),
        lease = guard(epoch: CommitAdmissionEpoch());
    epoch.invalidate();
    epoch.invalidate();
    expect(epoch.value, 2);
    lease.check();
  });
}

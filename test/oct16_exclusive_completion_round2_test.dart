import 'dart:async';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

class _Store extends InMemorySharedPreferencesStore {
  _Store() : super.withData({});
  int reads = 0, writes = 0;
  @override
  Future<Map<String, Object>> getAll() {
    reads++;
    return super.getAll();
  }

  @override
  Future<bool> setValue(String type, String key, Object value) {
    writes++;
    return super.setValue(type, key, value);
  }
}

class _CloseHook extends QueryInterceptor {
  bool held = false, fail = false;
  int closes = 0, sql = 0;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> close(QueryExecutor inner) async {
    closes++;
    if (held) {
      entered.complete();
      await release.future;
      held = false;
    }
    await inner.close();
    if (fail) {
      fail = false;
      throw StateError('exclusive close failure');
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor inner,
    String s,
    List<Object?> a,
  ) {
    sql++;
    return inner.runSelect(s, a);
  }

  @override
  Future<void> runCustom(QueryExecutor inner, String s, List<Object?> a) {
    sql++;
    return inner.runCustom(s, a);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _CloseHook hook;
  late _Store store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = _Store();
    SharedPreferencesStorePlatform.instance = store;
    hook = _CloseHook();
    db = AppDatabase.test(NativeDatabase.memory().interceptWith(hook));
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() async {
    await db.close();
    SharedPreferences.setMockInitialValues({});
  });
  Future<void> owned() => EquityCatalogService().runMerchantCatalogWrite(
    db,
    (writer) => writer.save(901, 'round2', {}, knownMerchants: {901: 'round2'}),
  );
  void rejectsUntouched() {
    final reads = store.reads, writes = store.writes, sql = hook.sql;
    var called = false;
    expect(
      () => runZoned(
        () => EquityCatalogService().runMerchantCatalogWrite(db, (_) async {
          called = true;
        }),
        zoneValues: {#DatabaseConnectionUser: null},
      ),
      throwsStateError,
    );
    expect(called, isFalse);
    expect(store.reads, reads);
    expect(store.writes, writes);
    expect(hook.sql, sql);
  }

  for (final throwing in [false, true]) {
    test(
      'awaited exclusive body throwing=$throwing immediately permits catalog owned write',
      () async {
        final failure = StateError('body failure');
        final pending = db.exclusively(() async {
          await db.customSelect('SELECT 1').get();
          if (throwing) throw failure;
          return 73;
        });
        if (throwing) {
          await expectLater(pending, throwsA(same(failure)));
        } else {
          expect(await pending, 73);
        }
        expect(hook.closes, 1);
        await owned();
        await db.transaction(() async {
          await db.customSelect('SELECT 1').get();
        });
      },
    );
    test(
      'held exact exclusive close throwing=$throwing blocks completion and ownership',
      () async {
        hook.held = true;
        final failure = StateError('body failure');
        var completed = false;
        final pending = db
            .exclusively(() async {
              if (throwing) throw failure;
              return 73;
            })
            .then<Object?>(
              (value) {
                completed = true;
                return value;
              },
              onError: (Object error) {
                completed = true;
                return error;
              },
            );
        await hook.entered.future;
        final prematureCompletion = completed;
        rejectsUntouched();
        hook.release.complete();
        final result = await pending;
        expect(
          prematureCompletion,
          isFalse,
          reason: 'caller completion must await this executor close',
        );
        expect(result, throwing ? same(failure) : 73);
        expect(
          hook.closes,
          1,
          reason: 'Drift finally must not double-close the exact child',
        );
        await owned();
      },
    );
  }
  for (final exclusive in [false, true]) {
    test(
      'captured raw pending scope exclusive=$exclusive survives outer completion fence',
      () async {
        late QueryExecutor child;
        await db.exclusively(() async {
          // ignore: invalid_use_of_internal_member
          final engine = db.resolvedEngine;
          child = exclusive
              ? engine.executor.beginExclusive()
              : engine.executor.beginTransaction();
          rejectsUntouched();
        });
        rejectsUntouched();
        if (child is TransactionExecutor) {
          await (child as TransactionExecutor).rollback();
        } else {
          await child.close();
        }
        await owned();
      },
    );
  }
  test(
    'ordinary nested and concurrent exclusive transaction work remains supported',
    () async {
      await Future.wait(
        List.generate(
          3,
          (_) => db.exclusively(() async {
            await db.exclusively(() async {
              await db.customSelect('SELECT 1').get();
            });
            await db.transaction(() async {
              await db.customSelect('SELECT 1').get();
            });
          }),
        ),
      );
      await owned();
    },
  );
  test(
    'exclusive close error is awaited and permits clean subsequent owned work',
    () async {
      hook.fail = true;
      await expectLater(
        db.exclusively(() async => 73),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'close failure',
            'exclusive close failure',
          ),
        ),
      );
      expect(hook.closes, 1);
      await owned();
    },
  );
}

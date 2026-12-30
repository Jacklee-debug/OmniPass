import 'dart:async';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

const key = 'merchant_equity_catalogs_by_id';
Future<void> save(MerchantCatalogWriter w) =>
    w.save(999, 'owned', {}, knownMerchants: {999: 'owned'});
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() => db.close());
  for (final exclusive in [false, true]) {
    test(
      'raw pending executor lease rejects masked admission exclusive=$exclusive',
      () async {
        final scope = exclusive
            ? db.executor.beginExclusive()
            : db.executor.beginTransaction();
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
        expect((await SharedPreferences.getInstance()).getString(key), isNull);
        if (scope is TransactionExecutor) {
          await scope.rollback();
        } else {
          await scope.close();
        }
        await EquityCatalogService().runMerchantCatalogWrite(db, save);
      },
    );
  }
  test(
    'ordinary transaction intent before Drift opening await rejects owner',
    () async {
      final started = db.transaction(() async {});
      expect(
        () => EquityCatalogService().runMerchantCatalogWrite(db, save),
        throwsStateError,
      );
      await started;
      await EquityCatalogService().runMerchantCatalogWrite(db, save);
    },
  );
  test(
    'owned admission reserves synchronously against owner and ordinary root starts',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      final first = EquityCatalogService().runMerchantCatalogWrite(db, (
        w,
      ) async {
        entered.complete();
        await release.future;
        await save(w);
      });
      expect(
        () => EquityCatalogService().runMerchantCatalogWrite(db, save),
        throwsStateError,
      );
      expect(() => db.transaction(() async {}), throwsStateError);
      expect(() => db.executor.beginExclusive(), throwsStateError);
      await entered.future;
      release.complete();
      await first;
      await db.transaction(() async {});
    },
  );
  test(
    'escaped unused and duplicate catalog capabilities reject before prefs',
    () async {
      late MerchantCatalogWriter escaped;
      await EquityCatalogService().runMerchantCatalogWrite(db, (w) async {
        escaped = w;
      });
      expect(() => save(escaped), throwsStateError);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(key), isNull);
      await EquityCatalogService().runMerchantCatalogWrite(db, (w) async {
        await save(w);
        final before = prefs.getString(key);
        expect(
          () => w.save(
            1000,
            'duplicate',
            {},
            knownMerchants: {1000: 'duplicate'},
          ),
          throwsStateError,
        );
        expect(prefs.getString(key), before);
      });
    },
  );
  test(
    'owned token rejects foreign DB without consuming its valid claim',
    () async {
      final other = AppDatabase.test(NativeDatabase.memory());
      addTearDown(other.close);
      await db.runOwnedTopLevelTransaction((write) async {
        expect(() => write.claim(other), throwsStateError);
        write.claim(db);
        expect(() => write.claim(db), throwsStateError);
      });
    },
  );
  test('pending real executor open is counted before await', () async {
    final hold = _HoldOpen();
    final other = AppDatabase.test(NativeDatabase.memory().interceptWith(hold));
    addTearDown(other.close);
    final pending = other.customSelect('SELECT 1').get();
    await hold.entered.future;
    expect(
      () => EquityCatalogService().runMerchantCatalogWrite(other, save),
      throwsStateError,
    );
    hold.release.complete();
    await pending;
    await EquityCatalogService().runMerchantCatalogWrite(other, save);
  });
  test(
    'real BEGIN rejection releases scopes and owned reservation for retry',
    () async {
      late sqlite.Database raw;
      final other = AppDatabase.test(
        NativeDatabase.memory(
          setup: (d) {
            raw = d;
          },
        ),
      );
      addTearDown(other.close);
      await other.customSelect('SELECT 1').get();
      raw.execute('BEGIN TRANSACTION');
      await expectLater(
        EquityCatalogService().runMerchantCatalogWrite(other, save),
        throwsA(isA<sqlite.SqliteException>()),
      );
      raw.execute('ROLLBACK');
      await EquityCatalogService().runMerchantCatalogWrite(other, save);
    },
  );
  test('false/throw scope initialization releases idempotently', () async {
    final interceptor = _RejectOpen();
    final other = AppDatabase.test(
      NativeDatabase.memory().interceptWith(interceptor),
    );
    addTearDown(other.close);
    await other.customSelect('SELECT 1').get();
    for (final throwing in [false, true]) {
      final scope = other.executor.beginExclusive();
      interceptor.throwing = throwing;
      interceptor.reject = true;
      if (throwing) {
        await expectLater(scope.ensureOpen(other), throwsStateError);
      } else {
        expect(await scope.ensureOpen(other), isFalse);
      }
      interceptor.reject = false;
      await scope.close();
      await EquityCatalogService().runMerchantCatalogWrite(other, (_) async {});
    }
  });
  test(
    'arbitrary successful send Future cannot substitute for actual COMMIT',
    () async {
      final swallow = _SwallowCommit();
      final other = AppDatabase.test(
        NativeDatabase.memory().interceptWith(swallow),
      );
      addTearDown(other.close);
      await other.customSelect('SELECT 1').get();
      swallow.swallow = true;
      await expectLater(
        EquityCatalogService().runMerchantCatalogWrite(other, save),
        throwsStateError,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getString(key), isNull);
      swallow.swallow = false;
      await EquityCatalogService().runMerchantCatalogWrite(other, save);
    },
  );
  test('shared native graph cannot acquire a second DB owner', () async {
    final native = NativeDatabase.memory();
    final a = AppDatabase.test(native), b = AppDatabase.test(native);
    addTearDown(a.close);
    addTearDown(b.close);
    await a.customSelect('SELECT 1').get();
    final scope = a.executor.beginTransaction();
    Future<void>? attempted;
    var rejected = false;
    try {
      attempted = EquityCatalogService().runMerchantCatalogWrite(
        b,
        (_) async {},
      );
    } on StateError {
      rejected = true;
    }
    await scope.rollback();
    await attempted;
    expect(rejected, isTrue);
  });
  test(
    'corrupt pre-existing catalog fails closed without erasing it',
    () async {
      // 持久化目录里是非法 JSON（模拟损坏数据）。before 快照改走 writer
      // 串行读 cache（不再 reload store），损坏数据在 _idCatalogs 解析时
      // 抛 FormatException fail-closed，且不抹掉已持久化的原始字节。
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, 'before');
      await expectLater(
        EquityCatalogService().runMerchantCatalogWrite(db, save),
        throwsFormatException,
      );
      await prefs.reload();
      expect(prefs.getString(key), 'before');
    },
  );
  for (final throwing in [false, true]) {
    test(
      'compensation failure is explicit, never atomic success throwing=$throwing',
      () async {
        final prefs = await SharedPreferences.getInstance();
        final store = _CompensationFailure(
          await SharedPreferencesStorePlatform.instance.getAll(),
          throwing,
        );
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        await expectLater(
          EquityCatalogService().runMerchantCatalogWrite(db, (w) async {
            await db
                .into(db.merchants)
                .insert(
                  MerchantsCompanion.insert(
                    name: 'rolled-back',
                    category: 'test',
                  ),
                );
            await save(w);
            throw StateError('body failure');
          }),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'explicit compensation error',
              contains('回滚失败'),
            ),
          ),
        );
        expect(
          await (db.select(
            db.merchants,
          )..where((m) => m.name.equals('rolled-back'))).get(),
          isEmpty,
        );
        await prefs.reload();
        expect(prefs.getString(key), contains('owned'));
      },
    );
  }
  test(
    'owned result waits for real COMMIT and writer expires before finalization',
    () async {
      final hold = _HoldCommit();
      final other = AppDatabase.test(
        NativeDatabase.memory().interceptWith(hold),
      );
      addTearDown(other.close);
      await other.customSelect('SELECT 1').get();
      hold.hold = true;
      var returned = false;
      late MerchantCatalogWriter escaped;
      final pending = EquityCatalogService()
          .runMerchantCatalogWrite(other, (w) async {
            escaped = w;
          })
          .then((_) {
            returned = true;
          });
      await hold.entered.future;
      expect(returned, isFalse);
      expect(() => save(escaped), throwsStateError);
      hold.release.complete();
      await pending;
      expect(returned, isTrue);
    },
  );
  test('fresh unopened supported DB permits top-level catalog write', () async {
    final other = AppDatabase.test(NativeDatabase.memory());
    addTearDown(other.close);
    await EquityCatalogService().runMerchantCatalogWrite(other, save);
  });
  test('unsupported executor shape rejects before open and callback', () async {
    final check = _OpenCounter();
    final QueryExecutor native = NativeDatabase.memory();
    final other = AppDatabase.test(native.interceptWith(check));
    addTearDown(other.close);
    var called = false;
    expect(
      () => EquityCatalogService().runMerchantCatalogWrite(other, (_) async {
        called = true;
      }),
      throwsStateError,
    );
    expect(check.opens, 0);
    expect(called, isFalse);
  });
  test(
    'normal noncatalog concurrent transactions keep scheduler semantics',
    () async {
      await Future.wait(
        List.generate(
          3,
          (i) => db.transaction(() async {
            await db.customSelect('SELECT 1').get();
          }),
        ),
      );
      await EquityCatalogService().runMerchantCatalogWrite(db, save);
    },
  );
}

class _CompensationFailure extends InMemorySharedPreferencesStore {
  _CompensationFailure(super.data, this.throwing)
    : super.withData();
  final bool throwing;
  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.merchant_equity_catalogs_by_id') {
      if (throwing) throw StateError('compensation remove failed');
      return false;
    }
    return super.remove(key);
  }
}

class _HoldCommit extends QueryInterceptor {
  bool hold = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> commitTransaction(TransactionExecutor e) async {
    if (hold) {
      entered.complete();
      await release.future;
    }
    await e.send();
  }
}

class _OpenCounter extends QueryInterceptor {
  int opens = 0;
  @override
  Future<bool> ensureOpen(QueryExecutor e, QueryExecutorUser u) {
    opens++;
    return e.ensureOpen(u);
  }
}

class _HoldOpen extends QueryInterceptor {
  final entered = Completer<void>(), release = Completer<void>();
  bool held = false;
  @override
  Future<bool> ensureOpen(QueryExecutor e, QueryExecutorUser u) async {
    if (!held) {
      held = true;
      entered.complete();
      await release.future;
    }
    return e.ensureOpen(u);
  }
}

class _RejectOpen extends QueryInterceptor {
  bool reject = false, throwing = false;
  @override
  Future<bool> ensureOpen(QueryExecutor e, QueryExecutorUser u) {
    if (reject) {
      if (throwing) throw StateError('open rejected');
      return Future.value(false);
    }
    return e.ensureOpen(u);
  }
}

class _SwallowCommit extends QueryInterceptor {
  bool swallow = false;
  @override
  Future<void> commitTransaction(TransactionExecutor e) =>
      swallow ? Future.value() : e.send();
}

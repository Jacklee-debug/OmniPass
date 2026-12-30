import 'dart:convert';
import 'support/catalog_write.dart';
import 'dart:typed_data';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

Future<String> snapshot(AppDatabase db) async {
  final data = <String, Object?>{};
  for (final t in db.allTables) {
    data[t.actualTableName] =
        (await db
                .customSelect(
                  'SELECT * FROM "${t.actualTableName}" ORDER BY rowid',
                )
                .get())
            .map((r) => r.data)
            .toList();
  }
  data['sqlite_sequence'] =
      (await db
              .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
              .get())
          .map((r) => r.data)
          .toList();
  return jsonEncode(
    data,
    toEncodable: (o) => o is Uint8List ? o.toList() : o.toString(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    await service.getAllMerchants();
  });
  tearDown(() async {
    await db.close();
  });
  for (final mode in ['commit', 'body-throw', 'veto']) {
    test(
      'DATA11 nested wrapper rejects before invoking SQL/prefs action $mode',
      () async {
        final before = await snapshot(db),
            prefs = await SharedPreferences.getInstance();
        final old = prefs.getString('merchant_equity_catalogs_by_id');
        var called = false, rejected = false;
        Object? outerError;
        final epoch = CommitAdmissionEpoch();
        try {
          await db.transaction(() async {
            await db.requireCommitAdmission(
              CommitAdmissionGuard(
                leases: [epoch.capture(epoch.value)],
                ranges: [],
                invalidLease: StateError('outer-veto'),
                invalidTime: StateError('unused'),
              ),
            );
            try {
              await EquityCatalogService().runMerchantCatalogWrite(
                db,
                (writer) => db.transaction(() async {
                  called = true;
                  final id = await service.insertMerchant(
                    MerchantsCompanion.insert(
                      name: 'nested-escaped',
                      category: 'test',
                    ),
                  );
                  await writer.save(
                    id,
                    'nested-escaped',
                    {},
                    knownMerchants: {id: 'nested-escaped'},
                  );
                }),
              );
            } on StateError {
              rejected = true;
            }
            if (mode == 'body-throw') throw StateError('outer-body');
            if (mode == 'veto') epoch.invalidate();
          });
        } catch (e) {
          outerError = e;
        }
        expect(
          rejected,
          isTrue,
          reason: 'unsupported ambient transaction is explicit',
        );
        expect(
          called,
          isFalse,
          reason: 'reject before any callback SQL or prefs publication',
        );
        if (mode == 'commit') {
          expect(outerError, isNull);
        } else {
          expect(outerError, isStateError);
        }
        expect(await snapshot(db), before);
        await prefs.reload();
        expect(prefs.getString('merchant_equity_catalogs_by_id'), old);
      },
    );
  }
  test(
    'DATA11 exclusive scope cannot hide an outer catalog transaction',
    () async {
      final before = await snapshot(db);
      var called = false, rejected = false;
      await db.transaction(() async {
        await db.exclusively(() async {
          try {
            await EquityCatalogService().runMerchantCatalogWrite(db, (_) async {
              called = true;
            });
          } on StateError {
            rejected = true;
          }
        });
      });
      expect(rejected, isTrue);
      expect(called, isFalse);
      expect(await snapshot(db), before);
    },
    timeout: const Timeout(Duration(seconds: 5)),
  );
  test(
    'DATA11 direct catalog save in caller transaction rejects before prefs',
    () async {
      final before = await snapshot(db),
          prefs = await SharedPreferences.getInstance();
      var rejected = false;
      await db.transaction(() async {
        try {
          await saveCatalogFixture(
            db,
            50,
            'direct-nested',
            {},
            knownMerchants: {50: 'direct-nested'},
          );
        } on StateError {
          rejected = true;
        }
      });
      expect(rejected, isTrue);
      expect(await snapshot(db), before);
      await prefs.reload();
      expect(prefs.getString('merchant_equity_catalogs_by_id'), isNull);
    },
  );
  for (final failure in [false, true]) {
    test(
      'DATA11 top-level actual UI callback shape remains atomic bodyFailure=$failure',
      () async {
        final before = await snapshot(db),
            prefs = await SharedPreferences.getInstance();
        Object? error;
        try {
          await EquityCatalogService().runMerchantCatalogWrite(
            db,
            (writer) => db.transaction(() async {
              final id = await service.insertMerchant(
                MerchantsCompanion.insert(name: 'top-level', category: 'test'),
              );
              await writer.save(
                id,
                'top-level',
                {},
                knownMerchants: {id: 'top-level'},
              );
              if (failure) throw StateError('synthetic-body-failure');
            }),
          );
        } catch (e) {
          error = e;
        }
        await prefs.reload();
        if (failure) {
          expect(error, isStateError);
          expect(await snapshot(db), before);
          expect(prefs.getString('merchant_equity_catalogs_by_id'), isNull);
        } else {
          expect(error, isNull);
          expect(
            (await service.getAllMerchants()).any((m) => m.name == 'top-level'),
            isTrue,
          );
          expect(
            prefs.getString('merchant_equity_catalogs_by_id'),
            contains('top-level'),
          );
        }
      },
    );
  }
  test(
    'DATA11 real deferred FK COMMIT refusal compensates prefs and SQL',
    () async {
      await db.customStatement(
        'CREATE TABLE audit_parent(id INTEGER PRIMARY KEY)',
      );
      await db.customStatement(
        'CREATE TABLE audit_child(id INTEGER REFERENCES audit_parent(id) DEFERRABLE INITIALLY DEFERRED)',
      );
      await db.customStatement(
        'CREATE TRIGGER audit_defer AFTER INSERT ON merchants BEGIN INSERT INTO audit_child(id) VALUES(42); END',
      );
      final before = await snapshot(db),
          prefs = await SharedPreferences.getInstance();
      await expectLater(
        EquityCatalogService().runMerchantCatalogWrite(
          db,
          (writer) => db.transaction(() async {
            final id = await service.insertMerchant(
              MerchantsCompanion.insert(
                name: 'commit-refused',
                category: 'test',
              ),
            );
            await writer.save(
              id,
              'commit-refused',
              {},
              knownMerchants: {id: 'commit-refused'},
            );
          }),
        ),
        throwsA(
          isA<sqlite.SqliteException>().having(
            (e) => e.message,
            'durable COMMIT refusal',
            contains('FOREIGN KEY'),
          ),
        ),
      );
      expect(await snapshot(db), before);
      expect(await db.customSelect('SELECT * FROM audit_child').get(), isEmpty);
      await prefs.reload();
      expect(prefs.getString('merchant_equity_catalogs_by_id'), isNull);
    },
  );
}

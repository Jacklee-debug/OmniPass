// ignore_for_file: avoid_print
import 'dart:async';
import 'support/catalog_write.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() => db.close());
  test(
    'masked ambient wrapper must not mistake nested RELEASE for COMMIT',
    () async {
      var rejected = false, published = false;
      await expectLater(
        db.transaction(() async {
          // Capture the real scoped engine before a caller-owned Zone shadows Drift.
          // ignore: invalid_use_of_internal_member
          final outerEngine = db.resolvedEngine;
          await runZoned(() async {
            try {
              await EquityCatalogService().runMerchantCatalogWrite(
                db,
                (writer) => outerEngine.transaction(() async {
                  final id = await db
                      .into(db.merchants)
                      .insert(
                        MerchantsCompanion.insert(
                          name: 'nested-release',
                          category: 'test',
                        ),
                      );
                  await writer.save(
                    id,
                    'nested-release',
                    {},
                    knownMerchants: {id: 'nested-release'},
                  );
                }),
              );
              published = true;
            } on StateError {
              rejected = true;
            }
          }, zoneValues: {#DatabaseConnectionUser: null});
          throw StateError('synthetic outer rollback');
        }),
        throwsStateError,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final persisted = prefs.getString('merchant_equity_catalogs_by_id');
      final rows = await (db.select(
        db.merchants,
      )..where((t) => t.name.equals('nested-release'))).get();
      print(
        'RELEASE_WITNESS rejected=$rejected wrapperReturned=$published sqlRows=${rows.length} persisted=$persisted',
      );
      expect(rejected, isTrue);
      expect(persisted, isNull);
      expect(rows, isEmpty);
    },
  );
  for (final wrapper in [false, true]) {
    test(
      'masked ambient scope must reject before catalog publication wrapper=$wrapper',
      () async {
        var called = false, rejected = false;
        await expectLater(
          db.transaction(() async {
            await db
                .into(db.merchants)
                .insert(
                  MerchantsCompanion.insert(
                    name: 'rollback-me',
                    category: 'test',
                  ),
                );
            await runZoned(() async {
              try {
                Future<void> save() async {
                  called = true;
                  await saveCatalogFixture(
                    db,
                    98765,
                    'escaped-pref',
                    {},
                    knownMerchants: {98765: 'escaped-pref'},
                  );
                }

                if (wrapper) {
                  await EquityCatalogService().runMerchantCatalogWrite(
                    db,
                    (_) => save(),
                  );
                } else {
                  await save();
                }
              } on StateError {
                rejected = true;
              }
            }, zoneValues: {#DatabaseConnectionUser: null});
            throw StateError('synthetic outer rollback');
          }),
          throwsStateError,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final persisted = prefs.getString('merchant_equity_catalogs_by_id');
        final sql = await (db.select(
          db.merchants,
        )..where((t) => t.name.equals('rollback-me'))).get();
        print(
          'ZONE_WITNESS wrapper=$wrapper rejected=$rejected actionCalled=$called sqlRows=${sql.length} persisted=$persisted',
        );
        expect(
          rejected,
          isTrue,
          reason:
              'existing outer transaction must reject even if ambient symbol is shadowed',
        );
        expect(persisted, isNull);
        expect(sql, isEmpty);
      },
    );
  }
}

import 'dart:convert';
import 'support/historical_transfer_fixture.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'complete business JSON excludes trust; every injected security table and field rejects atomically',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      await service.createPointsAsset(
        platformId: 1,
        name: 'business-only',
        initialPoints: 10,
      );
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES ('A',1,'suspended',NULL)",
      );
      final text = await service.exportToJson();
      final doc = jsonDecode(text) as Map<String, dynamic>;
      expect(
        (doc['tables'] as Map).keys.where(
          (k) => k.toString().startsWith('trust_'),
        ),
        isEmpty,
      );
      expect(text, isNot(contains('auth_generation')));
      final security = [
        ...db.allTables
            .map((t) => t.actualTableName)
            .where((n) => n.startsWith('trust_')),
        'users',
        'device_links',
        'pairing_keys',
        'state_digest',
        'install_id',
        'key_ref',
        'authority_epoch',
        'revocation_epoch',
        'process_lease',
        'secure_anchor',
      ];
      final before = await allRows(db);
      for (final key in security) {
        for (final atRoot in [true, false]) {
          final injected = jsonDecode(text) as Map<String, dynamic>;
          (atRoot
                  ? injected
                  : injected['tables'] as Map<String, dynamic>)[key] =
              [];
          await expectLater(
            service.importFromJson(jsonEncode(injected)),
            throwsFormatException,
            reason: key,
          );
          expect(await allRows(db), before, reason: key);
        }
      }
      // The additive trust schema must not reject the already-approved business14 format.
      useHistoricalTransferSchema(doc, 14);
      final target = AssetService(db, currentUserId: () async => 'B');
      expect(await target.importFromJson(jsonEncode(doc)), 1);
      expect(
        (await db.customSelect('SELECT * FROM trust_account_fences').get())
            .length,
        1,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_owners').get(),
        isEmpty,
      );
    },
  );
}

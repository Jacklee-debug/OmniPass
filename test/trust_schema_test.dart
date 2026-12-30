import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'new trust namespace tables are empty and legacy links not claimed',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement(
        "INSERT INTO device_links(id,device_name,device_pubkey,wrapped_unlock_key,token_hash) VALUES ('old','old','old','old','old')",
      );
      for (final table in [
        'trust_account_fences',
        'trust_owners',
        'trust_devices',
        'trust_remote_credentials',
        'trust_login_challenges',
        'trust_grant_receipts',
        'trust_tombstones',
        'trust_mutations',
      ]) {
        expect(await db.customSelect('SELECT * FROM $table').get(), isEmpty);
      }
      expect(
        (await db.customSelect('SELECT * FROM device_links').get()).length,
        1,
      );
      expect(
        (await db.customSelect('PRAGMA foreign_keys').getSingle())
            .data
            .values
            .single,
        1,
      );
    },
  );
  test(
    'schema14 actual migration COMMIT failure rolls all trust DDL back and retries without duplicates',
    () async {
      final raw = sqlite.sqlite3.openInMemory();
      var db = AppDatabase.test(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await db.customStatement('SELECT 1');
      await db.customStatement(
        "INSERT INTO device_links(id,device_name,device_pubkey,wrapped_unlock_key,token_hash) "
        "VALUES ('old','old','old','old','old')",
      );
      await db.close();
      raw.execute('PRAGMA foreign_keys=OFF');
      final names = raw
          .select(
            "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'trust_%'",
          )
          .map((r) => r['name'] as String)
          .toList();
      for (final name in names) {
        raw.execute('DROP TABLE $name');
      }
      raw.execute('DROP TABLE IF EXISTS asset_transfer_receipts');
      raw.execute('PRAGMA user_version=14');
      expect(
        raw.select("SELECT name FROM sqlite_master WHERE name LIKE 'trust_%'"),
        isEmpty,
      );
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE type='index' "
          "AND name LIKE 'trust_%'",
        ),
        isEmpty,
      );
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name='asset_transfer_receipts'",
        ),
        isEmpty,
      );
      final before = raw
          .select('SELECT type,name,sql FROM sqlite_master ORDER BY name')
          .map((r) => Map<String, Object?>.from(r))
          .toList();
      var commits = 0;
      raw.commitFilter = () {
        commits++;
        return false;
      };
      db = AppDatabase.test(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await expectLater(
        db.customSelect('SELECT * FROM trust_owners').get(),
        throwsA(
          predicate<Object>((e) => e.toString().contains('COMMIT TRANSACTION')),
        ),
      );
      await db.close();
      raw.commitFilter = null;
      expect(commits, 1);
      expect(raw.select('PRAGMA user_version').single.values.single, 14);
      expect(
        raw
            .select('SELECT type,name,sql FROM sqlite_master ORDER BY name')
            .map((r) => Map<String, Object?>.from(r))
            .toList(),
        before,
      );
      // Rollback must undo receipt DDL too and leave old rows untouched.
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name='asset_transfer_receipts'",
        ),
        isEmpty,
      );
      expect(
        raw.select("SELECT * FROM device_links WHERE id='old'"),
        hasLength(1),
      );
      db = AppDatabase.test(NativeDatabase.opened(raw));
      addTearDown(db.close);
      expect(
        await db.customSelect('SELECT * FROM trust_owners').get(),
        isEmpty,
      );
      expect(
        (await db
            .customSelect(
              "SELECT * FROM sqlite_master WHERE type='table' AND name LIKE 'trust_%'",
            )
            .get()),
        hasLength(8),
      );
      // The retry lands on the current destination version and creates the
      // v16 receipt table exactly once.
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        AppDatabase.schemaVersionValue,
      );
      expect(
        (await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type='table' "
              "AND name='asset_transfer_receipts'",
            )
            .get()),
        hasLength(1),
      );
      expect(
        (await db.customSelect('SELECT * FROM asset_transfer_receipts').get()),
        isEmpty,
      );
      expect(
        (await db
            .customSelect("SELECT * FROM device_links WHERE id='old'")
            .get()),
        hasLength(1),
      );
    },
  );
  test(
    'genuine physical schema14 upgrades empty trust tables without claiming legacy links',
    () async {
      final raw = sqlite.sqlite3.openInMemory();
      var db = AppDatabase.test(
        NativeDatabase.opened(raw, closeUnderlyingOnClose: false),
      );
      await db.customStatement(
        "INSERT INTO device_links(id,device_name,device_pubkey,wrapped_unlock_key,token_hash) VALUES ('old','old','old','old','old')",
      );
      await db.close();
      raw.execute('PRAGMA foreign_keys=OFF');
      final names = raw
          .select(
            "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'trust_%'",
          )
          .map((r) => r['name'] as String)
          .toList();
      for (final name in names) {
        raw.execute('DROP TABLE $name');
      }
      raw.execute('DROP TABLE IF EXISTS asset_transfer_receipts');
      raw.execute('PRAGMA user_version=14');
      expect(
        raw.select("SELECT name FROM sqlite_master WHERE name LIKE 'trust_%'"),
        isEmpty,
      );
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name='asset_transfer_receipts'",
        ),
        isEmpty,
      );
      db = AppDatabase.test(NativeDatabase.opened(raw));
      addTearDown(db.close);
      expect(
        await db.customSelect('SELECT * FROM trust_owners').get(),
        isEmpty,
      );
      expect(
        await db.customSelect('SELECT * FROM device_links').get(),
        hasLength(1),
      );
      // The upgrade destination is the current schema version, not the
      // historical v15 milestone that first introduced the trust namespace.
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        AppDatabase.schemaVersionValue,
      );
      expect(
        (await db.customSelect('SELECT * FROM asset_transfer_receipts').get()),
        isEmpty,
      );
      final receiptColumns = await db
          .customSelect('PRAGMA table_info(asset_transfer_receipts)')
          .get();
      expect(
        receiptColumns.map((r) => r.data['name']),
        containsAll([
          'operation_id',
          'user_id',
          'source_version',
          'source_schema',
          'source_digest',
          'counts_json',
          'created_at',
        ]),
      );
      final indexes = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'trust_%'",
          )
          .get();
      expect(
        indexes.map((r) => r.data['name']),
        containsAll(['trust_one_target', 'trust_one_pending_login']),
      );
    },
  );
}

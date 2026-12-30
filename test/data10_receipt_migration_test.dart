import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'support/temp_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'DATA10 genuine schema15 upgrades internal receipt without losing rows',
    () async {
      final dir = await createTestDirectory('data10-receipt-migration-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/synthetic.db');
      final seed = AppDatabase.test(NativeDatabase(file));
      await seed.customStatement(
        "INSERT INTO tag(user_id,name) VALUES('synthetic','preserved')",
      );
      await seed.close();
      final raw = sqlite.sqlite3.open(file.path);
      // The sole v16 layout addition is this table. Remove it to reconstruct
      // the actual complete v15 physical schema, not only its version number.
      raw.execute('DROP TABLE IF EXISTS asset_transfer_receipts');
      raw.execute('PRAGMA user_version=15');
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name='asset_transfer_receipts'",
        ),
        isEmpty,
      );
      final before = raw
          .select('SELECT * FROM tag')
          .map((r) => Map<String, Object?>.from(r))
          .toList();
      raw.close();
      final upgraded = AppDatabase.test(NativeDatabase(file));
      try {
        expect(
          (await upgraded
              .customSelect('SELECT * FROM asset_transfer_receipts')
              .get()),
          isEmpty,
        );
        expect(
          (await upgraded.customSelect('PRAGMA user_version').getSingle())
              .data
              .values
              .single,
          AppDatabase.schemaVersionValue,
        );
        expect(
          (await upgraded.customSelect('SELECT * FROM tag').get())
              .map((r) => r.data)
              .toList(),
          before,
        );
      } finally {
        await upgraded.close();
      }
    },
  );
}

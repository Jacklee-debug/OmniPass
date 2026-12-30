import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  late AppDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase.test(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('tag reads and inserts are scoped to the active account', () async {
    final tagId = await db.insertTag(
      TagCompanion.insert(userId: 'account-b', name: 'Private tag'),
      userId: 'account-a',
    );

    final ownerTags = await db.getAllTags(userId: 'account-a');
    final otherTags = await db.getAllTags(userId: 'account-b');

    expect(ownerTags.map((tag) => tag.id), [tagId]);
    expect(ownerTags.single.userId, 'account-a');
    expect(otherTags, isEmpty);
  });

  test('a tag cannot be attached to or read through another account asset',
      () async {
    final now = DateTime.now();
    final assetId = await db.insertAsset(AssetBaseCompanion(
      userId: const Value('account-a'),
      name: const Value('Account A asset'),
      platformId: const Value(1),
      assetType: const Value('points'),
      categoryId: const Value('travel'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    final foreignTagId = await db.insertTag(
      TagCompanion.insert(userId: 'account-b', name: 'Account B tag'),
      userId: 'account-b',
    );

    await expectLater(
      db.assignTag(assetId, foreignTagId, userId: 'account-a'),
      throwsA(isA<StateError>()),
    );
    expect(await db.getTagsForAsset(assetId, userId: 'account-b'), isEmpty);
  });

  test('schema v3 integer tag owners migrate to the legacy string owner',
      () async {
    final tempDir = await Directory.current.createTemp('.omnipass-tag-v3-');
    final file = File('${tempDir.path}/database.sqlite');
    final oldDatabase = AppDatabase.test(NativeDatabase(file));
    await oldDatabase.insertTag(
      TagCompanion.insert(userId: 'legacy', name: 'Legacy tag'),
      userId: 'legacy',
    );
    await oldDatabase.close();

    final rawDatabase = sqlite.sqlite3.open(file.path);
    rawDatabase.execute('ALTER TABLE tag RENAME TO tag_current');
    rawDatabase.execute('''
      CREATE TABLE tag (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        color TEXT NOT NULL DEFAULT '#4A90D9',
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');
    rawDatabase.execute('''
      INSERT INTO tag (id, user_id, name, color, sort_order, created_at)
      SELECT id, 1, name, color, sort_order, created_at FROM tag_current
    ''');
    rawDatabase.execute('DROP TABLE tag_current');
    // The tag-owner fixture changes one historical seam, but must not leave a
    // v13-only column present when exercising the v3-to-current upgrade.
    rawDatabase.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
    expect(
      rawDatabase.select('PRAGMA table_info(asset_base)').map((row) => row['name']),
      isNot(contains('items_authoritative')),
    );
    rawDatabase.execute('PRAGMA user_version = 3');
    rawDatabase.close();

    final migratedDatabase = AppDatabase.test(NativeDatabase(file));
    try {
      final tags = await migratedDatabase.getAllTags(userId: 'legacy');
      expect(tags.map((tag) => tag.name), ['Legacy tag']);
    } finally {
      await migratedDatabase.close();
      await tempDir.delete(recursive: true);
    }
  });
}

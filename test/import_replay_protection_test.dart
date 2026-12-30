import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;
import 'support/temp_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService source, target;
  late String document;
  late Directory stage;
  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    source = AssetService(db, currentUserId: () async => 'A');
    target = AssetService(db, currentUserId: () async => 'B');
    await source.createStoredValueAsset(
      platformId: 1,
      name: 'source',
      initialBalance: 100,
    );
    document = await source.exportToJson();
    stage = await createTestDirectory('import-replay-');
  });
  tearDown(() async {
    await db.close();
    await stage.delete(recursive: true);
  });
  Future<AssetFileTransferResult> streamed(AssetService service) =>
      service.importFromJsonStream(
        Stream.value(utf8.encode(document)),
        stagingRoot: stage,
      );

  test(
    'same string twice returns original count with no additional writes',
    () async {
      expect(await target.importFromJson(document), 1);
      final before = await allRows(db);
      expect(await target.importFromJson(document), 1);
      expect(await allRows(db), before);
    },
  );
  for (final stringFirst in [true, false]) {
    test(
      'string and stream share the same persistent replay receipt ($stringFirst)',
      () async {
        if (stringFirst) {
          await target.importFromJson(document);
        } else {
          await streamed(target);
        }
        final before = await allRows(db);
        final receipt =
            (await db.select(db.assetTransferReceipts).get()).single;
        final replay = await streamed(target);
        expect(replay.operationId, receipt.operationId);
        expect(replay.assetCount, 1);
        expect(replay.alreadyImported, isTrue);
        expect(await target.importFromJson(document), 1);
        expect(await allRows(db), before);
      },
    );
  }
  test('concurrent services import the same bytes only once', () async {
    final second = AssetService(db, currentUserId: () async => 'B');
    expect(
      await Future.wait([
        target.importFromJson(document),
        second.importFromJson(document),
      ]),
      [1, 1],
    );
    expect(await target.getAllAssetsWithPlatform(), hasLength(1));
    expect(await db.select(db.assetTransferReceipts).get(), hasLength(1));
  });
  test(
    'a different file into a nonempty owner rejects without touching data',
    () async {
      await target.createStoredValueAsset(platformId: 1, name: 'keep');
      final before = await allRows(db);
      await expectLater(
        target.importFromJson(document),
        throwsA(isA<AssetImportTargetNotEmpty>()),
      );
      await expectLater(
        streamed(target),
        throwsA(isA<AssetImportTargetNotEmpty>()),
      );
      expect(await allRows(db), before);
    },
  );
  test('a hidden soft-deleted asset still makes the owner nonempty', () async {
    final id = await target.createStoredValueAsset(
      platformId: 1,
      name: 'hidden',
    );
    await target.deleteAsset(id);
    expect(await target.getAllAssetsWithPlatform(), isEmpty);
    await expectLater(
      target.importFromJson(document),
      throwsA(isA<AssetImportTargetNotEmpty>()),
    );
  });
  test(
    'replaying after later deletion does not resurrect the imported asset',
    () async {
      await target.importFromJson(document);
      final id = (await target.getAllAssetsWithPlatform()).single.asset.id;
      await target.deleteAsset(id);
      final before = await allRows(db);
      expect(await target.importFromJson(document), 1);
      expect(await allRows(db), before);
      expect(await target.getAllAssetsWithPlatform(), isEmpty);
    },
  );
  test(
    'receipt insertion failure rolls back graph and sequence and remains retryable',
    () async {
      await db.customStatement(
        "CREATE TRIGGER reject_import_receipt BEFORE INSERT ON asset_transfer_receipts BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final before = await allRows(db);
      await expectLater(target.importFromJson(document), throwsA(anything));
      expect(await allRows(db), before);
      await db.customStatement('DROP TRIGGER reject_import_receipt');
      expect(await target.importFromJson(document), 1);
    },
  );
  test('another owner can independently import the same file', () async {
    await target.importFromJson(document);
    final other = AssetService(db, currentUserId: () async => 'C');
    expect(await other.importFromJson(document), 1);
    expect(await other.getAllAssetsWithPlatform(), hasLength(1));
    expect(await db.select(db.assetTransferReceipts).get(), hasLength(2));
  });

  test(
    'string import binds private dictionaries to the target owner',
    () async {
      await target.importFromJson(document);
      final merchant =
          (await target.getAllAssetsWithPlatform()).single.merchant!;
      expect(merchant.userId, 'B');
      final other = AssetService(db, currentUserId: () async => 'C');
      expect(
        (await other.getAllMerchants()).any((m) => m.id == merchant.id),
        isFalse,
      );
    },
  );
  test('outer transaction is rejected before importing', () async {
    final before = await allRows(db);
    await expectLater(
      db.transaction(() => target.importFromJson(document)),
      throwsStateError,
    );
    expect(await allRows(db), before);
  });
}

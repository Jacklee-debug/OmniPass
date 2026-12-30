import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());
  test(
    'DATA08 UI mileage and historical miles both roundtrip without rewriting',
    () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'UI mileage',
      );
      for (final type in ['mileage', 'miles']) {
        await service.addItem(
          assetId: id,
          itemType: type,
          name: type,
          unit: '里程',
          current: 500,
        );
      }
      final doc = await service.exportToJson();
      final target = AssetService(db, currentUserId: () async => 'B');
      expect(await target.importFromJson(doc), 1);
      final rows = await db
          .customSelect(
            'SELECT item_type, current FROM asset_items ORDER BY id',
          )
          .get();
      expect(rows.map((r) => r.read<String>('item_type')), [
        'mileage',
        'miles',
        'mileage',
        'miles',
      ]);
      expect(rows.map((r) => r.read<double>('current')), everyElement(500));
    },
  );
  test(
    'DATA07 signed balance current survives whole-account JSON without relaxing points',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'owed',
      );
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'owed',
        current: -25,
      );
      final doc = await service.exportToJson();
      final target = AssetService(db, currentUserId: () async => 'B');
      expect(await target.importFromJson(doc), 1);
      final items = await db
          .customSelect(
            "SELECT current FROM asset_items WHERE item_type='balance'",
          )
          .get();
      expect(items.map((r) => r.read<double>('current')), everyElement(-25));
      final forged = jsonDecode(doc) as Map<String, dynamic>;
      forged['tables']['asset_items'][0]['item_type'] = 'points';
      await expectLater(
        service.importFromJson(jsonEncode(forged)),
        throwsFormatException,
      );
      forged['tables']['asset_items'][0]['item_type'] = 'balance';
      forged['tables']['asset_items'][0]['baseline'] = -1;
      await expectLater(
        service.importFromJson(jsonEncode(forged)),
        throwsFormatException,
      );
    },
  );
}

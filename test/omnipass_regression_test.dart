import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  late AppDatabase db;
  late AssetService service;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'user-a');
  });

  tearDown(() async {
    await db.close();
  });

  test('JSON export preserves the custom asset name', () async {
    await service.createPointsAsset(
      platformId: 1,
      name: 'My travel points',
      initialPoints: 1200,
    );

    final document =
        jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
    expect(document['format'], 'omnipass-assets');
    expect(document['version'], 2);
    final rows = document['tables']['asset_base'] as List<dynamic>;
    expect(rows.single['name'], 'My travel points');
    final merchant = (document['tables']['merchants'] as List<dynamic>).single;
    expect(rows.single['platform_id'], merchant['id']);
  });

  test(
    'CSV import creates an owned asset and ignores the source database ID',
    () async {
      const csv =
          'ID,名称,平台,分类,类型,卡号,余额,单位,状态,到期日期,创建时间\n'
          '999,"My, ""quoted"" points","Sample Platform",travel,points,,1200,积分,active,,2025-01-01 00:00';

      final importedCount = await service.importFromCsv(csv);

      expect(importedCount, 1);
      final assets = await service.getAllAssetsWithPlatform();
      expect(assets, hasLength(1));
      expect(assets.single.asset.id, isNot(999));
      expect(assets.single.asset.userId, 'user-a');
      expect(assets.single.asset.name, 'My, "quoted" points');
      expect(assets.single.merchant?.name, 'Sample Platform');
    },
  );

  test('CSV import rolls back every row when a later row is invalid', () async {
    const csv =
        'ID,名称,平台,分类,类型,卡号,余额,单位,状态,到期日期,创建时间\n'
        '1,Valid points,Sample Platform,travel,points,,10,积分,active,,\n'
        '2,Invalid asset,Sample Platform,travel,unknown,,10,积分,active,,';

    await expectLater(service.importFromCsv(csv), throwsFormatException);

    expect(await service.getAllAssetsWithPlatform(), isEmpty);
  });

  test('assets are private to the account that created them', () async {
    final userBService = AssetService(db, currentUserId: () async => 'user-b');
    final userAAssetId = await service.createPointsAsset(
      platformId: 1,
      name: 'A private asset',
      initialPoints: 100,
    );
    final userBAssetId = await userBService.createPointsAsset(
      platformId: 1,
      name: 'B private asset',
      initialPoints: 200,
    );

    final userAAssets = await service.getAllAssetsWithPlatform();
    final userBAssets = await userBService.getAllAssetsWithPlatform();
    expect(userAAssets.map((item) => item.asset.id), [userAAssetId]);
    expect(userBAssets.map((item) => item.asset.id), [userBAssetId]);
    expect(await userBService.getAssetDetail(userAAssetId), isNull);
  });
}

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/merchant_type_repair.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 修订版把预置商户从 119 家收缩到 85 家：老库里被删掉的预置不能留成第二份，
/// 但也不能把用户已录的权益变成孤儿。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同义项并入、无引用下线、在用保留、自建不动', () async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final dir = await Directory.systemTemp.createTemp('repair-retire-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final groceryType = (await db.getAllPlatformCategories('u')).firstWhere(
      (c) => c.name == '超市便利',
    );
    final foodType = (await db.getAllPlatformCategories('u')).firstWhere(
      (c) => c.name == '餐饮',
    );

    // 老库遗留：盒马鲜生（修订版改名成「盒马」）
    final hemaXian = await db.into(db.merchants).insert(
          MerchantsCompanion.insert(
            name: '盒马鲜生',
            category: 'retail',
            platformCategoryId: Value(groceryType.id),
            createdAt: Value(DateTime(2026, 1, 1)),
            updatedAt: Value(DateTime(2026, 1, 1)),
          ),
        );
    // 老库遗留：海底捞（修订版整条删除，且没人用过）
    final haidilao = await db.into(db.merchants).insert(
          MerchantsCompanion.insert(
            name: '海底捞',
            category: 'retail',
            platformCategoryId: Value(foodType.id),
            createdAt: Value(DateTime(2026, 1, 1)),
            updatedAt: Value(DateTime(2026, 1, 1)),
          ),
        );
    // 老库遗留：Azure（修订版统一叫「Microsoft Azure」）
    final azure = await db.into(db.merchants).insert(
          MerchantsCompanion.insert(
            name: 'Azure',
            category: 'tools',
            platformCategoryId: Value(groceryType.id),
            createdAt: Value(DateTime(2026, 1, 1)),
            updatedAt: Value(DateTime(2026, 1, 1)),
          ),
        );
    // 老库遗留：被权益引用的已删预置（不能下线）
    final usedRetired = await db.into(db.merchants).insert(
          MerchantsCompanion.insert(
            name: '已删但有引用',
            category: 'retail',
            platformCategoryId: Value(foodType.id),
            createdAt: Value(DateTime(2026, 1, 1)),
            updatedAt: Value(DateTime(2026, 1, 1)),
          ),
        );
    await db.into(db.assetBase).insert(
          AssetBaseCompanion.insert(
            userId: 'u',
            platformId: hemaXian,
            assetType: 'points',
          ),
        );
    await db.into(db.assetBase).insert(
          AssetBaseCompanion.insert(
            userId: 'u',
            platformId: usedRetired,
            assetType: 'points',
          ),
        );

    final path = await MerchantTypeRepair.runOnce(db, reportDir: dir);
    expect(path, isNotNull);

    Future<Merchant> find(int id) => (db.select(
          db.merchants,
        )..where((m) => m.id.equals(id))).getSingle();

    final hema = await (db.select(
      db.merchants,
    )..where((m) => m.name.equals('盒马'))).getSingle();

    // 1) 盒马鲜生并入盒马，权益引用跟着转
    expect((await find(hemaXian)).isActive, isFalse);
    final moved = await db.select(db.assetBase).get();
    final pointsAssets = moved.where((a) => a.assetType == 'points').toList();
    expect(pointsAssets.map((a) => a.platformId), contains(hema.id));
    expect(pointsAssets.map((a) => a.platformId), isNot(contains(hemaXian)));

    // 2) Azure 并入 Microsoft Azure
    final msAzure = await (db.select(
      db.merchants,
    )..where((m) => m.name.equals('Microsoft Azure'))).getSingle();
    expect((await find(azure)).isActive, isFalse);
    expect(msAzure.isActive, isTrue);

    // 3) 无引用的已删预置下线
    expect((await find(haidilao)).isActive, isFalse);

    // 4) 仍被引用的保留
    expect((await find(usedRetired)).isActive, isTrue);

    final csv = await File(path!).readAsString();
    expect(csv, contains('并入「盒马」'));
    expect(csv, contains('海底捞'));
    expect(csv, contains('已下线'));
    expect(csv, contains('仍被 1 条权益引用，保留'));
  });
}

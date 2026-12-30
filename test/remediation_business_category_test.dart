import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('DATA-12 category deletion isolates another account without disclosing references', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final a = AssetService(db, currentUserId: () async => 'A');
      final b = AssetService(db, currentUserId: () async => 'B');
      final category = await a.insertPlatformCategory(PlatformCategoryCompanion.insert(name: 'shared'));
      final merchant = await a.insertMerchant(MerchantsCompanion.insert(name: 'PRIVATE-MERCHANT', category: 'test', platformCategoryId: Value(category)));
      await a.createStoredValueAsset(platformId: merchant, name: 'PRIVATE-ASSET');
      // per 账户隔离：b 无法删除 a 的分类（0 行，无异常，也不泄露 a 的引用）。
      await b.deletePlatformCategory(category);
      expect(await db.getPlatformCategoryById(category, 'A'), isNotNull);
      expect((await db.getMerchantById(merchant, 'A'))!.platformCategoryId, category);
      // b 视角看不到 a 的分类。
      expect(await db.getPlatformCategoryById(category, 'B'), isNull);
      final unused = await b.insertPlatformCategory(PlatformCategoryCompanion.insert(name: 'unused'));
      await b.deletePlatformCategory(unused);
      expect(await db.getPlatformCategoryById(unused, 'B'), isNull);
    } finally { await db.close(); }
  });
}

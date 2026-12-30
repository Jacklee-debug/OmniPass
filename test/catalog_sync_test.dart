// 清单随版本发布：老库打开时要补上新增商户类型，而不是永远停在建库时那份。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/database/app_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('老库缺项会被补齐，已有的不动', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    final before = await db.select(db.platformCategory).get();
    expect(before.length, catalogMerchantTypes.length);

    // 模拟旧版本建库：少了 3 个后加的商户类型
    final removed = before.take(3).map((row) => row.id).toList();
    for (final id in removed) {
      await (db.delete(db.platformCategory)..where((t) => t.id.equals(id)))
          .go();
    }
    expect((await db.select(db.platformCategory).get()).length,
        catalogMerchantTypes.length - 3);

    await db.syncMerchantTypeCatalog();

    final after = await db.select(db.platformCategory).get();
    expect(after.length, catalogMerchantTypes.length);
    // 补回来的是同一个名字，不是新造一个
    final names = after.map((row) => row.name).toSet();
    for (final type in catalogMerchantTypes) {
      expect(names.contains(type.name), isTrue, reason: '缺 ${type.name}');
    }
  });

  test('重复执行不会产生重复项', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    await db.syncMerchantTypeCatalog();
    await db.syncMerchantTypeCatalog();
    final rows = await db.select(db.platformCategory).get();
    expect(rows.length, catalogMerchantTypes.length);
    expect(rows.map((r) => r.name).toSet().length, rows.length);
  });
}

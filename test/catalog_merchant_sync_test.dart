import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/database/app_database.dart';

/// 预置商户清单随版本发布：老库要能补上新增的商户，且不动用户自建的同名商户。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('老库缺少的预置商户会被补齐，已存在的不重复插入', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    // 模拟老库：删掉几家新补的预置商户，并插一条同名的自建商户
    await (db.delete(db.merchants)..where(
          (m) =>
              m.name.equals('携程') |
              m.name.equals('GitHub') |
              m.name.equals('Costco'),
        ))
        .go();
    await db.insertMerchant(
      MerchantsCompanion.insert(
        name: 'Costco',
        category: 'custom',
        userId: const Value('u-mine'),
      ),
    );

    await db.syncCatalogMerchants();

    final rows = await db.select(db.merchants).get();
    final systemNames = {
      for (final m in rows)
        if (m.userId == null) m.name,
    };
    expect(systemNames, contains('携程'));
    expect(systemNames, contains('GitHub'));
    expect(systemNames, contains('Costco'));
    expect(
      rows
          .where((m) => m.name == 'Costco' && m.userId == 'u-mine')
          .single
          .category,
      'custom',
    );
    expect(
      (await db.getAllMerchants(
        'other',
      )).where((m) => m.name == 'Costco').single.userId,
      isNull,
    );
    await db.syncCatalogMerchants();
    expect(
      (await db.select(db.merchants).get()).where((m) => m.name == 'Costco'),
      hasLength(2),
    );
    expect(catalogMerchantSeeds.length, greaterThanOrEqualTo(80));
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:drift/native.dart';

void main() {
  test('Database initialization', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final categories = await db.getAllPlatformCategories('test-user');
      expect(categories.length, greaterThanOrEqualTo(14));

      final merchants = await db.getAllMerchants('test-user');
      expect(merchants.length, greaterThanOrEqualTo(49));

      final assets = await db.getAllAssets(userId: 'test-user');
      expect(assets.length, 0); // 空数据库无权益
    } finally {
      await db.close();
    }
  });
}

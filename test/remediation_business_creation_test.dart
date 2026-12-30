import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in ['points', 'stored_value', 'subscription', 'batch']) {
    test('DATA-13 $kind creation SQL fault rolls back parents extensions and sequences', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      final service = AssetService(db, currentUserId: () async => 'A');
      try {
        await db.customSelect('SELECT 1').get();
        final before = (await db.customSelect('SELECT * FROM sqlite_sequence ORDER BY name').get()).map((r) => r.data).toList();
        final table = {'points':'asset_points','stored_value':'asset_stored_value','subscription':'asset_subscription','batch':'points_batch'}[kind]!;
        await db.customStatement("CREATE TRIGGER reject_business_create BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'synthetic extension/batch failure'); END");
        final Future<int> creation = switch(kind) {
          'stored_value' => service.createStoredValueAsset(platformId: 1, name: 'partial', initialBalance: 50),
          'subscription' => service.createSubscriptionAsset(platformId: 1, name: 'partial'),
          _ => service.createPointsAsset(platformId: 1, name: 'partial', initialPoints: 50),
        };
        await expectLater(creation, throwsA(anything));
        expect(await db.getAllAssets(userId: 'A'), isEmpty);
        expect(await db.select(db.assetPoints).get(), isEmpty);
        expect(await db.select(db.assetStoredValue).get(), isEmpty);
        expect(await db.select(db.assetSubscription).get(), isEmpty);
        expect(await db.select(db.pointsBatch).get(), isEmpty);
        expect((await db.customSelect('SELECT * FROM sqlite_sequence ORDER BY name').get()).map((r) => r.data).toList(), before);
      } finally { await db.close(); }
    });
  }
}

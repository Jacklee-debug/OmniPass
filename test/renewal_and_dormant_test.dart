import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';

/// 防遗忘闭环锁定：续费后提醒跟随、沉睡余额口径。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'user-a');
  });
  tearDown(() async {
    await db.close();
  });

  group('一键续费闭环', () {
    test('续费后新到期日进入提醒、旧到期日消失', () async {
      final assetId = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('车险'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      final itemId = await service.addItem(
          assetId: assetId,
          itemType: 'membership',
          name: '保险',
          unit: '期',
          baseline: 1, current: 1,
          expiresAt: DateTime(2026, 11, 1));

      // 续费：顺延一年（从原到期日起）
      await service.updateItem(
          itemId,
          AssetItemsCompanion(
              expiresAt: Value(DateTime(2027, 11, 1))));

      final refs = await NotificationService.collectRefs(service);
      expect(refs.any((r) => r.expireAt == DateTime(2027, 11, 1)), isTrue,
          reason: '续费后的新到期日必须进提醒');
      expect(refs.any((r) => r.expireAt == DateTime(2026, 11, 1)), isFalse,
          reason: '旧到期日必须消失');
    });
  });

  group('沉睡余额口径', () {
    test('余额>0 且长期无流水 → 沉睡命中', () async {
      await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('端艾堂储值'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
        remainingValue: const Value(500),
        acquiredAt: Value(DateTime.now().subtract(const Duration(days: 90))),
      ));
      final dormant = await service.getDormantAssets();
      expect(dormant, hasLength(1));
    });

    test('余额为 0 不算沉睡', () async {
      await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('用完的卡'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
        remainingValue: const Value(0),
        acquiredAt: Value(DateTime.now().subtract(const Duration(days: 90))),
      ));
      expect(await service.getDormantAssets(), isEmpty);
    });

    test('近期新增不算沉睡', () async {
      await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('新卡'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
        remainingValue: const Value(100),
      ));
      expect(await service.getDormantAssets(), isEmpty);
    });
  });
}

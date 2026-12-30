import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

/// schema 21：条目期限「跟随权益」标记 + 续费同步顺延。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  test('addItem 保存 termInherited 标记', () async {
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: 'flag',
      effectiveUntil: DateTime(2026, 12, 1),
    );
    final inherited = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '跟随',
      expiresAt: DateTime(2026, 12, 1),
      termInherited: true,
    );
    final independent = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '独立',
      expiresAt: DateTime(2026, 12, 1),
    );

    expect((await service.getItem(inherited))!.termInherited, isTrue);
    expect((await service.getItem(independent))!.termInherited, isFalse);
  });

  test('续费独立条目：跟随的兄弟条目一起顺延', () async {
    final old = DateTime(2026, 12, 1);
    final next = DateTime(2027, 12, 1);
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: 'cascade',
      effectiveUntil: old,
    );
    final inheritedId = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '跟随',
      expiresAt: old,
      termInherited: true,
    );
    final independentId = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '独立',
      expiresAt: old,
    );

    await service.renewAssetExpiry(
      assetId,
      next,
      expectedExpiresAt: old,
      itemId: independentId,
    );

    expect((await service.getItem(inheritedId))!.expiresAt, next);
    expect((await service.getItem(independentId))!.expiresAt, next);
  });

  test('续费跟随条目：独立条目保持自己的日期', () async {
    final old = DateTime(2026, 12, 1);
    final next = DateTime(2027, 12, 1);
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: 'cascade2',
      effectiveUntil: old,
    );
    final inheritedId = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '跟随',
      expiresAt: old,
      termInherited: true,
    );
    final independentId = await service.addItem(
      assetId: assetId,
      itemType: 'balance',
      name: '独立',
      expiresAt: DateTime(2026, 12, 15),
    );

    await service.renewAssetExpiry(
      assetId,
      next,
      expectedExpiresAt: old,
      itemId: inheritedId,
    );

    expect((await service.getItem(inheritedId))!.expiresAt, next);
    expect(
      (await service.getItem(independentId))!.expiresAt,
      DateTime(2026, 12, 15),
      reason: '单独设置过期限的条目不能被续费带着走',
    );
  });
}

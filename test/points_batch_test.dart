import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  String currentUserId = 'user-a';

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => currentUserId);
    currentUserId = 'user-a';
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> createPointsAsset({
    String name = '航空里程',
    DateTime? effectiveUntil,
  }) {
    return service.createPointsAsset(
      platformId: 1,
      name: name,
      categoryId: 'travel',
      initialPoints: 1000,
      effectiveUntil: effectiveUntil,
    );
  }

  test('创建积分权益落首个批次，归属扩展表 id', () async {
    final assetId = await createPointsAsset(
      effectiveUntil: DateTime(2026, 12, 31),
    );
    final extension = await db.getPointsExtension(
      assetId,
      userId: currentUserId,
    );
    expect(extension, isNotNull);

    final batches = await service.getPointsBatchesForAsset(assetId);
    expect(batches, hasLength(1));
    expect(batches.single.assetPointsId, extension!.id);
    expect(batches.single.originalAmount, 1000);
    expect(batches.single.remainingAmount, 1000);
    expect(batches.single.source, '初始');
    expect(batches.single.expiresAt, DateTime(2026, 12, 31));
  });

  test('积分入账新增批次', () async {
    final assetId = await createPointsAsset();
    await service.earnPoints(assetId, 300, description: '活动赠送');
    final batches = await service.getPointsBatchesForAsset(assetId);
    expect(batches, hasLength(2));
    expect(batches.last.source, '活动赠送');
    expect(batches.last.remainingAmount, 300);
  });

  test('兑换按 FIFO 先扣快过期批次', () async {
    final assetId = await createPointsAsset(
      effectiveUntil: DateTime(2027, 1, 31),
    );
    // 造第二批：有效期延后，再入账 → 第二批过期日更晚
    await db.updateAsset(
      AssetBaseCompanion(
        id: Value(assetId),
        effectiveUntil: Value(DateTime(2027, 6, 30)),
        updatedAt: Value(DateTime.now()),
      ),
      userId: 'user-a',
    );
    await service.earnPoints(assetId, 500, description: '第二批');

    await service.redeemPoints(assetId, 1200, description: '兑换机票');

    final batches = await service.getPointsBatchesForAsset(assetId);
    // 第一批（1000，2027-01-31 到期）被优先扣空
    final first = batches.firstWhere((b) => b.source == '初始');
    final second = batches.firstWhere((b) => b.source == '第二批');
    expect(first.remainingAmount, 0);
    expect(first.status, 'consumed');
    expect(second.remainingAmount, 300);
    expect(second.status, 'active');
  });

  test('过期批次：保留金额作损失记录、扣减可用余额、累计损失、不参与 FIFO', () async {
    // 初始批次过期日已过，随后延长效期再入账一批未过期积分
    final assetId = await createPointsAsset(
      effectiveUntil: DateTime(2026, 1, 31),
    );
    await db.updateAsset(
      AssetBaseCompanion(
        id: Value(assetId),
        effectiveUntil: Value(DateTime(2027, 12, 31)),
        updatedAt: Value(DateTime.now()),
      ),
      userId: 'user-a',
    );
    await service.earnPoints(assetId, 500, description: '未过期批次');

    // 读取触发到期清扫
    final batches = await service.getPointsBatchesForAsset(assetId);
    final expiredBatch = batches.firstWhere((b) => b.source == '初始');
    final activeBatch = batches.firstWhere((b) => b.source == '未过期批次');
    expect(expiredBatch.status, 'expired');
    expect(expiredBatch.remainingAmount, 1000); // 不清零，金额保留为损失记录
    expect(activeBatch.status, 'active');

    // 可用余额已扣除过期部分；损失累计到扩展表
    final asset = await db.getAssetById(assetId, userId: 'user-a');
    expect(asset!.remainingValue, 500);
    final extension = await db.getPointsExtension(
      assetId,
      userId: currentUserId,
    );
    expect(extension!.totalExpired, 1000);

    // 过期批次不参与 FIFO
    await service.redeemPoints(assetId, 200);
    final after = await service.getPointsBatchesForAsset(assetId);
    expect(after.firstWhere((b) => b.source == '未过期批次').remainingAmount, 300);
    expect(after.firstWhere((b) => b.source == '初始').remainingAmount, 1000);
  });

  test('过期判定按到期日当天 24 点后（当天仍可用）', () async {
    final now = DateTime.now();
    // 今天到期：当天全天不过期
    final todayId = await createPointsAsset(
      name: '今天到期',
      effectiveUntil: DateTime(now.year, now.month, now.day, 9),
    );
    var batches = await service.getPointsBatchesForAsset(todayId);
    expect(batches.single.status, 'active');

    // 昨天到期：已过当天 24 点，过期
    final yesterdayId = await createPointsAsset(
      name: '昨天到期',
      effectiveUntil: DateTime(now.year, now.month, now.day - 1, 9),
    );
    batches = await service.getPointsBatchesForAsset(yesterdayId);
    expect(batches.single.status, 'expired');
    expect(batches.single.remainingAmount, 1000);
  });

  test('手动标记批次过期：与自然过期同口径计入损失', () async {
    final assetId = await createPointsAsset(
      effectiveUntil: DateTime(2027, 12, 31),
    );
    final batchId = (await service.getPointsBatchesForAsset(assetId)).single.id;

    final loss = await service.markBatchExpired(assetId, batchId);
    expect(loss, 1000);

    final batches = await service.getPointsBatchesForAsset(assetId);
    expect(batches.single.status, 'expired');
    expect(batches.single.remainingAmount, 1000); // 金额保留为损失记录
    final asset = await db.getAssetById(assetId, userId: 'user-a');
    expect(asset!.remainingValue, 0); // 可用余额扣除
    final extension = await db.getPointsExtension(
      assetId,
      userId: currentUserId,
    );
    expect(extension!.totalExpired, 1000); // 累计损失

    // 重复标记被拒绝
    await expectLater(
      service.markBatchExpired(assetId, batchId),
      throwsException,
    );
  });

  test('统计页全局过期损失汇总（按单位分组）', () async {
    await createPointsAsset(effectiveUntil: DateTime(2026, 1, 31)); // 已过期
    await createPointsAsset(
      name: '未过期卡',
      effectiveUntil: DateTime(2027, 12, 31),
    );
    final stats = await service.getStatistics();
    final lossByUnit = stats['expiredLossByUnit'] as Map<String, double>;
    expect(lossByUnit.isNotEmpty, isTrue);
    expect(lossByUnit.values.fold<double>(0, (a, b) => a + b), 1000);
  });

  test('批次按账户隔离', () async {
    final assetId = await createPointsAsset();
    currentUserId = 'user-b';
    expect(await service.getPointsBatchesForAsset(assetId), isEmpty);
  });
}

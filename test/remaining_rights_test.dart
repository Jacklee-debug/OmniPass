import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/lifecycle/asset_lifecycle.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  const owner = 'rights-owner';
  final now = DateTime(2026, 10, 28, 10);

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());

  Future<int> asset({
    required String name,
    String type = 'stored_value',
    double total = 0,
    double remaining = 0,
    String unit = '元',
    DateTime? until,
    String status = 'active',
  }) {
    return db
        .into(db.assetBase)
        .insert(
          AssetBaseCompanion.insert(
            userId: owner,
            platformId: 1,
            assetType: type,
            name: Value(name),
            totalValue: Value(total),
            remainingValue: Value(remaining),
            valueUnit: Value(unit),
            effectiveUntil: Value(until),
            status: Value(status),
          ),
        );
  }

  Future<void> item({
    required int assetId,
    required String name,
    String type = 'times',
    String unit = '次',
    double? baseline,
    double current = 0,
    DateTime? expiresAt,
  }) {
    return db.insertItem(
      AssetItemsCompanion.insert(
        userId: owner,
        assetId: assetId,
        itemType: type,
        name: name,
        unit: Value(unit),
        baseline: Value(baseline),
        current: Value(current),
        expiresAt: Value(expiresAt),
      ),
    );
  }

  test('只列仍然可用的条目：过期条目、剩余为 0、欠款都不算', () async {
    final id = await asset(name: '健身房', total: 20, remaining: 6, unit: '次');
    await item(
      assetId: id,
      name: '有效 3 次',
      baseline: 10,
      current: 3,
      expiresAt: DateTime(2027, 3, 1),
    );
    await item(
      assetId: id,
      name: '已过期 2 次',
      baseline: 10,
      current: 2,
      expiresAt: DateTime(2026, 9, 1),
    );
    await item(assetId: id, name: '用光了', baseline: 5, current: 0);
    await item(
      assetId: id,
      name: '欠款',
      type: 'debt',
      unit: '元',
      baseline: 100,
      current: 100,
    );

    final rights = await service.getRemainingRights(now: now);

    expect(rights, hasLength(1));
    expect(rights.single.name, '健身房');
    expect(rights.single.lines.map((l) => l.name).toList(), ['有效 3 次']);
    expect(rights.single.lines.single.remaining, 3);
    expect(rights.single.lines.single.unit, '次');
  });

  test('无条目旧数据按资产级剩余列一行', () async {
    await asset(
      name: '储值卡',
      total: 200,
      remaining: 80,
      unit: '元',
      until: DateTime(2027, 1, 31),
    );

    final rights = await service.getRemainingRights(now: now);

    expect(rights.single.lines, hasLength(1));
    expect(rights.single.lines.single.remaining, 80);
    expect(rights.single.lines.single.unit, '元');
    expect(rights.single.lifecycle.name, 'active');
  });

  test('整体已过期的资产不列入剩余权益', () async {
    await asset(
      name: '过期储值卡',
      total: 200,
      remaining: 50,
      until: DateTime(2026, 9, 30),
    );

    final rights = await service.getRemainingRights(now: now);

    expect(rights, isEmpty);
  });

  test('已归档资产仍算持有，会列出并带 archived 状态', () async {
    await asset(
      name: '归档卡',
      total: 100,
      remaining: 40,
      status: 'archived',
      until: DateTime(2027, 5, 1),
    );

    final rights = await service.getRemainingRights(now: now);

    expect(rights, hasLength(1));
    expect(rights.single.lifecycle, AssetLifecycle.archived);
    expect(rights.single.lines.single.remaining, 40);
  });

  test('排序：有到期日的按升序在前，无到期日的在后', () async {
    await asset(
      name: '无期限卡',
      total: 100,
      remaining: 10,
    );
    await asset(
      name: '年底到期卡',
      total: 100,
      remaining: 10,
      until: DateTime(2026, 12, 31),
    );
    await asset(
      name: '月底到期卡',
      total: 100,
      remaining: 10,
      until: DateTime(2026, 11, 30),
    );

    final rights = await service.getRemainingRights(now: now);

    expect(rights.map((r) => r.name).toList(), [
      '月底到期卡',
      '年底到期卡',
      '无期限卡',
    ]);
  });
}

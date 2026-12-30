import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';

/// 核心宗旨锁定：到期提醒必须覆盖 权益级/批次级/条目级 三类到期源。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('防遗忘：到期引用收集（collectRefs）', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'user-a');
    });
    tearDown(() async {
      await db.close();
    });

    test('条目到期必须进提醒（保险/年审/会员场景）', () async {
      final assetId = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('我的车'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      // 保险至 3 月、年审至 8 月——两个条目级到期事项
      await service.addItem(
          assetId: assetId,
          itemType: 'membership',
          name: '保险',
          unit: '期',
          baseline: 1, current: 1,
          expiresAt: DateTime(2027, 3, 1));
      await service.addItem(
          assetId: assetId,
          itemType: 'membership',
          name: '年审',
          unit: '期',
          baseline: 1, current: 1,
          expiresAt: DateTime(2027, 8, 15));

      final refs = await NotificationService.collectRefs(service);
      final names = refs.map((r) => r.name).toList();
      expect(names.any((n) => n.contains('保险')), isTrue,
          reason: '保险到期必须进提醒（P0 核心缺口回归锁定）');
      expect(names.any((n) => n.contains('年审')), isTrue,
          reason: '年审到期必须进提醒');
    });

    test('权益级到期仍在提醒中（回归）', () async {
      await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('手机套餐'),
        platformId: const Value(1),
        assetType: const Value('subscription'),
        effectiveUntil: Value(DateTime(2027, 1, 1)),
      ));
      final refs = await NotificationService.collectRefs(service);
      expect(refs.any((r) => r.name == '手机套餐'), isTrue);
    });

    test('无到期日的条目不产生提醒', () async {
      final assetId = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('端艾堂'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      await service.addItem(
          assetId: assetId, itemType: 'times', name: '肺部', unit: '次', baseline: 12, current: 12);
      final refs = await NotificationService.collectRefs(service);
      expect(refs.any((r) => r.name.contains('肺部')), isFalse);
    });
  });

  group('防遗忘：周期与欠款提醒（v10）', () {
    late AppDatabase db;
    late AssetService service;

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'user-a');
    });
    tearDown(() async {
      await db.close();
    });

    test('信用卡：还款日与账单日按月滚动提醒', () async {
      final acc = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('招行信用卡'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      await service.addItem(
          assetId: acc,
          itemType: 'credit',
          name: '信用卡',
          unit: '元',
          baseline: 30000,
          current: 21800,
          billingDay: 5,
          dueDay: 25);
      final refs = await NotificationService.collectRefs(service);
      final names = refs.map((r) => r.name).toList();
      expect(names.any((n) => n.contains('还款日')), isTrue,
          reason: '还款日必提醒（防忘还）');
      expect(names.any((n) => n.contains('账单日')), isTrue);
    });

    test('欠款/负余额：待缴提醒', () async {
      final acc = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('手机话费'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      await service.addItem(
          assetId: acc, itemType: 'debt', name: '欠费', unit: '元', current: 200);
      await service.addItem(
          assetId: acc,
          itemType: 'balance',
          name: '余额',
          unit: '元',
          current: -50);
      final refs = await NotificationService.collectRefs(service);
      expect(refs.where((r) => r.name.contains('待缴')).length, 2,
          reason: '欠款与负余额都进待缴（防停机）');
    });

    test('自动续费条目标注将扣费', () async {
      final acc = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('视频会员'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));
      await service.addItem(
          assetId: acc,
          itemType: 'service',
          name: '会员',
          expiresAt: DateTime(2027, 1, 1),
          autoRenew: true);
      final refs = await NotificationService.collectRefs(service);
      expect(refs.any((r) => r.name.contains('将自动续费')), isTrue);
    });
  });
}

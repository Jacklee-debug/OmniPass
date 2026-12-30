import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/reminder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('buildReminderPlans 到期提醒排程', () {
    final now = DateTime(2026, 10, 4, 10);

    test('未到提醒时点：主档排在到期前 N 天 09:00（含多档）', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 1,
            name: '健身年卡',
            expireAt: DateTime(2026, 12, 1),
          ),
        ],
        days: 30,
        now: now,
        plannedFireAts: const {},
      );
      // 多档：30/7/3/1/0 天各一档
      expect(plans, hasLength(5));
      expect(plans.first.fireAt, DateTime(2026, 11, 1, 9));
    });

    test('已进入提醒窗口：未到档位照排（1 天档与到期当天档）', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 2,
            name: '视频会员',
            expireAt: DateTime(2026, 10, 6),
          ),
        ],
        days: 30,
        now: now,
        plannedFireAts: const {},
      );
      expect(plans, hasLength(2));
      expect(plans.first.fireAt, DateTime(2026, 10, 5, 9));
    });

    test('已过档位跳过、未到档位照排', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 3,
            name: '咖啡券',
            expireAt: DateTime(2026, 10, 6),
          ),
        ],
        days: 30,
        now: DateTime(2026, 10, 4, 8),
        plannedFireAts: const {},
      );
      // 3 天档（10/3）已过跳过；1 天档与到期当天档照排
      expect(plans, hasLength(2));
      expect(plans.first.fireAt, DateTime(2026, 10, 5, 9));
    });

    test('永久权益跳过、已到期进入逾期追催', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 4,
            name: '过期卡',
            expireAt: DateTime(2026, 10, 1),
          ),
          const ExpiringAssetRef(assetId: 5, name: '永久卡', expireAt: null),
        ],
        days: 30,
        now: now,
        plannedFireAts: const {},
      );
      // 永久无提醒；过期卡进入追催（到期次日起 15 天内，未过 now 的）
      expect(plans.where((p) => p.assetId == 5), isEmpty);
      final chase = plans.where((p) => p.assetId == 4).toList();
      expect(chase, isNotEmpty, reason: '已到期必须追催（防遗忘）');
      expect(chase.first.fireAt, DateTime(2026, 10, 5, 9));
    });

    test('同一权益同一到期日不重复排程', () {
      final first = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 6,
            name: '购物卡',
            expireAt: DateTime(2026, 11, 1),
          ),
        ],
        days: 30,
        now: now,
        plannedFireAts: const {},
      );
      final expireDay = DateTime(2026, 11, 1);
      final planned = {
        for (final p in first)
          '6:${expireDay.millisecondsSinceEpoch}:${p.fireAt.millisecondsSinceEpoch}':
              p.fireAt.millisecondsSinceEpoch,
      };
      final second = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 6,
            name: '购物卡',
            expireAt: DateTime(2026, 11, 1),
          ),
        ],
        days: 30,
        now: now,
        plannedFireAts: planned,
      );
      expect(second, isEmpty);
    });

    test('单次最多排 maxPlans 条', () {
      final assets = List.generate(
        30,
        (i) => ExpiringAssetRef(
          assetId: i,
          name: '权益$i',
          expireAt: DateTime(2026, 12, 1),
        ),
      );
      final plans = buildReminderPlans(
        assets: assets,
        days: 30,
        now: now,
        plannedFireAts: const {},
        maxPlans: 5,
      );
      expect(plans, hasLength(5));
    });

    test('多档提醒：7/3/1/0 天档齐全', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 7,
            name: '车险',
            expireAt: DateTime(2026, 11, 10),
          ),
        ],
        days: 30,
        now: now,
        plannedFireAts: const {},
      );
      final fireDays = plans
          .map((p) => '${p.fireAt.month}/${p.fireAt.day}')
          .toList();
      // 11/10 到期：30 档=10/11、7 档=11/3、3 档=11/7、1 天档=11/9、到期当天=11/10
      expect(fireDays, containsAll(['10/11', '11/3', '11/7', '11/9', '11/10']));
    });

    test('逾期追催：到期后 chaseDays 天每天一档', () {
      final plans = buildReminderPlans(
        assets: [
          ExpiringAssetRef(
            assetId: 8,
            name: '停机风险',
            expireAt: DateTime(2026, 10, 2),
          ),
        ],
        days: 30,
        now: DateTime(2026, 10, 2, 20),
        plannedFireAts: const {},
        chaseDays: 3,
      );
      // 到期次日起 3 天：10/3、10/4、10/5 09:00（now=10/2 20:00，三档均未到）
      expect(plans, hasLength(4));
      expect(plans.first.fireAt, DateTime(2026, 10, 2, 20, 1));
      expect(plans[1].fireAt, DateTime(2026, 10, 3, 9));
      expect(plans.last.fireAt, DateTime(2026, 10, 5, 9));
    });
  });

  group('ReminderService 设置与排程记录', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('提醒设置读写与默认值', () async {
      final service = ReminderService();
      expect(await service.isEnabled(), isTrue);
      expect(await service.getReminderDays(), 30);
      await service.setEnabled(false);
      await service.setReminderDays(7);
      expect(await service.isEnabled(), isFalse);
      expect(await service.getReminderDays(), 7);
    });

    test('排程记录可写入、读取、清空', () async {
      final service = ReminderService();
      final expireAt = DateTime(2026, 11, 1);
      final fireAt = DateTime(2026, 10, 2, 9);
      await service.markPlanned(9, expireAt, fireAt);
      final planned = await service.getPlannedFireAts();
      final key =
          '9:${DateTime(2026, 11, 1).millisecondsSinceEpoch}:${fireAt.millisecondsSinceEpoch}';
      expect(planned[key], fireAt.millisecondsSinceEpoch);

      // 同档重复标记为覆盖（仍 1 条）
      await service.markPlanned(9, expireAt, fireAt);
      final updated = await service.getPlannedFireAts();
      expect(updated.keys, hasLength(1));

      await service.clearPlanned();
      expect(await service.getPlannedFireAts(), isEmpty);
    });
  });
}

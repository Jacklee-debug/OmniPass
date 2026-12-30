import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/lifecycle/asset_lifecycle.dart';

void main() {
  // 固定“现在”：2026-10-28 10:00
  final now = DateTime(2026, 10, 28, 10, 0);

  AssetLifecycle derive({
    String status = 'active',
    bool isDeleted = false,
    DateTime? until,
  }) => deriveAssetLifecycle(
    status: status,
    isDeleted: isDeleted,
    effectiveUntil: until,
    now: now,
  );

  group('派生规则（契约 10.1 / 10.2）', () {
    test('已删除优先于任何手动状态与日期', () {
      expect(
        derive(status: 'frozen', isDeleted: true, until: DateTime(2030, 1, 1)),
        AssetLifecycle.deleted,
      );
    });

    test('手动 frozen 不被未来到期日覆盖', () {
      expect(
        derive(status: 'frozen', until: DateTime(2030, 1, 1)),
        AssetLifecycle.frozen,
      );
    });

    test('手动 archived 不被未来到期日覆盖', () {
      expect(
        derive(status: 'archived', until: DateTime(2030, 1, 1)),
        AssetLifecycle.archived,
      );
    });

    test('手动 expired 不被未来到期日改回 active/expiring', () {
      expect(
        derive(status: 'expired', until: DateTime(2030, 1, 1)),
        AssetLifecycle.expired,
      );
    });

    test('无到期日 → active', () {
      expect(derive(), AssetLifecycle.active);
    });

    test('到期日为昨天 → expired', () {
      expect(derive(until: DateTime(2026, 10, 27)), AssetLifecycle.expired);
    });
  });

  group('到期日当天边界（当天全天可用）', () {
    test('今天到期、当天 10:00 → 未过期且即将到期', () {
      expect(derive(until: DateTime(2026, 10, 28)), AssetLifecycle.expiring);
    });

    test('今天到期、当天 23:59 仍不算过期', () {
      final late = DateTime(2026, 10, 28, 23, 59);
      expect(
        deriveAssetLifecycle(
          status: 'active',
          isDeleted: false,
          effectiveUntil: DateTime(2026, 10, 28),
          now: late,
        ),
        AssetLifecycle.expiring,
      );
    });

    test('昨天到期、今天 00:00 起即为过期', () {
      final midnight = DateTime(2026, 10, 28, 0, 0);
      expect(
        deriveAssetLifecycle(
          status: 'active',
          isDeleted: false,
          effectiveUntil: DateTime(2026, 10, 27),
          now: midnight,
        ),
        AssetLifecycle.expired,
      );
    });
  });

  group('即将到期窗口（30 个日历日）', () {
    test('第 30 天 → expiring', () {
      expect(derive(until: DateTime(2026, 11, 27)), AssetLifecycle.expiring);
    });

    test('第 31 天 → active', () {
      expect(derive(until: DateTime(2026, 11, 28)), AssetLifecycle.active);
    });

    test('一年后到期 → active', () {
      expect(derive(until: DateTime(2027, 10, 28)), AssetLifecycle.active);
    });
  });

  group('列表筛选口径', () {
    test('现存 = 非过期（含冻结与归档），不含已删除', () {
      const present = [
        AssetLifecycle.active,
        AssetLifecycle.expiring,
        AssetLifecycle.frozen,
        AssetLifecycle.archived,
      ];
      for (final lifecycle in present) {
        expect(
          matchesLifecycleFilter(lifecycle, AssetLifecycleFilter.present),
          isTrue,
          reason: '$lifecycle 应属于现存',
        );
      }
      expect(
        matchesLifecycleFilter(
          AssetLifecycle.expired,
          AssetLifecycleFilter.present,
        ),
        isFalse,
      );
      expect(
        matchesLifecycleFilter(
          AssetLifecycle.deleted,
          AssetLifecycleFilter.present,
        ),
        isFalse,
      );
    });

    test('已过期只匹配 expired', () {
      expect(
        matchesLifecycleFilter(
          AssetLifecycle.expired,
          AssetLifecycleFilter.expired,
        ),
        isTrue,
      );
      expect(
        matchesLifecycleFilter(
          AssetLifecycle.expiring,
          AssetLifecycleFilter.expired,
        ),
        isFalse,
      );
    });

    test('全部匹配所有状态', () {
      for (final lifecycle in AssetLifecycle.values) {
        expect(
          matchesLifecycleFilter(lifecycle, AssetLifecycleFilter.all),
          isTrue,
        );
      }
    });
  });

  test('文案与筛选标签', () {
    expect(lifecycleLabel(AssetLifecycle.active), '正常');
    expect(lifecycleLabel(AssetLifecycle.expiring), '即将到期');
    expect(lifecycleLabel(AssetLifecycle.expired), '已过期');
    expect(lifecycleLabel(AssetLifecycle.frozen), '冻结');
    expect(lifecycleLabel(AssetLifecycle.archived), '已归档');
    expect(lifecycleLabel(AssetLifecycle.deleted), '已删除');

    expect(lifecycleFilterLabel(AssetLifecycleFilter.present), '现存');
    expect(lifecycleFilterLabel(AssetLifecycleFilter.expired), '已过期');
    expect(lifecycleFilterLabel(AssetLifecycleFilter.all), '全部');
  });
}

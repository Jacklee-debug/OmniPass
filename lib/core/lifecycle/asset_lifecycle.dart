import '../utils/date_utils.dart';

/// 资产生命周期（契约总表 10.1 / 10.2）。
///
/// 派生规则（顺序不可交换）：
/// 1. 已删除 → [AssetLifecycle.deleted]
/// 2. 手动状态优先：`archived` / `frozen` / `expired` 直接生效，不被日期覆盖
/// 3. 无到期日 → [AssetLifecycle.active]
/// 4. 到期日当天 24:00 之后 → [AssetLifecycle.expired]（当天全天仍可用）
/// 5. 距离到期 ≤ [kExpiringWindowDays] 个日历日 → [AssetLifecycle.expiring]
/// 6. 其余 → [AssetLifecycle.active]
enum AssetLifecycle {
  active,
  expiring,
  partiallyExpired,
  expired,
  frozen,
  archived,
  deleted,
}

/// 列表筛选口径：现存 / 已过期 / 全部。
///
/// 「现存」= 非过期，含冻结与已归档——它们是用户仍持有的记录，
/// 只是被手动置了状态；把它们从「现存」里藏掉会让用户以为数据丢了。
enum AssetLifecycleFilter { present, expired, all }

/// 即将到期窗口（日历日）。
const int kExpiringWindowDays = 30;

/// Only open records participate in upcoming expiry and reminder scheduling.
bool tracksExpiryDates({required String status, required bool isDeleted}) =>
    !isDeleted &&
    status != 'archived' &&
    status != 'frozen' &&
    status != 'expired';

AssetLifecycle deriveAssetLifecycle({
  required String status,
  required bool isDeleted,
  required DateTime? effectiveUntil,
  required DateTime now,
}) {
  if (isDeleted) return AssetLifecycle.deleted;

  switch (status) {
    case 'archived':
      return AssetLifecycle.archived;
    case 'frozen':
      return AssetLifecycle.frozen;
    case 'expired':
      return AssetLifecycle.expired;
  }

  if (effectiveUntil == null) return AssetLifecycle.active;
  if (AppDateUtils.isExpiredAtDayEnd(effectiveUntil, now)) {
    return AssetLifecycle.expired;
  }
  final days = AppDateUtils.calendarDaysUntil(effectiveUntil, now);
  if (days <= kExpiringWindowDays) return AssetLifecycle.expiring;
  return AssetLifecycle.active;
}

bool matchesLifecycleFilter(
  AssetLifecycle lifecycle,
  AssetLifecycleFilter filter,
) {
  switch (filter) {
    case AssetLifecycleFilter.present:
      return lifecycle != AssetLifecycle.expired &&
          lifecycle != AssetLifecycle.deleted;
    case AssetLifecycleFilter.expired:
      return lifecycle == AssetLifecycle.expired;
    case AssetLifecycleFilter.all:
      return true;
  }
}

String lifecycleLabel(AssetLifecycle lifecycle) {
  switch (lifecycle) {
    case AssetLifecycle.active:
      return '正常';
    case AssetLifecycle.expiring:
      return '即将到期';
    case AssetLifecycle.partiallyExpired:
      return '部分已过期';
    case AssetLifecycle.expired:
      return '已过期';
    case AssetLifecycle.frozen:
      return '冻结';
    case AssetLifecycle.archived:
      return '已归档';
    case AssetLifecycle.deleted:
      return '已删除';
  }
}

String lifecycleFilterLabel(AssetLifecycleFilter filter) {
  switch (filter) {
    case AssetLifecycleFilter.present:
      return '现存';
    case AssetLifecycleFilter.expired:
      return '已过期';
    case AssetLifecycleFilter.all:
      return '全部';
  }
}

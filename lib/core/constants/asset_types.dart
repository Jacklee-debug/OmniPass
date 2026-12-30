/// C-1：资产类型（`asset_base.asset_type`）的规范取值。
///
/// 历史包袱：信用卡、里程、欠款此前没有独立类型，只能建成 `points` 资产
/// 再用条目类型表达，统计时会被算进积分。这里给出完整取值与推断规则。
abstract final class AssetTypes {
  static const points = 'points';
  static const storedValue = 'stored_value';
  static const subscription = 'subscription';
  static const credit = 'credit';
  static const mileage = 'mileage';
  static const debt = 'debt';
  static const other = 'other';

  static const Set<String> all = {
    points,
    storedValue,
    subscription,
    credit,
    mileage,
    debt,
    other,
  };

  /// 是否属于「不是钱的资产」：额度、负债等，不得并入余额/价值合计。
  static bool isNonAssetValue(String type) => type == credit || type == debt;
}

/// 由条目类型推断资产类型（新建资产时使用）。
///
/// 规则按「最具体的类型优先」：
/// 1. 有条目 `credit` → 信用卡
/// 2. 有条目 `mileage` → 里程
/// 3. 只有 `debt`（不含余额/次数/积分）→ 欠款
/// 4. 否则返回 null，交给分类决定（储值 / 订阅 / 积分 / 其他）
String? derivedAssetTypeForItems(Iterable<String> itemTypes) {
  final types = itemTypes.toSet();
  if (types.contains('credit')) return AssetTypes.credit;
  if (types.contains('mileage')) return AssetTypes.mileage;
  if (types.contains('debt') &&
      !types.contains('balance') &&
      !types.contains('times') &&
      !types.contains('points')) {
    return AssetTypes.debt;
  }
  return null;
}

/// Complete classification for an item-backed profile. A scene describes use,
/// never the unit of a balance or the existence of a subscription contract.
String assetTypeForItemProfile(
  Iterable<String> itemTypes, {
  String? variety,
  bool hasRecurringService = false,
}) {
  final types = itemTypes.toSet();
  if (variety == '软件订阅' || hasRecurringService) {
    return AssetTypes.subscription;
  }
  final specific = derivedAssetTypeForItems(types);
  if (specific != null) return specific;
  if (types.contains('balance')) return AssetTypes.storedValue;
  if (types.contains('points')) return AssetTypes.points;
  return AssetTypes.other;
}

String assetTypeLabel(String type) => switch (type) {
  AssetTypes.points => '积分',
  AssetTypes.storedValue => '储值',
  AssetTypes.subscription => '订阅',
  AssetTypes.credit => '信用卡',
  AssetTypes.mileage => '里程',
  AssetTypes.debt => '欠款',
  _ => '其他',
};

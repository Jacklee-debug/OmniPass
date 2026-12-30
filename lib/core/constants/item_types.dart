/// 条目类型（锁死清单）。
///
/// 条目是「可以直接数出来的事实」：钱、次数、积分、里程、服务期、额度、欠款。
/// 用户不可新建类型；不够用请走反馈，随版本更新。名称（条目名称）可以自定义。
library;

class ItemTypeDef {
  const ItemTypeDef(this.id, this.label, this.unit);

  final String id;
  final String label;

  /// 该类型的默认计量单位（写入 asset_items.unit）。
  final String unit;
}

const List<ItemTypeDef> kItemTypes = [
  ItemTypeDef('balance', '余额', '元'),
  ItemTypeDef('times', '次数', '次'),
  ItemTypeDef('duration', '时长', '小时'),
  ItemTypeDef('ticket', '张数', '张'),
  ItemTypeDef('points', '积分', '分'),
  ItemTypeDef('mileage', '里程', '里程'),
  ItemTypeDef('service', '服务权益', '期'),
  ItemTypeDef('credit', '信用额度', '元'),
  ItemTypeDef('debt', '欠款', '元'),
  ItemTypeDef('usage_quota', '使用额度', 'Credits'),
];

const itemRenewalCycles = {
  'none': '无固定周期',
  'weekly': '按周',
  'monthly': '按月',
  'quarterly': '按季',
  'yearly': '按年',
};

const quotaUnits = ['Credits', 'Token'];
String canonicalItemType(String type) => switch (type) {
  'miles' => 'mileage',
  'credits' => 'credit',
  'membership' => 'service',
  _ => type,
};

String? itemTypeLabel(String id) {
  id = canonicalItemType(id);
  for (final t in kItemTypes) {
    if (t.id == id) return t.label;
  }
  return null;
}

String itemTypeUnit(String id) {
  id = canonicalItemType(id);
  for (final t in kItemTypes) {
    if (t.id == id) return t.unit;
  }
  return '';
}

bool isKnownItemType(String id) => itemTypeLabel(id) != null;

/// 按「数量」计量的类型（可以继续加减、剩余量有意义）。
const Set<String> kQuantityItemTypes = {
  'balance',
  'times',
  'duration',
  'ticket',
  'points',
  'mileage',
  'miles',
  'credit',
  'credits',
  'debt',
  'usage_quota',
};

/// Both identifiers describe a subscription's service period.
bool isSubscriptionServiceItemType(String type) =>
    type == 'service' || type == 'membership';

/// Canonical asset categories used by creation, filters, statistics and imports.
class AssetMainCategory {
  final String id;
  final String name;
  final String icon;
  final String assetType;
  final String balanceLabel;
  final String balanceUnit;

  const AssetMainCategory({
    required this.id,
    required this.name,
    required this.icon,
    required this.assetType,
    required this.balanceLabel,
    required this.balanceUnit,
  });
}

const List<AssetMainCategory> assetCategories = [
  AssetMainCategory(id: 'daily', name: '日常消费', icon: '🍜', assetType: 'other', balanceLabel: '余额', balanceUnit: '元'),
  AssetMainCategory(id: 'travel', name: '商旅出行', icon: '✈️', assetType: 'points', balanceLabel: '积分/里程', balanceUnit: '里程'),
  AssetMainCategory(id: 'commute', name: '通勤出行', icon: '🚗', assetType: 'stored_value', balanceLabel: '余额', balanceUnit: '元'),
  AssetMainCategory(id: 'telecom', name: '通信服务', icon: '📱', assetType: 'stored_value', balanceLabel: '余额', balanceUnit: '元'),
  AssetMainCategory(id: 'housing', name: '房产租赁', icon: '🏠', assetType: 'other', balanceLabel: '金额', balanceUnit: '元'),
  AssetMainCategory(id: 'media', name: '影音娱乐', icon: '🎬', assetType: 'subscription', balanceLabel: '费用', balanceUnit: '元'),
  AssetMainCategory(id: 'finance', name: '金融支付', icon: '💰', assetType: 'other', balanceLabel: '余额', balanceUnit: '元'),
  AssetMainCategory(id: 'tools', name: '工具服务', icon: '🛠️', assetType: 'subscription', balanceLabel: '费用', balanceUnit: '元'),
  AssetMainCategory(id: 'investing', name: '投资理财', icon: '📈', assetType: 'other', balanceLabel: '金额', balanceUnit: '元'),
  AssetMainCategory(id: 'digital', name: '数字内容', icon: '📚', assetType: 'other', balanceLabel: '数量', balanceUnit: '个'),
  AssetMainCategory(id: 'benefits', name: '权益保障', icon: '🎫', assetType: 'other', balanceLabel: '数量', balanceUnit: '次'),
  AssetMainCategory(id: 'other', name: '其他', icon: '📦', assetType: 'other', balanceLabel: '余额', balanceUnit: '个'),
];

const Set<String> assetCategoryIds = {
  'daily',
  'travel',
  'commute',
  'telecom',
  'housing',
  'media',
  'finance',
  'tools',
  'investing',
  'digital',
  'benefits',
  'other',
};

/// Converts category identifiers used by earlier releases to the canonical UI
/// categories. Unknown values fall back to `other` instead of disappearing from
/// category filters and charts.
String canonicalAssetCategoryId(String categoryId) {
  const legacyAliases = {
    // 最早的分类ID
    'points': 'daily',           // 旧"积分卡" → 日常消费（最多）
    'stored': 'daily',           // 旧"预存卡" → 日常消费（最多）
    'subscription': 'media',     // 旧"订阅" → 影音娱乐（最多）
    'money': 'finance',
    'tools': 'tools',
    'benefits': 'benefits',
    'digital': 'digital',
    'gaming': 'media', // 游戏并入娱乐影音（2026-10-29 分类锁死）
    'investing': 'investing',
    // 中间版本的分类ID
    'prepaid_points': 'daily',
    'prepaid_stored': 'daily',
    'prepaid_subscription': 'media',
    'prepaid_other': 'other',
    // C-2a：旧版「权益场景」key 曾直接写入 category_id。
    // 新增页有 _legacySceneToCategory 归一化，但统计/筛选/导入导出走这里，
    // 不补这张表就会出现「历史资产显示成其他」的静默降级。
    'shopping': 'daily',
    'food': 'daily',
    'entertainment': 'media',
    'service': 'tools',
    'life': 'housing',
    'health': 'benefits',
    'education': 'digital',
    'pet': 'other',
  };
  final normalized = legacyAliases[categoryId] ?? categoryId;
  return assetCategoryIds.contains(normalized) ? normalized : 'other';
}

/// 分类显示名称的唯一出口（创建/导出/统计共用）。
String assetCategoryDisplayName(String categoryId) {
  final canonical = canonicalAssetCategoryId(categoryId);
  for (final category in assetCategories) {
    if (category.id == canonical) return category.name;
  }
  return canonical;
}

/// 导入兼容：接受中文名称、历史 ID 或现行 ID，统一返回分类 ID。
String assetCategoryIdFromInput(String input) {
  if (input.isEmpty) return 'other';
  for (final category in assetCategories) {
    if (category.name == input) return category.id;
  }
  return canonicalAssetCategoryId(input);
}

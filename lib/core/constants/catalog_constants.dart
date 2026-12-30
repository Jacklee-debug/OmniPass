/// 分类清单唯一出口（2026-10-29 锁死）。
///
/// 三层关系：商户类型（54，全局唯一）→ 推荐 权益类型（42 = 通用 5 + 专属 37）→ 决定 场景（12）。
/// 规则：
///  - 场景只由权益类型或商户兜底推出，用户不选、不可新建；
///  - 通用形态（sceneId 为空）不绑场景，按「商户历史 → 商户默认 → 其他」解析；
///  - 未知一律落「其他」，且「其他」正常参与统计；
///  - 清单随版本发布，只增不改，id 永不复用。
library;

/// 清单版本：写入导出文件与账户偏好，便于日后对账。
const String catalogVersion = '2026.10.31.1';

/// 场景（12 项，锁定）。
class CatalogScene {
  const CatalogScene(this.id, this.name, this.emoji, this.scope);

  final String id;
  final String name;
  final String emoji;
  final String scope;
}

const List<CatalogScene> catalogScenes = [
  CatalogScene('daily', '日常消费', '🍜', '超市、餐饮、电商、生活服务'),
  CatalogScene('travel', '出行旅行', '✈️', '出差、旅游、度假、航空、酒店、景区'),
  CatalogScene('commute', '通勤出行', '🚗', '打车、公交地铁、停车、加油充电、代驾'),
  CatalogScene('telecom', '通信服务', '📱', '套餐、宽带、流量'),
  CatalogScene('housing', '房产居住', '🏠', '租赁、车位、物业、押金'),
  CatalogScene('media', '娱乐影音', '🎬', '影视、音乐、游戏、影院、网吧'),
  CatalogScene('finance', '金融支付', '💰', '银行卡、支付账户、消费信贷'),
  CatalogScene('investing', '投资理财', '📈', '证券、基金、理财、数字资产'),
  CatalogScene('digital', '教育学习', '📚', '学科、兴趣、学历'),
  CatalogScene('tools', '工具服务', '🛠️', '软件、云、AI、开发者、素材'),
  CatalogScene('benefits', '权益保障', '🎫', '保险、保修、健身、体检、会籍'),
  CatalogScene('other', '其他', '📦', '兜底，正常参与统计'),
];

/// 商户类型（54 项，全局唯一；默认场景仅用于兜底，不绑定）。
class CatalogMerchantType {
  const CatalogMerchantType(
    this.id,
    this.name,
    this.group,
    this.defaultSceneId,
  );

  final String id;
  final String name;
  final String group;
  final String defaultSceneId;
}

const List<CatalogMerchantType> catalogMerchantTypes = [
  CatalogMerchantType('mt_airline', '航空公司', '出行住宿', 'travel'),
  CatalogMerchantType('mt_hotel', '酒店住宿', '出行住宿', 'travel'),
  CatalogMerchantType('mt_rail', '铁路客运', '出行住宿', 'travel'),
  CatalogMerchantType('mt_ota', '在线旅游平台', '出行住宿', 'travel'),
  CatalogMerchantType('mt_park_attraction', '景区与乐园', '出行住宿', 'travel'),
  CatalogMerchantType('mt_resort', '度假民宿', '出行住宿', 'travel'),
  CatalogMerchantType('mt_car_rental', '租车公司', '出行住宿', 'travel'),
  CatalogMerchantType('mt_ride_hailing', '网约车平台', '出行住宿', 'commute'),
  CatalogMerchantType('mt_taxi', '出租车公司', '出行住宿', 'commute'),
  CatalogMerchantType('mt_public_transit', '公共交通', '出行住宿', 'commute'),
  CatalogMerchantType('mt_car_sharing', '共享汽车/分时租赁', '出行住宿', 'commute'),
  CatalogMerchantType('mt_designated_driver', '代驾服务', '出行住宿', 'commute'),
  CatalogMerchantType('mt_parking', '停车服务', '出行住宿', 'commute'),
  CatalogMerchantType('mt_fuel_charge', '加油充电', '出行住宿', 'commute'),
  CatalogMerchantType('mt_mobile_operator', '移动运营商', '通信', 'telecom'),
  CatalogMerchantType('mt_broadband', '宽带运营商', '通信', 'telecom'),
  CatalogMerchantType('mt_mvno', '虚拟运营商/流量卡', '通信', 'telecom'),
  CatalogMerchantType('mt_cable_tv', '有线电视/IPTV', '通信', 'telecom'),
  CatalogMerchantType('mt_property', '物业公司', '居住', 'housing'),
  CatalogMerchantType('mt_landlord', '个人房东', '居住', 'housing'),
  CatalogMerchantType('mt_real_estate', '地产中介/开发商', '居住', 'housing'),
  CatalogMerchantType('mt_supermarket', '超市便利', '零售餐饮', 'daily'),
  CatalogMerchantType('mt_ecommerce', '电商平台', '零售餐饮', 'daily'),
  CatalogMerchantType('mt_restaurant', '餐饮', '零售餐饮', 'daily'),
  CatalogMerchantType('mt_retail', '零售百货', '零售餐饮', 'daily'),
  CatalogMerchantType('mt_life_service', '生活服务', '零售餐饮', 'daily'),
  CatalogMerchantType('mt_bank', '银行', '金融', 'finance'),
  CatalogMerchantType('mt_payment', '支付工具', '金融', 'finance'),
  CatalogMerchantType('mt_consumer_finance', '消费金融', '金融', 'finance'),
  CatalogMerchantType('mt_broker', '证券公司', '金融', 'investing'),
  CatalogMerchantType('mt_fund_platform', '基金平台', '金融', 'investing'),
  CatalogMerchantType('mt_crypto_platform', '数字资产平台', '金融', 'investing'),
  CatalogMerchantType('mt_insurer', '保险公司', '保险健康', 'benefits'),
  CatalogMerchantType('mt_after_sales', '厂商售后', '保险健康', 'benefits'),
  CatalogMerchantType('mt_gym', '健身场馆', '保险健康', 'benefits'),
  CatalogMerchantType('mt_health_check', '体检机构/医院', '保险健康', 'benefits'),
  CatalogMerchantType('mt_club', '会籍俱乐部', '保险健康', 'benefits'),
  CatalogMerchantType('mt_video_platform', '在线影视', '娱乐', 'media'),
  CatalogMerchantType('mt_game_platform', '在线游戏', '娱乐', 'media'),
  CatalogMerchantType('mt_cable_media', '家庭电视', '娱乐', 'media'),
  CatalogMerchantType('mt_cinema', '线下影院', '娱乐', 'media'),
  CatalogMerchantType('mt_internet_cafe', '网吧电竞', '娱乐', 'media'),
  CatalogMerchantType('mt_subject_training', '学科培训机构', '教育', 'digital'),
  CatalogMerchantType('mt_interest_training', '兴趣培训机构', '教育', 'digital'),
  CatalogMerchantType('mt_cert_training', '证书培训机构', '教育', 'digital'),
  CatalogMerchantType('mt_school', '学校/院校', '教育', 'digital'),
  CatalogMerchantType('mt_cloud', '云服务商', '工具内容', 'tools'),
  CatalogMerchantType('mt_ai_service', 'AI 服务', '工具内容', 'tools'),
  CatalogMerchantType('mt_productivity', '办公协作', '工具内容', 'tools'),
  CatalogMerchantType('mt_developer_platform', '开发者平台', '工具内容', 'tools'),
  CatalogMerchantType('mt_asset_library', '素材库', '工具内容', 'tools'),
  CatalogMerchantType('mt_logistics', '快递物流', '其他', 'other'),
  CatalogMerchantType('mt_pet', '宠物服务', '其他', 'other'),
  CatalogMerchantType('mt_other', '其他', '其他', 'other'),
];

/// 权益类型（42 项）：sceneId 为空表示通用形态（跨场景）。
class CatalogVariety {
  const CatalogVariety(this.name, this.sceneId);

  final String name;
  final String? sceneId;

  bool get isGeneric => sceneId == null;
}

/// 通用形态（5）：不绑场景，是否符合某商户由组合表决定。
const List<String> catalogGenericVarieties = [
  '会员卡',
  '储值预存卡',
  '次卡',
  '优惠券包',
  '积分账户',
];

const List<CatalogVariety> catalogVarieties = [
  CatalogVariety('会员卡', null),
  CatalogVariety('储值预存卡', null),
  CatalogVariety('次卡', null),
  CatalogVariety('优惠券包', null),
  CatalogVariety('积分账户', null),
  CatalogVariety('里程账户', 'travel'),
  CatalogVariety('机场贵宾权益', 'travel'),
  CatalogVariety('公交地铁卡', 'commute'),
  CatalogVariety('停车月卡', 'commute'),
  CatalogVariety('代驾服务包', 'commute'),
  CatalogVariety('通信套餐', 'telecom'),
  CatalogVariety('预付话费', 'telecom'),
  CatalogVariety('宽带套餐', 'telecom'),
  CatalogVariety('租赁合同', 'housing'),
  CatalogVariety('车位租赁', 'housing'),
  CatalogVariety('物业预存', 'housing'),
  CatalogVariety('电影票', 'media'),
  CatalogVariety('游戏账号', 'media'),
  CatalogVariety('游戏装备', 'media'),
  CatalogVariety('信用卡', 'finance'),
  CatalogVariety('储蓄卡', 'finance'),
  CatalogVariety('支付账户', 'finance'),
  CatalogVariety('消费贷账户', 'finance'),
  CatalogVariety('基金持仓', 'investing'),
  CatalogVariety('股票账户', 'investing'),
  CatalogVariety('理财产品', 'investing'),
  CatalogVariety('数字资产账户', 'investing'),
  CatalogVariety('贵金属持仓', 'investing'),
  CatalogVariety('学科课程包', 'digital'),
  CatalogVariety('兴趣课程包', 'digital'),
  CatalogVariety('学历项目', 'digital'),
  CatalogVariety('软件订阅', 'tools'),
  CatalogVariety('云资源', 'tools'),
  CatalogVariety('域名', 'tools'),
  CatalogVariety('软件授权', 'tools'),
  CatalogVariety('API 额度', 'tools'),
  CatalogVariety('账号与凭证', 'tools'),
  CatalogVariety('电子合同', 'tools'),
  CatalogVariety('保险', 'benefits'),
  CatalogVariety('保修权益', 'benefits'),
  CatalogVariety('体检套餐', 'benefits'),
  CatalogVariety('其他', 'other'),
];

/// 通用形态 × 商户类型 组合表（270 个组合中出现 141 个）。
/// 未列出的组合表示该商户没有这种形态，选单里不显示。
const Map<String, List<String>> genericVarietiesByMerchantType = {
  '航空公司': ['会员卡', '优惠券包', '积分账户'],
  '酒店住宿': ['会员卡', '优惠券包', '积分账户'],
  '铁路客运': ['会员卡', '优惠券包', '积分账户'],
  '在线旅游平台': ['会员卡', '优惠券包', '积分账户'],
  '景区与乐园': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '度假民宿': ['会员卡', '优惠券包'],
  '租车公司': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '网约车平台': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '出租车公司': ['优惠券包'],
  '公共交通': ['储值预存卡'],
  '共享汽车/分时租赁': ['会员卡', '储值预存卡', '优惠券包'],
  '代驾服务': ['会员卡', '次卡', '优惠券包'],
  '停车服务': ['会员卡', '储值预存卡', '优惠券包'],
  '加油充电': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '移动运营商': ['会员卡', '储值预存卡', '积分账户'],
  '宽带运营商': ['储值预存卡'],
  '虚拟运营商/流量卡': ['储值预存卡'],
  '有线电视/IPTV': ['储值预存卡'],
  '物业公司': ['会员卡', '储值预存卡'],
  '个人房东': [],
  '地产中介/开发商': [],
  '超市便利': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '电商平台': ['会员卡', '优惠券包', '积分账户'],
  '餐饮': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '零售百货': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '生活服务': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '银行': ['会员卡', '优惠券包', '积分账户'],
  '支付工具': ['会员卡', '优惠券包', '积分账户'],
  '消费金融': ['会员卡', '优惠券包'],
  '证券公司': ['积分账户'],
  '基金平台': ['积分账户'],
  '数字资产平台': ['积分账户'],
  '保险公司': [],
  '厂商售后': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '健身场馆': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '体检机构/医院': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '会籍俱乐部': ['会员卡', '储值预存卡', '次卡', '积分账户'],
  '在线影视': ['会员卡', '储值预存卡', '优惠券包'],
  '在线游戏': ['会员卡', '储值预存卡', '优惠券包', '积分账户'],
  '家庭电视': ['储值预存卡'],
  '线下影院': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '网吧电竞': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '学科培训机构': ['储值预存卡', '次卡'],
  '兴趣培训机构': ['储值预存卡', '次卡'],
  '证书培训机构': [],
  '学校/院校': ['储值预存卡'],
  '云服务商': ['储值预存卡'],
  'AI 服务': ['储值预存卡'],
  '办公协作': ['会员卡'],
  '开发者平台': ['会员卡', '储值预存卡'],
  '素材库': ['会员卡', '次卡'],
  '快递物流': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '宠物服务': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '其他': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
};

/// 按 id 找场景。
CatalogScene? catalogSceneById(String id) {
  for (final s in catalogScenes) {
    if (s.id == id) return s;
  }
  return null;
}

/// 按名称找商户类型。
CatalogMerchantType? catalogMerchantTypeByName(String name) {
  for (final m in catalogMerchantTypes) {
    if (m.name == name) return m;
  }
  return null;
}

/// 权益类型定义（未知返回 null）。
CatalogVariety? catalogVarietyByName(String name) {
  for (final v in catalogVarieties) {
    if (v.name == name) return v;
  }
  return null;
}

/// 商户地域/海外标识（与商户类型分开：地区不是分类）。
const List<String> catalogMerchantRegions = [
  '未限定/通用',
  '中国大陆',
  '海外-美国',
  '海外-香港',
  '海外-全球',
  '全球/地区账户',
];

/// 预置商户名 → 商户类型名（含短名匹配）。
///
/// 用来纠正「系统预置商户的 platform_category_id 指向了错误类型」的老库：
/// 这类偏差会让 ChatGPT、阿里云服务器 这类工具类商户被当成出行类，
/// 权益类型下拉于是列出里程/机场贵宾等无关项。
String? catalogMerchantTypeForName(String? name) {
  final target = name?.trim().toLowerCase();
  if (target == null || target.isEmpty) return null;
  for (final seed in catalogMerchantSeeds) {
    if (seed.$1.toLowerCase() == target || seed.$2.toLowerCase() == target) {
      return seed.$4;
    }
  }
  return null;
}

/// 预置商户的默认地域（未收录返回 null）。
String? catalogMerchantRegionForName(String? name) {
  final target = name?.trim().toLowerCase();
  if (target == null || target.isEmpty) return null;
  for (final seed in catalogMerchantSeeds) {
    if (seed.$1.toLowerCase() == target || seed.$2.toLowerCase() == target) {
      return seed.$5;
    }
  }
  return null;
}

/// Display aliases must not change stored IDs, template keys or currency.
String merchantDisplayName(String name, {required bool system}) {
  if (!system) return name;
  return switch (name.toLowerCase()) {
    'chatgpt' || 'openai api' => 'OpenAI · $name',
    'apple store' => 'App Store · $name',
    _ => name,
  };
}

/// Compare only merchants visible to the current owner. Search filters must
/// not hide a collision, and a displayed label must never become a lookup key.
Set<String> duplicateMerchantNames(Iterable<String> names) {
  final seen = <String>{};
  final duplicates = <String>{};
  for (final name in names) {
    final key = name.trim().toLowerCase();
    if (!seen.add(key)) duplicates.add(key);
  }
  return duplicates;
}

String merchantChoiceLabel(
  String name, {
  required int id,
  required bool system,
  required Set<String> duplicates,
}) {
  final title = merchantDisplayName(name, system: system);
  if (!duplicates.contains(name.trim().toLowerCase())) return title;
  return system ? '系统 · $title' : '个人 #$id · $title';
}

/// 已知按外币计价的商户 → 订阅定价币种。
///
/// 只用于「每期约定价 / 续费参考价 / 原价」的默认币种，**不参与人民币合计**：
/// 统计口径仍然只看带折算依据的实付金额。商户名按忽略大小写匹配。
const Map<String, String> merchantDefaultCurrencies = {
  'ChatGPT': 'USD',
  'OpenAI': 'USD',
  'Claude': 'USD',
  'Mimo': 'USD',
  'Gemini': 'USD',
  'Netflix': 'USD',
  'Spotify': 'USD',
  'YouTube': 'USD',
  'Steam': 'USD',
  'PlayStation': 'USD',
  'Nintendo': 'USD',
  'Adobe Creative Cloud': 'USD',
  'Office 365': 'USD',
  'iCloud': 'USD',
  'Google One': 'USD',
  'GitHub': 'USD',
  'App Store': 'USD',
  '香港流量卡': 'HKD',
  '日本流量卡': 'JPY',
};

/// 商户的默认定价币种；清单里没有就返回 null（由调用方回落到 CNY）。
String? defaultCurrencyForMerchant(String? merchantName) {
  final name = merchantName?.trim();
  if (name == null || name.isEmpty) return null;
  for (final entry in merchantDefaultCurrencies.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
  }
  return null;
}

/// 该商户类型可用的通用形态（组合表过滤；未知商户返回空）。
List<String> genericVarietiesForMerchantType(String? merchantTypeName) {
  if (merchantTypeName == null) return const [];
  return genericVarietiesByMerchantType[merchantTypeName] ?? const [];
}

/// 该商户类型的专属形态（= 其默认场景下的专属类型）。
List<String> specificVarietiesForMerchantType(String? merchantTypeName) {
  final type = merchantTypeName == null
      ? null
      : catalogMerchantTypeByName(merchantTypeName);
  if (type == null) return const [];
  return [
    for (final v in catalogVarieties)
      if (v.sceneId == type.defaultSceneId) v.name,
  ];
}

/// 确认稿的行业顺序。低相关选项仍可从完整清单选择。
const Map<String, List<String>> varietiesByMerchantTypeOverride = {
  '航空公司': ['会员卡', '里程账户', '积分账户', '机场贵宾权益'],
  '酒店住宿': ['会员卡', '积分账户', '储值预存卡', '优惠券包'],
  '铁路客运': ['会员卡', '积分账户', '次卡'],
  '在线旅游平台': ['会员卡', '积分账户', '优惠券包', '机场贵宾权益'],
  '景区与乐园': ['会员卡', '次卡', '储值预存卡', '优惠券包'],
  '度假民宿': ['会员卡', '次卡'],
  '租车公司': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '网约车平台': ['会员卡', '储值预存卡', '次卡', '积分账户'],
  '出租车公司': ['储值预存卡', '次卡'],
  '公共交通': ['公交地铁卡', '储值预存卡'],
  '共享汽车/分时租赁': ['会员卡', '储值预存卡', '次卡'],
  '代驾服务': ['会员卡', '代驾服务包'],
  '停车服务': ['储值预存卡', '停车月卡', '次卡', '会员卡'],
  '加油充电': ['储值预存卡', '积分账户', '会员卡'],
  '移动运营商': ['通信套餐', '预付话费', '会员卡', '储值预存卡', '积分账户'],
  '宽带运营商': ['宽带套餐', '储值预存卡', '通信套餐'],
  '虚拟运营商/流量卡': ['通信套餐', '预付话费', '储值预存卡'],
  '有线电视/IPTV': ['通信套餐', '宽带套餐', '会员卡', '储值预存卡'],
  '物业公司': ['车位租赁', '物业预存', '储值预存卡', '租赁合同'],
  '个人房东': ['租赁合同', '车位租赁'],
  '地产中介/开发商': ['租赁合同', '车位租赁'],
  '超市便利': ['会员卡', '储值预存卡', '积分账户', '优惠券包'],
  '电商平台': ['会员卡', '积分账户', '储值预存卡', '优惠券包'],
  '餐饮': ['储值预存卡', '次卡', '积分账户', '会员卡', '优惠券包'],
  '零售百货': ['会员卡', '储值预存卡', '积分账户', '保修权益', '优惠券包'],
  '生活服务': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '银行': ['信用卡', '储蓄卡', '消费贷账户', '积分账户', '支付账户'],
  '支付工具': ['支付账户', '消费贷账户', '会员卡', '积分账户'],
  '消费金融': ['消费贷账户', '支付账户'],
  '证券公司': ['基金持仓', '股票账户', '理财产品', '贵金属持仓'],
  '基金平台': ['基金持仓', '理财产品'],
  '数字资产平台': ['数字资产账户'],
  '保险公司': ['保险'],
  '厂商售后': ['保修权益', '次卡'],
  '健身场馆': ['会员卡', '储值预存卡', '次卡', '优惠券包'],
  '体检机构/医院': ['次卡', '体检套餐', '储值预存卡', '优惠券包'],
  '会籍俱乐部': ['会员卡', '储值预存卡', '次卡', '积分账户', '优惠券包'],
  '在线影视': ['会员卡', '储值预存卡'],
  '在线游戏': ['会员卡', '储值预存卡', '游戏账号', '优惠券包', '积分账户', '游戏装备'],
  '家庭电视': ['会员卡', '通信套餐', '储值预存卡'],
  '线下影院': ['会员卡', '储值预存卡', '电影票', '次卡', '优惠券包'],
  '网吧电竞': ['会员卡', '储值预存卡', '次卡'],
  '学科培训机构': ['次卡', '学科课程包', '储值预存卡'],
  '兴趣培训机构': ['次卡', '兴趣课程包', '储值预存卡'],
  '证书培训机构': ['学科课程包', '次卡'],
  '学校/院校': ['学科课程包', '学历项目', '储值预存卡', '兴趣课程包'],
  '云服务商': ['储值预存卡', '软件订阅', '云资源', '域名', '软件授权', 'API 额度', '账号与凭证'],
  'AI 服务': ['软件订阅', 'API 额度', '账号与凭证', '储值预存卡', '云资源', '软件授权'],
  '办公协作': ['软件订阅', '软件授权', '账号与凭证', '电子合同'],
  '开发者平台': ['软件订阅', 'API 额度', '账号与凭证', '储值预存卡', '云资源', '域名', '软件授权'],
  '素材库': ['次卡', '软件订阅', '软件授权', '会员卡', '账号与凭证'],
  '快递物流': ['会员卡', '储值预存卡', '次卡', '积分账户'],
  '宠物服务': ['会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
  '其他': ['其他', '会员卡', '储值预存卡', '次卡', '优惠券包', '积分账户'],
};

/// 该商户类型可选的权益类型全集：通用（组合表过滤）+ 专属。
List<String> varietiesForMerchantType(String? merchantTypeName) {
  // 审查修订版显式表优先：产品逐条审核过，不再用「通用 + 专属」推。
  final reviewed = varietiesByMerchantTypeOverride[merchantTypeName];
  if (reviewed != null) {
    return [
      for (final v in reviewed)
        if (catalogVarietyByName(v) != null) v,
    ];
  }
  return [
    ...genericVarietiesForMerchantType(merchantTypeName),
    ...specificVarietiesForMerchantType(merchantTypeName),
  ];
}

/// 场景解析：专属型直接用；通用型按 商户历史 → 商户默认 → 其他。
String resolveSceneId({
  required String varietyName,
  String? merchantTypeName,
  String? learnedSceneId,
}) {
  final variety = catalogVarietyByName(varietyName);
  final own = variety?.sceneId;
  if (own != null) return own;
  if (learnedSceneId != null && catalogSceneById(learnedSceneId) != null) {
    return learnedSceneId;
  }
  final type = merchantTypeName == null
      ? null
      : catalogMerchantTypeByName(merchantTypeName);
  return type?.defaultSceneId ?? 'other';
}

/// 场景显示名（未知 id 落「其他」）。
String sceneNameById(String id) =>
    (catalogSceneById(id) ?? catalogSceneById('other')!).name;

/// 商户类型显示名（未知返回「其他」）。
String merchantTypeNameOrOther(String? name) =>
    (name != null && catalogMerchantTypeByName(name) != null) ? name : '其他';

/// 某场景下的专属权益类型（按清单顺序）。
List<String> varietiesForScene(String? sceneId) {
  if (sceneId == null) return const [];
  return [
    for (final v in catalogVarieties)
      if (v.sceneId == sceneId) v.name,
  ];
}

/// 全部权益类型名称（42 项）。
List<String> allCatalogVarietyNames() => [
  for (final v in catalogVarieties) v.name,
];

/// 权益类型 → 默认条目模板。
///
/// 用户选完权益类型后，条目、周期、单位应自动就位，
/// 不该出现「软件授权却只有一条余额 0.00 元」这种事实错误。
class CatalogItemTemplate {
  const CatalogItemTemplate(
    this.type,
    this.name, {
    this.unit = '',
    this.renewCycle = 'none',
    this.autoRenew = false,
  });

  /// balance / times / points / mileage / service / credit / debt
  final String type;
  final String name;
  final String unit;

  /// none / monthly / quarterly / yearly
  final String renewCycle;
  final bool autoRenew;
}

const Map<String, List<CatalogItemTemplate>> catalogDefaultTemplates = {
  '软件订阅': [CatalogItemTemplate('service', '服务期', renewCycle: 'monthly')],
  '软件授权': [CatalogItemTemplate('service', '授权有效期')],
  'API 额度': [CatalogItemTemplate('usage_quota', 'API 用量包')],
  '云资源': [CatalogItemTemplate('service', '服务期')],
  '域名': [CatalogItemTemplate('service', '注册有效期', renewCycle: 'yearly')],
  '租赁合同': [CatalogItemTemplate('service', '合同有效期')],
  '停车月卡': [CatalogItemTemplate('service', '服务期')],
  '车位租赁': [CatalogItemTemplate('service', '合同有效期')],
  '物业预存': [CatalogItemTemplate('balance', '物业预存')],
  '电子合同': [CatalogItemTemplate('service', '合同有效期')],
  '会员卡': [CatalogItemTemplate('service', '会员期', renewCycle: 'yearly')],
  '储值预存卡': [CatalogItemTemplate('balance', '储值余额', unit: '元')],
  '次卡': [CatalogItemTemplate('times', '可用次数', unit: '次')],
  '优惠券包': [CatalogItemTemplate('ticket', '优惠券', unit: '张')],
  '积分账户': [CatalogItemTemplate('points', '积分', unit: '分')],
  '里程账户': [CatalogItemTemplate('mileage', '里程', unit: '里程')],
  '信用卡': [CatalogItemTemplate('credit', '信用额度', unit: '元')],
  '储蓄卡': [CatalogItemTemplate('balance', '账户余额', unit: '元')],
  '通信套餐': [CatalogItemTemplate('service', '套餐期', renewCycle: 'monthly')],
  '宽带套餐': [CatalogItemTemplate('service', '宽带期', renewCycle: 'yearly')],
  '预付话费': [CatalogItemTemplate('balance', '话费余额', unit: '元')],
  '电影票': [CatalogItemTemplate('ticket', '电影票数', unit: '张')],
  '保险': [CatalogItemTemplate('service', '保障期')],
  '保修权益': [CatalogItemTemplate('service', '保修期')],
  '体检套餐': [CatalogItemTemplate('times', '可用次数', unit: '次')],
};

/// 某权益类型的推荐条目；没有配置时留空，由用户添加事实条目。
List<CatalogItemTemplate> catalogDefaultTemplatesFor(
  String variety, {
  String merchantName = '',
}) {
  final name = merchantName.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  if (variety == '储值预存卡' &&
      const ['deepseek', 'openai', 'chatgpt'].any(name.contains)) {
    return const [CatalogItemTemplate('balance', 'API 余额', unit: '元')];
  }
  return catalogDefaultTemplates[variety] ?? const [];
}

/// 预置商户 → 商户类型（清单锁死：商户只能选，不能新建类型）。
/// 种子数据与「按名称校正商户类型」共用同一份，避免两处漂移。
const List<(String, String, String, String, String)> catalogMerchantSeeds = [
  // (商户, 简称, 大类, 商户类型, 地域/海外标识)
  ('ChatGPT', 'ChatGPT', 'tools', 'AI 服务', '未限定/通用'),
  ('Mimo', 'Mimo', 'tools', 'AI 服务', '未限定/通用'),
  ('美区服务器', '美区服务器', 'tools', '云服务商', '海外-美国'),
  ('iCloud', 'iCloud', 'tools', '云服务商', '未限定/通用'),
  ('百度网盘', '百度网盘', 'tools', '云服务商', '未限定/通用'),
  ('腾讯云服务器', '腾讯云', 'tools', '云服务商', '未限定/通用'),
  ('阿里云服务器', '阿里云', 'tools', '云服务商', '未限定/通用'),
  ('阿里云盘', '阿里云盘', 'tools', '云服务商', '未限定/通用'),
  ('Adobe Creative Cloud', 'Adobe', 'tools', '办公协作', '未限定/通用'),
  ('Office 365', 'Office', 'tools', '办公协作', '未限定/通用'),
  ('中国石化', '中石化', 'energy', '加油充电', '未限定/通用'),
  ('中国石油', '中石油', 'energy', '加油充电', '未限定/通用'),
  ('Netflix', 'Netflix', 'media', '在线影视', '未限定/通用'),
  ('Spotify', 'Spotify', 'media', '在线影视', '未限定/通用'),
  ('优酷', '优酷', 'media', '在线影视', '未限定/通用'),
  ('爱奇艺', '爱奇艺', 'media', '在线影视', '未限定/通用'),
  ('网易云音乐', '网易云', 'media', '在线影视', '未限定/通用'),
  ('腾讯视频', '腾讯视频', 'media', '在线影视', '未限定/通用'),
  ('Nintendo', 'NS', 'gaming', '在线游戏', '未限定/通用'),
  ('PlayStation', 'PS', 'gaming', '在线游戏', '未限定/通用'),
  ('Steam', 'Steam', 'gaming', '在线游戏', '未限定/通用'),
  ('学习网站', '学习网站', 'education', '学科培训机构', '未限定/通用'),
  ('云闪付', '云闪付', 'payment', '支付工具', '未限定/通用'),
  ('微信支付', '微信', 'payment', '支付工具', '未限定/通用'),
  ('支付宝', '支付宝', 'payment', '支付工具', '未限定/通用'),
  ('京东', '京东', 'retail', '电商平台', '未限定/通用'),
  ('拼多多', '拼多多', 'retail', '电商平台', '未限定/通用'),
  ('淘宝', '淘宝', 'retail', '电商平台', '未限定/通用'),
  ('美国手机卡', '美国卡', 'telecom', '移动运营商', '海外-美国'),
  ('香港流量卡', '香港卡', 'telecom', '移动运营商', '海外-香港'),
  ('滴滴出行', '滴滴', 'transport', '网约车平台', '未限定/通用'),
  ('高德地图', '高德', 'transport', '网约车平台', '未限定/通用'),
  ('中国国航', '国航', 'transport', '航空公司', '未限定/通用'),
  ('南方航空', '南航', 'transport', '航空公司', '未限定/通用'),
  ('山姆超市', '山姆', 'retail', '超市便利', '未限定/通用'),
  ('永辉超市', '永辉', 'retail', '超市便利', '未限定/通用'),
  ('万豪酒店', '万豪', 'hotel', '酒店住宿', '未限定/通用'),
  ('华住会', '华住', 'hotel', '酒店住宿', '未限定/通用'),
  ('希尔顿酒店', '希尔顿', 'hotel', '酒店住宿', '未限定/通用'),
  ('中信银行', '中信', 'finance', '银行', '未限定/通用'),
  ('工商银行', '工行', 'finance', '银行', '未限定/通用'),
  ('招商银行', '招行', 'finance', '银行', '未限定/通用'),
  ('浦发银行', '浦发', 'finance', '银行', '未限定/通用'),
  ('乡村基', '乡村基', 'food', '餐饮', '未限定/通用'),
  ('德克士', '德克士', 'food', '餐饮', '未限定/通用'),
  ('星巴克', '星巴克', 'food', '餐饮', '未限定/通用'),
  ('瑞幸咖啡', '瑞幸', 'food', '餐饮', '未限定/通用'),
  ('肯德基', '肯德基', 'food', '餐饮', '未限定/通用'),
  ('麦当劳', '麦当劳', 'food', '餐饮', '未限定/通用'),
  ('AWS', 'AWS', 'tools', '云服务商', '海外-全球'),
  ('Google Cloud', 'GCP', 'tools', '云服务商', '海外-全球'),
  ('Microsoft Azure', 'Azure', 'tools', '云服务商', '海外-全球'),
  ('Cloudflare', 'Cloudflare', 'tools', '开发者平台', '海外-全球'),
  ('GitHub', 'GitHub', 'tools', '开发者平台', '海外-全球'),
  ('GitLab', 'GitLab', 'tools', '开发者平台', '海外-全球'),
  ('OpenAI API', 'OpenAI API', 'tools', '开发者平台', '海外-全球'),
  ('Google Workspace', 'Google Workspace', 'tools', '办公协作', '海外-全球'),
  ('Dropbox', 'Dropbox', 'tools', '云服务商', '海外-全球'),
  ('OneDrive', 'OneDrive', 'tools', '云服务商', '海外-全球'),
  ('PayPal', 'PayPal', 'payment', '支付工具', '海外-全球'),
  ('Apple Pay', 'Apple Pay', 'payment', '支付工具', '海外-全球'),
  ('Wise', 'Wise', 'finance', '支付工具', '海外-全球'),
  ('香港银行卡', '香港银行卡', 'finance', '银行', '海外-香港'),
  ('美国银行卡', '美国银行卡', 'finance', '银行', '海外-美国'),
  ('香港手机号', '香港手机号', 'telecom', '移动运营商', '海外-香港'),
  ('美国手机号', '美国手机号', 'telecom', '移动运营商', '海外-美国'),
  ('Google Play', 'Google Play', 'media', '在线游戏', '海外-全球'),
  ('Amazon', 'Amazon', 'retail', '电商平台', '海外-全球'),
  ('Apple Store', 'Apple Store', 'tools', '电商平台', '全球/地区账户'),
  ('Costco', 'Costco', 'retail', '超市便利', '海外-全球'),
  ('Disney+', 'Disney+', 'media', '在线影视', '海外-全球'),
  ('YouTube Premium', 'YouTube', 'media', '在线影视', '海外-全球'),
  ('小红书', '小红书', 'media', '生活服务', '中国大陆'),
  ('抖音', '抖音', 'media', '生活服务', '中国大陆'),
  ('携程', '携程', 'transport', '在线旅游平台', '中国大陆'),
  ('飞猪', '飞猪', 'transport', '在线旅游平台', '中国大陆'),
  ('美团', '美团', 'retail', '生活服务', '中国大陆'),
  ('淘宝闪购', '淘宝闪购', 'retail', '生活服务', '中国大陆'),
  ('盒马', '盒马', 'retail', '超市便利', '中国大陆'),
  ('沃尔玛', '沃尔玛', 'retail', '超市便利', '全球/地区账户'),
  ('京东到家', '京东到家', 'retail', '生活服务', '中国大陆'),
  ('汉庭', '汉庭', 'hotel', '酒店住宿', '中国大陆'),
  ('洲际酒店', '洲际', 'hotel', '酒店住宿', '全球/地区账户'),
  ('航空里程联盟/账户', '航空里程', 'transport', '航空公司', '全球/地区账户'),
  ('Apple', 'Apple', 'tools', '办公协作', '全球/地区账户'),
];

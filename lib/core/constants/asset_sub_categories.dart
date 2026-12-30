// 子分类体系唯一出口（场景树：主分类 → 子分类 → 平台）。
// 主分类与子分类均为固定定义；平台为用户可维护对象。

class MainCategoryDef {
  final String key;
  final String emoji;
  final String label;
  const MainCategoryDef({required this.key, required this.emoji, required this.label});
}

class SubCategoryDef {
  final String label;
  final String platformCategoryKeyword;
  final List<String> merchantFilter;
  const SubCategoryDef({required this.label, required this.platformCategoryKeyword, this.merchantFilter = const []});
}

const List<MainCategoryDef> mainCategoryDefs = [
  MainCategoryDef(key: 'daily', emoji: '🍜', label: '日常消费'),
  MainCategoryDef(key: 'travel', emoji: '✈️', label: '商旅出行'),
  MainCategoryDef(key: 'commute', emoji: '🚗', label: '通勤出行'),
  MainCategoryDef(key: 'telecom', emoji: '📱', label: '通信服务'),
  MainCategoryDef(key: 'housing', emoji: '🏠', label: '房产租赁'),
  MainCategoryDef(key: 'media', emoji: '🎬', label: '影音娱乐'),
  MainCategoryDef(key: 'finance', emoji: '💰', label: '金融支付'),
  MainCategoryDef(key: 'tools', emoji: '🛠️', label: '工具服务'),
  MainCategoryDef(key: 'gaming', emoji: '🎮', label: '游戏'),
  MainCategoryDef(key: 'digital', emoji: '📚', label: '数字内容'),
  MainCategoryDef(key: 'benefits', emoji: '🎫', label: '权益保障'),
  MainCategoryDef(key: 'other', emoji: '📦', label: '其他'),
];
const Map<String, List<SubCategoryDef>> subCategoryDefs = {
  'daily': [
    SubCategoryDef(label: '超市卡', platformCategoryKeyword: '电商超市', merchantFilter: ['超市', '山姆', '永辉']),
    SubCategoryDef(label: '礼品卡', platformCategoryKeyword: '电商超市'),
    SubCategoryDef(label: '电商会员', platformCategoryKeyword: '电商超市'),
    SubCategoryDef(label: '餐饮储值卡', platformCategoryKeyword: '餐饮美食'),
    SubCategoryDef(label: '外卖会员', platformCategoryKeyword: '餐饮美食'),
    SubCategoryDef(label: '通用预付卡', platformCategoryKeyword: '电商超市'),
  ],
  'travel': [
    SubCategoryDef(label: '里程卡', platformCategoryKeyword: '航空'),
    SubCategoryDef(label: '酒店会员', platformCategoryKeyword: '酒店'),
    SubCategoryDef(label: '商旅会员', platformCategoryKeyword: '商旅'),
    SubCategoryDef(label: '加油卡', platformCategoryKeyword: '能源加油'),
  ],
  'commute': [
    SubCategoryDef(label: '打车会员', platformCategoryKeyword: '打车'),
  ],
  'telecom': [
    SubCategoryDef(label: '通信套餐', platformCategoryKeyword: '通信卡'),
  ],
  'housing': [
    SubCategoryDef(label: '租赁合同', platformCategoryKeyword: '租房'),
  ],
  'media': [
    SubCategoryDef(label: '音视频会员', platformCategoryKeyword: '影音娱乐'),
    SubCategoryDef(label: '电影票', platformCategoryKeyword: '影音娱乐'),
  ],
  'finance': [
    SubCategoryDef(label: '信用卡', platformCategoryKeyword: '银行'),
    SubCategoryDef(label: '储蓄卡', platformCategoryKeyword: '银行'),
    SubCategoryDef(label: '支付账户', platformCategoryKeyword: '支付'),
    SubCategoryDef(label: '数字资产', platformCategoryKeyword: '支付'),
    SubCategoryDef(label: '储值卡', platformCategoryKeyword: '金融'),
    SubCategoryDef(label: '保险', platformCategoryKeyword: '保险'),
  ],
  'tools': [
    SubCategoryDef(label: '软件订阅', platformCategoryKeyword: '软件'),
    SubCategoryDef(label: '云存储', platformCategoryKeyword: '云服务'),
    SubCategoryDef(label: '云服务器', platformCategoryKeyword: '云服务'),
    SubCategoryDef(label: '域名', platformCategoryKeyword: '云服务'),
    SubCategoryDef(label: '软件授权', platformCategoryKeyword: '软件'),
    SubCategoryDef(label: 'AI服务', platformCategoryKeyword: 'AI'),
    SubCategoryDef(label: '社交账号', platformCategoryKeyword: '社交'),
    SubCategoryDef(label: '数字身份', platformCategoryKeyword: '数字'),
    SubCategoryDef(label: '电子合同', platformCategoryKeyword: '数字'),
    SubCategoryDef(label: '次卡', platformCategoryKeyword: '服务'),
    SubCategoryDef(label: '会籍', platformCategoryKeyword: '服务'),
  ],
  'gaming': [
    SubCategoryDef(label: '游戏账号', platformCategoryKeyword: '游戏'),
    SubCategoryDef(label: '游戏装备', platformCategoryKeyword: '游戏'),
    SubCategoryDef(label: '游戏币', platformCategoryKeyword: '游戏'),
    SubCategoryDef(label: '游戏订阅', platformCategoryKeyword: '游戏'),
  ],
  'digital': [
    SubCategoryDef(label: '在线课程', platformCategoryKeyword: '教育'),
    SubCategoryDef(label: '电子书', platformCategoryKeyword: '阅读'),
    SubCategoryDef(label: '阅读与学习会员', platformCategoryKeyword: '阅读'),
  ],
  'benefits': [
    SubCategoryDef(label: '保修权益', platformCategoryKeyword: '保障'),
    SubCategoryDef(label: '数字保险', platformCategoryKeyword: '保险'),
  ],
  'other': [
    SubCategoryDef(label: '健身卡', platformCategoryKeyword: '健康'),
    SubCategoryDef(label: '会员', platformCategoryKeyword: '服务'),
    SubCategoryDef(label: '订阅服务', platformCategoryKeyword: '服务'),
    SubCategoryDef(label: '其他', platformCategoryKeyword: '通用'),
  ],
};

/// 全部子分类 label 平铺（添加权益等场景选择用）。
List<String> allSubCategoryLabels() => [
      for (final subs in subCategoryDefs.values)
        for (final s in subs) s.label,
    ];

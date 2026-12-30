import 'dart:convert';

import '../database/app_database.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/asset_categories.dart';
import '../core/constants/catalog_constants.dart';
import 'database_context.dart';
import 'preferences_writer.dart';
import 'session_notification_action.dart';
import '../core/constants/item_types.dart';

/// 一个推荐条目的结构，不包含用户当前余额或到期日期。
class EquityItemTemplate {
  final String type;
  final String name;
  final String baseline;
  final String unit;
  // null means an older template never stored a cycle. 'none' is explicit.
  final String? renewCycle;

  String cycleFor(String variety) {
    if (renewCycle != null) return renewCycle!;
    if (type != 'service') return 'none';
    final defaults = catalogDefaultTemplatesFor(variety);
    return defaults
            .where(
              (t) =>
                  t.type == type &&
                  t.name == name &&
                  (unit.isEmpty || unit == t.unit),
            )
            .firstOrNull
            ?.renewCycle ??
        'none';
  }

  const EquityItemTemplate({
    required this.type,
    required this.name,
    this.renewCycle,
    this.baseline = '',
    this.unit = '',
  });

  factory EquityItemTemplate.fromJson(Map<String, dynamic> json) =>
      EquityItemTemplate(
        type: json['type'] as String,
        name: json['name'] as String,
        renewCycle: json['renewCycle'] as String?,
        baseline: json['baseline'] as String? ?? '',
        unit: json['unit'] as String? ?? '',
      );

  factory EquityItemTemplate.fromLegacy(String raw) {
    final parts = raw.split('|');
    return EquityItemTemplate(
      type: parts.first.trim(),
      name: parts.length > 1 ? parts[1] : '',
      baseline: parts.length > 2 ? parts[2] : '',
    );
  }

  Map<String, String> toJson() => {
    'type': type,
    'name': name,
    'baseline': baseline,
    if (unit.isNotEmpty) 'unit': unit,
    if (renewCycle != null) 'renewCycle': renewCycle!,
  };

  @override
  bool operator ==(Object other) =>
      other is EquityItemTemplate &&
      type == other.type &&
      name == other.name &&
      baseline == other.baseline &&
      unit == other.unit &&
      renewCycle == other.renewCycle;

  @override
  int get hashCode => Object.hash(type, name, baseline, unit, renewCycle);
}

// 目录键和补偿快照必须绑定同一会话，即使写入期间已经切换账户。
typedef _CatalogScope = ({String key, String? owner, int epoch});

/// 完整建档快照；旧名称数据只读兼容，绑定 ID 需用户明确确认归属。
class MerchantEquityCatalog {
  final Map<String, List<EquityItemTemplate>> templates;
  final bool needsLegacyConfirmation;
  const MerchantEquityCatalog(
    this.templates, {
    this.needsLegacyConfirmation = false,
  });
}

/// Opaque, one-save capability. Constructed only by the owned boundary.
final class MerchantCatalogWriter {
  MerchantCatalogWriter._(
    this._database,
    this._write,
    this._catalog,
    this._scope,
  );
  final _CatalogScope _scope;
  final AppDatabase _database;
  final OwnedDatabaseWrite _write;
  final EquityCatalogService _catalog;
  Future<void>? _pending;
  Future<void> save(
    int id,
    String name,
    Map<String, List<EquityItemTemplate>> templates, {
    String? previousName,
    required Map<int, String> knownMerchants,
    bool adoptLegacy = false,
  }) {
    _write.claim(_database);
    return _pending = _catalog._saveMerchantCatalog(
      _database,
      _scope,
      id,
      name,
      templates,
      previousName: previousName,
      knownMerchants: knownMerchants,
      adoptLegacy: adoptLegacy,
    );
  }
}

/// 权益体系目录服务：权益场景 / 权益类型 / 商户多条目模板。
///
/// 固定清单来自代码常量，自定义与模板存
/// SharedPreferences（轻量，不入数据库）。
class EquityCatalogService {
  EquityCatalogService({
    DatabaseContext? context,
    PreferencesWriter? writer,
    Future<String?> Function()? currentUserId,
  }) : _owner = currentUserId,
       _context = context ?? DatabaseContext(DatabaseSpaceId.legacy),
       _writer = writer ?? sharedPreferencesWriter;

  final DatabaseContext _context;
  final PreferencesWriter _writer;

  // 8 个数据库目录 key：按 space 命名，避免同进程两库串读。纯函数/常量表
  // （defaultItemNames/merchantVarietySeeds 等）保持 static，不碰 prefs 无需实例。
  final Future<String?> Function()? _owner;

  // 旧 custom_item_names 缺少创建者。保留原键，禁止在登录、导入或新建时猜测归属。
  // 已登记条目的名称属于权益事实，读取它们不依赖本目录。
  String _namesKey(String owner) =>
      _context.prefsKey('custom_item_names/v2/${Uri.encodeComponent(owner)}');

  Future<String> _requireOwner(int epoch) async {
    final id = await _owner?.call();
    if (SessionNotificationAction.commitEpoch.value != epoch) {
      throw const ExpiredBusinessIntent();
    }
    if (id == null || id.isEmpty) throw StateError('读取条目名称前需要登录');
    return id;
  }

  static const _merchantSceneHintsBase = 'merchant_scene_hints';
  static const _merchantVarietiesBase = 'merchant_varieties';
  static const _merchantItemTemplatesBase = 'merchant_item_templates';
  static const _merchantCatalogsBase = 'merchant_equity_catalogs_by_id';

  String get _merchantSceneHintsKey =>
      _context.prefsKey(_merchantSceneHintsBase);
  String get _merchantVarietiesKey => _context.prefsKey(_merchantVarietiesBase);
  String get _merchantItemTemplatesKey =>
      _context.prefsKey(_merchantItemTemplatesBase);
  static const _restoreKey = 'merchant_catalog_restore_id';
  static const _privatePrefix = '$_merchantCatalogsBase/v2/';

  // 数据库快照不包含偏好。恢复后同账户也可能重新分配相同商户编号。
  // 旧目录只保留原文，不能靠名称、编号或导入文件推断其归属。
  static Future<void> separateRestoredCatalog(DatabaseContext context) =>
      sharedPreferencesWriter.run(() async {
        final prefs = await SharedPreferences.getInstance();
        if (!prefs.getKeys().any(
          (k) => k.startsWith(context.prefsKey(_privatePrefix)),
        )) {
          return;
        }
        await persistPreference(
          prefs,
          () => prefs.setString(
            context.prefsKey(_restoreKey),
            DatabaseSpaceId.generate().value,
          ),
        );
      });

  Future<_CatalogScope> _catalogScope(int epoch) async {
    // 无账户的实例只用于旧格式维护。应用入口均传入当前账户解析器。
    if (_owner == null) {
      return (
        key: _context.prefsKey(_merchantCatalogsBase),
        owner: null,
        epoch: epoch,
      );
    }
    final prefs = await SharedPreferences.getInstance();
    final owner = await _requireOwner(epoch);
    final generation =
        prefs.getString(_context.prefsKey(_restoreKey)) ?? 'initial';
    return (
      key: _context.prefsKey(
        '$_privatePrefix$generation/${Uri.encodeComponent(owner)}',
      ),
      owner: owner,
      epoch: epoch,
    );
  }

  Future<void> _checkScope(_CatalogScope scope) async {
    if (scope.owner != null && (await _catalogScope(scope.epoch)) != scope) {
      throw const ExpiredBusinessIntent();
    }
  }

  // ===== 三级联动知识库（预置+可编辑） =====

  /// 商户类型 → 常见权益场景（key 列表）。
  // ===== 条目名称管理（常用 + 自定义） =====

  /// 各条目类型的内置常用名称。
  static const Map<String, List<String>> defaultItemNames = {
    // 余额（元）：储值、API 预付费、话费、物业、租金、押金都归这一类型。
    'balance': [
      '储值余额',
      '消费余额',
      '账户余额',
      'API 余额',
      '话费余额',
      '云资源余额',
      '物业预存',
      '租金余额',
      '押金',
      '车位余额',
      '游戏余额',
    ],
    'times': ['可用次数', '剩余次数', '体检次数', '私教课时', '洗车次数'],
    'duration': ['可用时长', '剩余时长', '课时', '充电时长', '云资源时长'],
    'ticket': ['可用张数', '剩余张数', '电影票数', '优惠券', '洗车券'],
    'points': ['积分', '消费积分', '会员积分', '信用卡积分', '游戏积分'],
    'mileage': ['里程', '航空里程', '高铁里程', '加油里程'],
    'service': [
      '服务期',
      '授权有效期',
      '注册有效期',
      '账户有效期',
      '合同有效期',
      '会员期',
      '会籍有效期',
      '套餐期',
      '宽带期',
      '保障期',
      '保修期',
      '会员订阅',
      '视频会员',
      '音乐会员',
      '软件订阅',
      '云服务订阅',
      '健身订阅',
      '保险续保',
      '会籍年卡',
    ],
    'usage_quota': ['另购额度', '本期额度', 'API 用量包'],
    'credit': ['信用额度', '授信额度', '白条额度'],
    'debt': ['待还欠款', '欠费', '账单欠款', '分期未还'],
  };

  /// 某类型全部条目名称：内置常用 + 自定义。
  Future<List<String>> itemNamesFor(String type) async => <String>{
    ...?defaultItemNames[type],
    ...await customItemNames(type),
  }.toList();

  static Map<String, List<String>> _decodeNames(String? stored) {
    final raw = stored ?? '';
    final out = <String, List<String>>{};
    if (raw.trimLeft().startsWith('{')) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['types'] is! Map<String, dynamic>) {
        throw const FormatException('无效的条目名称目录');
      }
      for (final e in (decoded['types'] as Map<String, dynamic>).entries) {
        out[e.key] = List<String>.from(e.value as List);
      }
      return out;
    }
    for (final pair in raw.split(';')) {
      final i = pair.indexOf('=');
      if (pair.isEmpty) continue;
      if (i < 1) throw const FormatException('无效的条目名称目录');
      {
        out[pair.substring(0, i)] = pair
            .substring(i + 1)
            .split(',')
            .where((s) => s.isNotEmpty)
            .toList();
      }
    }
    return out;
  }

  Future<Map<String, List<String>>> allCustomItemNames() async {
    final epoch = SessionNotificationAction.commitEpoch.value;
    final owner = await _requireOwner(epoch);
    final prefs = await SharedPreferences.getInstance();
    final result = _decodeNames(prefs.getString(_namesKey(owner)));
    if (await _requireOwner(epoch) != owner) {
      throw const ExpiredBusinessIntent();
    }
    return result;
  }

  Future<Map<String, List<String>>> itemNameOptions() async {
    final custom = await allCustomItemNames();
    return {
      for (final type in kItemTypes)
        type.id: {...?defaultItemNames[type.id], ...?custom[type.id]}.toList(),
    };
  }

  Future<List<String>> customItemNames(String type) async =>
      (await allCustomItemNames())[type] ?? const [];

  static bool isBuiltInName(String type, String name) =>
      defaultItemNames[type]?.contains(name.trim()) ?? false;

  Future<void> addCustomItemName(String type, String name) =>
      _changeName(type, name.trim(), remove: false);

  Future<void> removeCustomItemName(String type, String name) =>
      _changeName(type, name, remove: true);

  Future<void> _changeName(
    String type,
    String name, {
    required bool remove,
  }) async {
    if (name.isEmpty || (!remove && isBuiltInName(type, name))) return;
    final epoch = SessionNotificationAction.commitEpoch.value;
    final owner = await _requireOwner(epoch);
    final key = _namesKey(owner);
    await _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      if (await _requireOwner(epoch) != owner) {
        throw const ExpiredBusinessIntent();
      }
      final map = _decodeNames(prefs.getString(key));
      if (remove) {
        map[type]?.remove(name);
      } else {
        map[type] = <String>{...?map[type], name}.toList();
      }
      await persistPreference(
        prefs,
        () => prefs.setString(key, jsonEncode({'version': 1, 'types': map})),
      );
      if (SessionNotificationAction.commitEpoch.value != epoch) {
        throw const ExpiredBusinessIntent();
      }
    });
  }

  /// 旧品种名 → 新品种（瘦身迁移：重合项归条目名称体系）。
  static const Map<String, String> legacyVarietyMigration = {
    '电商积分': '积分账户',
    '餐饮积分': '积分账户',
    '酒店积分': '积分账户',
    '加油积分': '积分账户',
    '打车积分': '积分账户',
    '里程积分': '里程账户',
    '打车余额': '储值预存卡',
    '话费余额': '通信套餐',
    '流量包': '通信套餐',
    '信用卡积分': '信用卡',
    '信用额度': '信用卡',
    '银行余额': '储蓄卡',
    '支付余额': '支付账户',
    '优惠券与折扣码': '优惠券包',
    '包邮券': '优惠券包',
    '房租': '租赁合同',
    '押金': '租赁合同',
    '物业费': '租赁合同',
    '租金收入': '租赁合同',
    '数字人民币': '数字资产账户',
    '虚拟货币': '数字资产账户',
    'NFT与数字藏品': '数字资产账户',
    '里程卡': '里程账户',
    '数字资产': '数字资产账户',
  };

  static String _currentVariety(String name) {
    final mapped = legacyVarietyMigration[name];
    if (mapped == null || catalogVarietyByName(mapped) == null) return name;
    return mapped;
  }

  // Resolve old template keys on read, including already-migrated preferences.
  // Keep the original bytes until an explicit save. Never collapse two
  // different templates (including an explicitly empty one) by name.
  static Map<String, List<EquityItemTemplate>> _templateKeys(
    Map<String, List<EquityItemTemplate>> source,
  ) {
    final result = Map.of(source);
    for (final entry in source.entries) {
      final to = _currentVariety(entry.key);
      if (to == entry.key ||
          source.containsKey(to) ||
          source.keys.where((k) => legacyVarietyMigration[k] == to).length !=
              1) {
        continue;
      }
      result.remove(entry.key);
      result[to] = entry.value;
    }
    return result;
  }

  /// 仅在当前数据库空间内幂等迁移存量品种名。
  Future<void> migrateLegacyVarietiesInPrefs() {
    // 读→改→写走 writer 串行段，防止与 learnMerchantVariety 并发丢更新。
    return _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_context.prefsKey('equity_variety_templates'));
      final original = await _rawMerchantVarieties();
      var changed = false;
      final migrated = <String, List<String>>{};
      for (final entry in original.entries) {
        final values = <String>{};
        for (final value in entry.value) {
          final replacement = _currentVariety(value);
          if (replacement != value || values.contains(replacement)) {
            changed = true;
          }
          values.add(replacement);
        }
        migrated[entry.key] = values.toList();
      }
      if (changed &&
          !await prefs.setString(
            _merchantVarietiesKey,
            jsonEncode({'version': 1, 'merchants': migrated}),
          )) {
        throw StateError('商户品种迁移保存失败');
      }
    });
  }

  /// Reviewed product names and aliases. A partial brand match cannot
  /// override the industry of a different product.
  static const Map<String, List<String>> merchantVarietySeeds = {
    '腾讯云服务器': ['云资源', '储值预存卡'],
    '腾讯视频': ['会员卡'],
    'Apple Pay': ['支付账户'],
    'Apple Store': ['软件订阅', '软件授权'],
    '美区服务器': ['云资源'],
    'OpenAI API': ['API 额度', '储值预存卡', '软件订阅'],
    'ChatGPT': ['软件订阅', 'API 额度', '储值预存卡'],
    'Mimo': ['软件订阅', '账号与凭证'],
    'iCloud': ['软件订阅'],
    '百度网盘': ['会员卡', '软件订阅'],
    '阿里云服务器': ['云资源', '储值预存卡'],
    '阿里云盘': ['会员卡', '软件订阅'],
    'Adobe Creative Cloud': ['软件订阅', '软件授权'],
    'Office 365': ['软件订阅', '软件授权'],
    '中国石化': ['储值预存卡', '积分账户'],
    '中国石油': ['储值预存卡', '积分账户'],
    'Netflix': ['会员卡'],
    'Spotify': ['会员卡'],
    '优酷': ['会员卡'],
    '爱奇艺': ['会员卡'],
    '网易云音乐': ['会员卡'],
    'Nintendo': ['游戏账号', '会员卡', '储值预存卡'],
    'PlayStation': ['会员卡', '游戏账号', '储值预存卡'],
    'Steam': ['游戏账号', '储值预存卡'],
    '学习网站': ['学科课程包', '会员卡'],
    '云闪付': ['支付账户'],
    '微信支付': ['支付账户'],
    '支付宝': ['支付账户'],
    '京东': ['会员卡', '储值预存卡', '积分账户'],
    '拼多多': ['会员卡', '积分账户'],
    '淘宝': ['会员卡', '积分账户'],
    '美国手机卡': ['通信套餐', '预付话费'],
    '香港流量卡': ['通信套餐'],
    '滴滴出行': ['会员卡', '次卡'],
    '高德地图': ['会员卡', '次卡'],
    '中国国航': ['里程账户', '会员卡'],
    '南方航空': ['里程账户', '会员卡'],
    '山姆超市': ['会员卡', '储值预存卡'],
    '永辉超市': ['储值预存卡', '积分账户'],
    '万豪酒店': ['会员卡', '积分账户'],
    '华住会': ['会员卡', '积分账户'],
    '希尔顿酒店': ['会员卡', '积分账户'],
    '中信银行': ['信用卡', '储蓄卡'],
    '工商银行': ['信用卡', '储蓄卡'],
    '招商银行': ['信用卡', '储蓄卡'],
    '浦发银行': ['信用卡', '储蓄卡'],
    '乡村基': ['储值预存卡', '次卡', '积分账户'],
    '德克士': ['储值预存卡', '积分账户'],
    '星巴克': ['储值预存卡', '会员卡', '积分账户'],
    '瑞幸咖啡': ['次卡', '储值预存卡'],
    '肯德基': ['储值预存卡', '会员卡', '积分账户'],
    '麦当劳': ['会员卡', '积分账户', '储值预存卡'],
    'AWS': ['云资源', '储值预存卡'],
    'Google Cloud': ['云资源', 'API 额度'],
    'Microsoft Azure': ['云资源', '软件订阅'],
    'Cloudflare': ['域名', '软件订阅'],
    'GitHub': ['账号与凭证', '软件订阅'],
    'GitLab': ['账号与凭证', '软件订阅'],
    'Google Workspace': ['软件订阅'],
    'Dropbox': ['软件订阅'],
    'OneDrive': ['软件订阅'],
    'PayPal': ['支付账户'],
    'Wise': ['支付账户'],
    '香港银行卡': ['信用卡', '储蓄卡'],
    '美国银行卡': ['信用卡', '储蓄卡'],
    '香港手机号': ['通信套餐', '预付话费'],
    '美国手机号': ['通信套餐', '预付话费'],
    'Google Play': ['储值预存卡', '软件订阅'],
    'Amazon': ['会员卡', '储值预存卡'],
    'Costco': ['会员卡', '储值预存卡'],
    'Disney+': ['会员卡'],
    'YouTube Premium': ['会员卡'],
    '小红书': ['会员卡', '账号与凭证'],
    '抖音': ['会员卡', '次卡'],
    '携程': ['会员卡', '积分账户'],
    '飞猪': ['会员卡', '积分账户'],
    '美团': ['会员卡', '次卡'],
    '淘宝闪购': ['会员卡', '次卡'],
    '盒马': ['会员卡', '储值预存卡', '积分账户'],
    '沃尔玛': ['储值预存卡', '积分账户', '会员卡'],
    '京东到家': ['会员卡', '次卡'],
    '汉庭': ['会员卡', '积分账户'],
    '洲际酒店': ['会员卡', '积分账户'],
    '航空里程联盟/账户': ['里程账户'],
    'Apple': ['账号与凭证', '软件订阅'],
    'Deepseek': ['储值预存卡', 'API 额度', '账号与凭证'],
    'OpenAI': ['软件订阅', 'API 额度', '储值预存卡'],
    '腾讯云': ['云资源', '储值预存卡'],
    'App Store': ['软件订阅', '软件授权'],
    '京东支付': ['支付账户'],
    '美团支付': ['支付账户'],
    '微信读书': ['会员卡'],
    '南航': ['里程账户', '会员卡'],
    '国航': ['里程账户', '会员卡'],
    '东航': ['里程账户', '会员卡'],
    'Claude': ['软件订阅'],
    'Copilot': ['软件订阅'],
    '日本流量卡': ['通信套餐'],
    '中国移动': ['通信套餐', '预付话费'],
    '中国电信': ['通信套餐', '预付话费'],
    '中国联通': ['通信套餐', '预付话费'],
  };

  static String _product(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  static final _productOptions = {
    for (final e in merchantVarietySeeds.entries) _product(e.key): e.value,
  };

  static List<String> seedsFor(String merchantName, {String? industry}) {
    final key = _product(merchantName);
    if (key == 'applestore' && industry == '零售百货') return const [];
    return _productOptions[key] ?? const [];
  }

  static String? merchantSceneHint(String merchantName) =>
      switch (_product(merchantName)) {
        '腾讯视频' => 'media',
        'applepay' => 'payment',
        '腾讯云' ||
        '腾讯云服务器' ||
        '美区服务器' ||
        'applestore' ||
        'appstore' ||
        'deepseek' ||
        'chatgpt' ||
        'openai' ||
        'openaiapi' ||
        'claude' ||
        'copilot' => 'tools',
        _ => null,
      };

  /// 商户类型 → 默认场景（来自锁死清单；未知返回空）。
  static List<String> sceneKeysForCategory(String? categoryName) {
    if (categoryName == null) return const [];
    final type = catalogMerchantTypeByName(categoryName);
    return type == null ? const [] : [type.defaultSceneId];
  }

  /// 权益类型 → 场景 id（专属型有值；通用型返回 null）。
  static String? sceneIdOfVariety(String variety) =>
      catalogVarietyByName(variety)?.sceneId;

  /// 兼容旧调用：通用型/未知类型一律落「其他」。
  static String sceneKeyOfVariety(String variety) =>
      canonicalAssetCategoryId(sceneIdOfVariety(variety) ?? 'other');

  /// 按 商户类型 + 商户历史 解析场景（见 catalog_constants.resolveSceneId）。
  static String resolveSceneFor({
    required String variety,
    String? merchantTypeName,
    String? learnedSceneId,
    String? merchantName,
  }) => resolveSceneId(
    varietyName: variety,
    merchantTypeName: merchantTypeName,
    learnedSceneId:
        merchantName == null ||
            (merchantTypeName == '零售百货' &&
                _product(merchantName) == 'applestore')
        ? learnedSceneId
        : merchantSceneHint(merchantName) ?? learnedSceneId,
  );

  /// 某场景的专属权益类型（通用形态不在此列，由组合表按商户决定）。
  Future<List<String>> varietiesForScene(String? sceneKey) async {
    final scene = canonicalAssetCategoryId(sceneKey ?? 'other');
    final hidden = await _hiddenVarieties();
    return [
      for (final v in catalogVarieties)
        if (v.sceneId == scene && !hidden.contains(v.name)) v.name,
    ];
  }
  // ===== 商户→场景 学习库（自定义商户用过即记住） =====

  Future<Map<String, dynamic>> _idCatalogs(_CatalogScope scope) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(scope.key);
    if (raw == null) return {};
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != 1 ||
        decoded['merchants'] is! Map<String, dynamic>) {
      throw const FormatException('无效的商户 ID 目录，未覆盖原数据');
    }
    final map = decoded['merchants'] as Map<String, dynamic>;
    for (final e in map.values) {
      if (e is! Map<String, dynamic> ||
          e['name'] is! String ||
          e['legacyNames'] is! List ||
          e['templates'] is! Map<String, dynamic>) {
        throw const FormatException('无效的商户 ID 建档');
      }
      _readTemplates(e['templates'] as Map<String, dynamic>);
    }
    return map;
  }

  static Map<String, List<EquityItemTemplate>> _readTemplates(
    Map<String, dynamic> raw,
  ) => _templateKeys({
    for (final e in raw.entries)
      e.key: [
        for (final item in e.value as List)
          EquityItemTemplate.fromJson(Map<String, dynamic>.from(item as Map)),
      ],
  });

  /// 同名当前商户、其他 ID 已认领旧名称、改名目标存在旧目录均拒绝。
  /// 不能从名称存储重建历史重复名的归属，因此旧库永不自动覆盖/删除。
  Future<void> validateMerchantCatalogName(
    int? id,
    String name, {
    String? previousName,
    required Map<int, String> knownMerchants,
  }) async {
    final n = name.trim().toLowerCase();
    if (n.isEmpty) throw StateError('请输入商户名称');
    if (knownMerchants.entries.any(
      (e) => e.key != id && e.value.trim().toLowerCase() == n,
    )) {
      throw StateError('商户名称冲突：请使用不同名称；旧同名模板需人工核对归属');
    }
    final scope = await _catalogScope(
      SessionNotificationAction.commitEpoch.value,
    );
    final ids = await _idCatalogs(scope);
    await _checkScope(scope);
    if (ids.entries.any(
      (e) =>
          (scope.owner == null ||
              knownMerchants.containsKey(int.tryParse(e.key))) &&
          e.key != id?.toString() &&
          ((e.value['name'] as String).trim().toLowerCase() == n ||
              (e.value['legacyNames'] as List).any(
                (v) => (v as String).trim().toLowerCase() == n,
              )),
    )) {
      throw StateError('该名称已绑定其他商户 ID，不能自动覆盖');
    }
    if (scope.owner == null &&
        previousName != null &&
        previousName.trim().toLowerCase() != n) {
      final varieties = await merchantVarieties();
      final templates = await merchantItemTemplates();
      if ({
        ...varieties.keys,
        ...templates.keys,
      }.any((v) => v.trim().toLowerCase() == n)) {
        throw StateError('改名目标已有旧名称目录，请先人工核对；不能自动合并');
      }
    }
  }

  /// id 为 null 时只预检新商户的旧名称目录，不创建任何绑定。
  Future<MerchantEquityCatalog> merchantCatalogFor(
    int? id,
    String name, {
    required Map<int, String> knownMerchants,
  }) async {
    final scope = await _catalogScope(
      SessionNotificationAction.commitEpoch.value,
    );
    if (scope.owner != null && id == null) {
      // 新建前沿用旧目录核对提示，但不把缺少归属的文字交给编辑器。
      final legacy = EquityCatalogService(context: _context);
      final flag =
          (await legacy.merchantVarieties()).containsKey(name) ||
          (await legacy.merchantItemTemplates()).containsKey(name);
      return MerchantEquityCatalog(const {}, needsLegacyConfirmation: flag);
    }
    final normalized = name.trim().toLowerCase();
    if (scope.owner != null &&
        knownMerchants[id]?.trim().toLowerCase() != normalized) {
      return const MerchantEquityCatalog({});
    }
    final ids = await _idCatalogs(scope);
    final existing = ids[id.toString()];
    if (existing != null) {
      if ((existing['name'] as String).trim().toLowerCase() != normalized) {
        // An ID from a restored database may belong to a different merchant.
        return const MerchantEquityCatalog({}, needsLegacyConfirmation: true);
      }
      final visible = await _visibleTemplates(
        _readTemplates(existing['templates'] as Map<String, dynamic>),
      );
      await _checkScope(scope);
      return MerchantEquityCatalog(visible);
    }
    if (scope.owner != null) return const MerchantEquityCatalog({});
    // Portable JSON has no trusted owner marker. Keep imported IDs separate
    // and never guess which same-name merchant owns a name-keyed template.
    if (id != null &&
        knownMerchants[id]?.trim().toLowerCase() == normalized &&
        (knownMerchants.entries.any(
              (e) => e.key != id && e.value.trim().toLowerCase() == normalized,
            ) ||
            ids.entries.any(
              (e) =>
                  e.key != id.toString() &&
                  [
                    e.value['name'],
                    ...e.value['legacyNames'] as List,
                  ].any((n) => n.toString().trim().toLowerCase() == normalized),
            ))) {
      return const MerchantEquityCatalog({});
    }
    await validateMerchantCatalogName(id, name, knownMerchants: knownMerchants);
    final allVarieties = await merchantVarieties();
    final allTemplates = await merchantItemTemplates();
    final varieties = allVarieties[name] ?? const <String>[];
    final templates =
        allTemplates[name] ?? const <String, List<EquityItemTemplate>>{};
    return MerchantEquityCatalog(
      await _visibleTemplates({
        for (final v in {...varieties, ...templates.keys})
          v: List.of(templates[v] ?? const <EquityItemTemplate>[]),
      }),
      needsLegacyConfirmation:
          allVarieties.containsKey(name) || allTemplates.containsKey(name),
    );
  }

  /// Owns the exact DB transaction and compensates before releasing admission.
  /// SQLite and preferences are not power-loss atomic.
  Future<void> runMerchantCatalogWrite(
    AppDatabase database,
    Future<void> Function(MerchantCatalogWriter writer) action,
  ) {
    final epoch = SessionNotificationAction.commitEpoch.value;
    final guard = CommitAdmissionGuard(
      leases: [SessionNotificationAction.captureBusinessLease()],
      ranges: const [],
      invalidLease: const ExpiredBusinessIntent(),
      invalidTime: const ExpiredBusinessIntent(),
    );
    late final _CatalogScope scope;
    SharedPreferences? prefs;
    String? before;
    var captured = false;
    return database.runOwnedTopLevelTransaction(
      (write) async {
        scope = await _catalogScope(epoch);
        if (scope.owner != null) await database.requireCommitAdmission(guard);
        // before 快照：走 writer 串行读自己的 key，不用 reload()（全局清 cache
        // 会抹掉其他 space 未落盘写入）。
        await _writer.run(() async {
          prefs = await SharedPreferences.getInstance();
          before = prefs!.getString(scope.key);
          captured = true;
        });
        final writer = MerchantCatalogWriter._(database, write, this, scope);
        try {
          await action(writer);
        } finally {
          // Even an unawaited save must settle before COMMIT or compensation.
          await writer._pending;
        }
        await _checkScope(scope);
      },
      onFailure: (error) async {
        if (!captured) return;
        // 补偿：走 writer 串行，只读写自己的 key。不用 reload()（全局清 cache
        // 会抹掉其他 space 未落盘写入）。
        try {
          await _writer.run(() async {
            if (prefs!.getString(scope.key) != before) {
              final restored = before == null
                  ? await prefs!.remove(scope.key)
                  : await prefs!.setString(scope.key, before!);
              if (!restored || prefs!.getString(scope.key) != before) {
                throw StateError('catalog compensation did not persist');
              }
            }
          });
        } catch (compensation) {
          throw StateError('商户保存失败且目录回滚失败，请人工核对：$error; $compensation');
        }
      },
    );
  }

  /// 替换可见草稿并保留隐藏模板。{} 和 [] 优先于旧名称库。
  Future<void> _saveMerchantCatalog(
    AppDatabase database,
    _CatalogScope scope,
    int id,
    String name,
    Map<String, List<EquityItemTemplate>> templates, {
    String? previousName,
    required Map<int, String> knownMerchants,
    bool adoptLegacy = false,
  }) {
    return _writer.run(() async {
      await _checkScope(scope);
      final owner = scope.owner;
      if (owner != null) {
        final row = await database.getMerchantById(id, owner);
        if (row == null ||
            !row.isActive ||
            row.userId != owner ||
            row.name.trim() != name.trim()) {
          throw StateError('商户归属或名称已变化，请重新打开');
        }
      }
      await validateMerchantCatalogName(
        id,
        name,
        previousName: previousName,
        knownMerchants: knownMerchants,
      );
      final old = await merchantCatalogFor(
        id,
        previousName ?? name,
        knownMerchants: knownMerchants,
      );
      if (old.needsLegacyConfirmation && !adoptLegacy) {
        throw StateError('旧名称目录无法证明历史同名归属，请明确确认后绑定 ID');
      }
      final map = await _idCatalogs(scope);
      final existing = map[id.toString()];
      final Map<String, List<EquityItemTemplate>> retained;
      if (existing != null) {
        if ((existing['name'] as String).trim().toLowerCase() !=
            (previousName ?? name).trim().toLowerCase()) {
          throw StateError('原模板绑定的商户已变化，不能覆盖');
        }
        retained = _readTemplates(
          existing['templates'] as Map<String, dynamic>,
        );
      } else if (owner != null) {
        retained = {};
      } else {
        final legacyName = previousName ?? name;
        final legacyTemplates =
            (await merchantItemTemplates())[legacyName] ?? {};
        final legacyVarieties = (await merchantVarieties())[legacyName] ?? [];
        retained = {
          for (final variety in {...legacyVarieties, ...legacyTemplates.keys})
            variety: legacyTemplates[variety] ?? <EquityItemTemplate>[],
        };
      }
      final hidden = await _hiddenVarieties();
      // 编辑器只展示可见类型；完整替换仅作用于可见部分。
      final completeTemplates = <String, List<EquityItemTemplate>>{
        for (final entry in retained.entries)
          if (hidden.contains(entry.key)) entry.key: entry.value,
        ...templates,
      };
      final legacyNames = <String>{
        ...?((map[id.toString()]?['legacyNames']) as List?)?.cast<String>(),
        if (previousName != null && previousName.trim() != name.trim())
          previousName,
      };
      map[id.toString()] = {
        'name': name.trim(),
        'legacyNames': legacyNames.toList(),
        'templates': {
          for (final e in completeTemplates.entries)
            e.key: [for (final item in e.value) item.toJson()],
        },
      };
      final prefs = await SharedPreferences.getInstance();
      await _checkScope(scope);
      if (!await prefs.setString(
        scope.key,
        jsonEncode({'version': 1, 'merchants': map}),
      )) {
        throw StateError('商户目录保存失败');
      }
    });
  }

  // ===== 商户建档目录（商户→品种→条目模板） =====

  // The startup migration runs only for the legacy space. Project old names
  // on read in other spaces too, without writing into a different database.
  Future<Map<String, List<String>>> merchantVarieties() async {
    if (_owner != null) return {};
    final original = await _rawMerchantVarieties();
    return {
      for (final e in original.entries)
        e.key: e.value.map(_currentVariety).toSet().toList(),
    };
  }

  Future<Map<String, List<String>>> _rawMerchantVarieties() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_merchantVarietiesKey) ?? '';
    final out = <String, List<String>>{};
    if (raw.trimLeft().startsWith('{')) {
      dynamic decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        if (!RegExp(r'^[^|=]+=').hasMatch(raw)) rethrow;
      }
      if (decoded != null) {
        if (decoded is! Map<String, dynamic> ||
            decoded['version'] != 1 ||
            decoded['merchants'] is! Map<String, dynamic>) {
          throw const FormatException('无效的商户权益类型目录');
        }
        for (final e
            in (decoded['merchants'] as Map<String, dynamic>).entries) {
          if (e.value is! List || (e.value as List).any((v) => v is! String)) {
            throw const FormatException('无效的商户权益类型目录');
          }
          out[e.key] = List<String>.from(e.value as List);
        }
        return out;
      }
    }
    for (final entry in raw.split('|')) {
      final i = entry.indexOf('=');
      if (i > 0) {
        out[entry.substring(0, i)] = entry.substring(i + 1).split(',');
      }
    }
    return out;
  }

  Future<void> learnMerchantVariety(String merchantName, String variety) async {
    if (_owner != null) throw StateError('请使用当前账户的商户编号保存模板');
    if (merchantName.trim().isEmpty || variety.trim().isEmpty) return;
    await _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final map = await merchantVarieties();
      final list = [...?map[merchantName.trim()]];
      if (!list.contains(variety)) list.add(variety);
      map[merchantName.trim()] = list;
      await prefs.setString(
        _merchantVarietiesKey,
        jsonEncode({'version': 1, 'merchants': map}),
      );
    });
  }

  /// 某商户可选的权益类型：组合表过滤的通用形态 + 该商户类型的专属形态。
  ///
  /// 顺序：该商户用过的 → 商户名种子 → 清单顺序；隐藏项排除。
  /// 未知行业只推荐通用形态及已知场景，完整清单由页面显式展开。
  Future<List<String>> varietiesForMerchant(
    String merchantName,
    String? categoryName, {
    int? merchantId,
    Map<int, String> knownMerchants = const {},
    String? fallbackSceneId,
    bool recommendationsOnly = false,
  }) async {
    final List<String> learned;
    if (merchantId != null) {
      learned = (await merchantCatalogFor(
        merchantId,
        merchantName,
        knownMerchants: knownMerchants,
      )).templates.keys.toList();
    } else {
      learned = <String>{
        ...((await merchantVarieties())[merchantName] ?? const <String>[]),
        ...((await merchantItemTemplates())[merchantName]?.keys ??
            const <String>[]),
      }.toList();
    }
    final unknown =
        categoryName == null ||
        categoryName == '其他' ||
        catalogMerchantTypeByName(categoryName) == null;
    final catalog = unknown
        ? <String>{
            ...varietiesForMerchantType('其他'),
            if (fallbackSceneId != null)
              for (final variety in catalogVarieties)
                if (variety.sceneId ==
                    canonicalAssetCategoryId(fallbackSceneId))
                  variety.name,
          }.toList()
        : varietiesForMerchantType(categoryName);
    final seeds = seedsFor(merchantName, industry: categoryName);
    final hidden = await _hiddenVarieties();
    return <String>{
      ...learned.where((value) => catalogVarietyByName(value) != null),
      ...seeds,
      if (!recommendationsOnly || seeds.isEmpty) ...catalog,
    }.where((v) => !hidden.contains(v)).toList();
  }

  /// 商户名 → 权益类型 → 多条目模板。新版使用结构化 JSON，兼容旧格式。
  Future<Map<String, Map<String, List<EquityItemTemplate>>>>
  merchantItemTemplates() async {
    if (_owner != null) return {};
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_merchantItemTemplatesKey) ?? '';
    if (raw.isEmpty) return {};
    final out = <String, Map<String, List<EquityItemTemplate>>>{};
    dynamic decoded;
    if (raw.trimLeft().startsWith('{')) {
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        // 商户名称可由 { 开头；只有符合旧记录语法才回退兼容读取。
        if (!RegExp(r'^[^|,;>=]+=[^|,;>=]+>').hasMatch(raw)) rethrow;
      }
      if (decoded != null &&
          (decoded is! Map<String, dynamic> ||
              decoded['version'] != 2 ||
              decoded['merchants'] is! Map<String, dynamic>)) {
        throw const FormatException('无效或不支持的条目模板格式');
      }
      if (decoded == null && !RegExp(r'^[^|,;>=]+=[^|,;>=]+>').hasMatch(raw)) {
        throw const FormatException('无效的条目模板格式');
      }
    }
    if (decoded != null) {
      final merchants = decoded['merchants'] as Map<String, dynamic>;
      for (final entry in merchants.entries) {
        out[entry.key] = _readTemplates(entry.value as Map<String, dynamic>);
      }
      return out;
    }
    // 旧格式内部也包含 |，只在后续出现「商户=」时分割商户记录。
    for (final entry in raw.split(RegExp(r'\|(?=[^|,;>]*=)'))) {
      final i = entry.indexOf('=');
      if (i <= 0) continue;
      final inner = <String, List<EquityItemTemplate>>{};
      for (final part in entry.substring(i + 1).split(';')) {
        final j = part.indexOf('>');
        if (j <= 0) continue;
        inner[part.substring(0, j)] = part.length == j + 1
            ? []
            : [
                for (final tpl in part.substring(j + 1).split(','))
                  EquityItemTemplate.fromLegacy(tpl),
              ];
      }
      out[entry.substring(0, i)] = _templateKeys(inner);
    }
    return out;
  }

  Future<void> learnMerchantItemTemplates(
    String merchantName,
    String variety,
    List<EquityItemTemplate> itemTemplates,
  ) async {
    if (_owner != null) throw StateError('请使用当前账户的商户编号保存模板');
    if (merchantName.trim().isEmpty || variety.trim().isEmpty) return;
    await _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final map = await merchantItemTemplates();
      final inner = map[merchantName.trim()] ?? {};
      inner[variety] = List.of(itemTemplates);
      map[merchantName.trim()] = inner;
      await prefs.setString(
        _merchantItemTemplatesKey,
        jsonEncode({
          'version': 2,
          'merchants': {
            for (final merchant in map.entries)
              merchant.key: {
                for (final variety in merchant.value.entries)
                  variety.key: [
                    for (final item in variety.value) item.toJson(),
                  ],
              },
          },
        }),
      );
    });
  }

  static Map<String, String> _sceneHints(String raw) {
    if (raw.trimLeft().startsWith('{')) {
      try {
        return Map<String, String>.from(jsonDecode(raw) as Map);
      } on FormatException {
        if (!RegExp(r'^[^;=]+=').hasMatch(raw)) rethrow;
      }
    }
    final out = <String, String>{};
    for (final pair in raw.split(';')) {
      final i = pair.indexOf('=');
      if (i > 0) out[pair.substring(0, i)] = pair.substring(i + 1);
    }
    return out;
  }

  Future<String?> learnedSceneOf(String merchantName) async {
    final prefs = await SharedPreferences.getInstance();
    return _sceneHints(
      prefs.getString(_merchantSceneHintsKey) ?? '',
    )[merchantName.trim()];
  }

  Future<void> learnMerchantScene(String merchantName, String sceneKey) async {
    if (merchantName.trim().isEmpty) return;
    await _writer.run(() async {
      final prefs = await SharedPreferences.getInstance();
      final map = _sceneHints(prefs.getString(_merchantSceneHintsKey) ?? '');
      map[merchantName.trim()] = sceneKey;
      if (!await prefs.setString(_merchantSceneHintsKey, jsonEncode(map))) {
        throw StateError('无法保存商户场景偏好');
      }
    });
  }

  /// 清单锁死（2026-10-29）后不再提供「隐藏权益类型」入口，
  /// 但旧版本留下的 `hidden_equity_varieties` 偏好仍留在 NSUserDefaults 里。
  /// 真机实测：这些残留会让用户永远看不到「软件订阅」且无处恢复，
  /// 因此这里不再读取该偏好——清单即为全集。
  Future<Set<String>> _hiddenVarieties() async => const <String>{};

  Future<Map<String, List<EquityItemTemplate>>> _visibleTemplates(
    Map<String, List<EquityItemTemplate>> templates,
  ) async {
    final hidden = await _hiddenVarieties();
    return {
      for (final e in templates.entries)
        if (!hidden.contains(e.key)) e.key: e.value,
    };
  }

  /// 场景清单（12 项，锁死；用户不可增删）。
  Future<List<String>> scenes() async => [
    for (final s in catalogScenes) s.name,
  ];

  /// 权益类型清单（42 项，锁死；「隐藏」只是显示偏好，不是删除）。
  Future<List<String>> varieties() async {
    final hidden = await _hiddenVarieties();
    return [
      for (final v in catalogVarieties)
        if (!hidden.contains(v.name)) v.name,
    ];
  }

  /// 十种条目的名称与字段规则。
  static const List<Map<String, String>> typeDocs = [
    {'type': 'balance', 'name': '余额', 'rule': '基准=初始储值，当前=当前余额；可为负（欠费即负余额）'},
    {'type': 'times', 'name': '次数', 'rule': '基准=初始总次数，当前=剩余次数；限次使用、到期失效'},
    {'type': 'points', 'name': '积分', 'rule': '当前=当前积分（累积型，基准可空）；可分批过期'},
    {'type': 'duration', 'name': '时长', 'rule': '剩余与总时长均按小时录入'},
    {'type': 'ticket', 'name': '张数', 'rule': '剩余与总张数均为整数'},
    {
      'type': 'usage_quota',
      'name': '使用额度',
      'rule': '按条目独立记录 Credits 或 Token，整数扣减',
    },
    {'type': 'mileage', 'name': '里程', 'rule': '当前=当前里程（累积型）；可兑换、分批到期'},
    {'type': 'service', 'name': '服务权益', 'rule': '到期日=服务到期；支持续费周期与自动续费标记'},
    {'type': 'credit', 'name': '信用额度', 'rule': '基准=总信用额度，当前=可用额度；账单日+还款日'},
    {'type': 'debt', 'name': '欠款', 'rule': '当前=当前欠款（递减语义：还款减、透支增）；还款日提醒'},
  ];
}

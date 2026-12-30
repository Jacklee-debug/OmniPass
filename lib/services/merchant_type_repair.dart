import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/catalog_constants.dart';
import '../database/app_database.dart';

/// 一次性校正：系统预置商户的商户类型按锁死清单写回，并在桌面留一份对照表。
///
/// 背景：老库里 `merchants.platform_category_id` 可能指向错误类型
/// （ChatGPT、阿里云服务器 被记成出行类），导致权益类型下拉出现里程、
/// 机场贵宾等无关项，统计的分类归集也跟着错。
///
/// 只动系统预置行（`user_id IS NULL`），自建商户一律不碰。
/// 跑一次后写 prefs 标记，不再重复执行。
class MerchantTypeRepair {
  MerchantTypeRepair._();

  static const String markerKey = 'merchant_type_repair_v4';

  /// 修订版里的同义项：老库名 → 清单名。只并真同义项；
  /// 支付子品牌（京东支付/美团支付）不是同名商户，不并。
  static const Map<String, String> aliasTargets = {
    '盒马鲜生': '盒马',
    'Azure': 'Microsoft Azure',
  };
  static const String reportFileNamePrefix = 'OmniPass-商户类型对照表';

  /// 返回本次生成的对照表路径；已执行过或没有系统商户时返回 null。
  static Future<String?> runOnce(AppDatabase db, {Directory? reportDir}) async {
    // 测试环境绝不写用户桌面：widget 测试会反复重建 AppDatabase，
    // 没有这条 guard 会在真实桌面留下一堆同内容 CSV（已踩过）。
    // 调用方显式给了目录（测试）就走正常流程；没给目录且处于测试环境时跳过。
    if (reportDir == null && Platform.environment['FLUTTER_TEST'] == 'true') {
      return null;
    }
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(markerKey) == true) return null;

    final categories = await (db.select(
      db.platformCategory,
    )..where((c) => c.userId.isNull())).get();
    final categoryById = {for (final c in categories) c.id: c.name};
    final categoryByName = {for (final c in categories) c.name: c};

    final merchants = await (db.select(
      db.merchants,
    )..where((m) => m.userId.isNull())).get();
    if (merchants.isEmpty) return null;

    final rows = <_RepairRow>[];
    for (final merchant in merchants) {
      if (aliasTargets.containsKey(merchant.name)) continue;
      final expectedType = catalogMerchantTypeForName(merchant.name);
      final expectedRegion = catalogMerchantRegionForName(merchant.name);
      final currentType = merchant.platformCategoryId == null
          ? ''
          : (categoryById[merchant.platformCategoryId] ?? '');
      if (expectedType == null) continue;
      final target = categoryByName[expectedType];
      if (target == null) {
        rows.add(
          _RepairRow(
            merchant: merchant.name,
            from: currentType,
            to: expectedType,
            fromRegion: merchant.region,
            toRegion: merchant.region,
            action: '清单缺少该商户类型，跳过',
          ),
        );
        continue;
      }
      // 地域：清单给了就更正，用户没改过默认值时才有意义（默认即「未限定/通用」）。
      var regionChanged = false;
      var newRegion = merchant.region;
      if (expectedRegion != null &&
          expectedRegion.isNotEmpty &&
          merchant.region != expectedRegion) {
        regionChanged = true;
        newRegion = expectedRegion;
      }
      final typeChanged = merchant.platformCategoryId != target.id;
      if (!typeChanged && !regionChanged) {
        rows.add(
          _RepairRow(
            merchant: merchant.name,
            from: currentType,
            to: expectedType,
            fromRegion: merchant.region,
            toRegion: newRegion,
            action: '一致',
          ),
        );
        continue;
      }
      await (db.update(
        db.merchants,
      )..where((m) => m.id.equals(merchant.id))).write(
        MerchantsCompanion(
          platformCategoryId: Value(target.id),
          region: Value(newRegion),
        ),
      );
      rows.add(
        _RepairRow(
          merchant: merchant.name,
          from: currentType.isEmpty ? '（未设置）' : currentType,
          to: expectedType,
          fromRegion: merchant.region,
          toRegion: newRegion,
          action: '已校正',
        ),
      );
    }

    await prefs.setBool(markerKey, true);
    // 第二遍：修订版删掉的旧预置商户。原则「不要保留两份」：
    // 清单里有同义项就并入（权益引用转过去），没有同义项且没人用就下线，
    // 仍被权益引用的保留（不能把用户已录的权益变成孤儿）。
    const aliases = aliasTargets;
    final byName = {
      for (final m in merchants)
        if (m.isActive) m.name: m,
    };
    for (final merchant in merchants) {
      if (!merchant.isActive) continue;
      final alias = aliases[merchant.name];
      final target = alias == null ? null : byName[alias];
      // 同义项即使「按名字能匹配到类型」也要并掉，否则库里仍留两行。
      if (target == null && catalogMerchantTypeForName(merchant.name) != null) {
        continue;
      }
      if (target != null && target.id != merchant.id) {
        final moved = await db.customUpdate(
          'UPDATE asset_base SET platform_id = ? WHERE platform_id = ?',
          variables: [
            Variable.withInt(target.id),
            Variable.withInt(merchant.id),
          ],
          updates: {db.assetBase},
        );
        await _mergeMerchantPrefs(prefs, merchant.name, target.name);
        await (db.update(db.merchants)..where((m) => m.id.equals(merchant.id)))
            .write(const MerchantsCompanion(isActive: Value(false)));
        rows.add(
          _RepairRow(
            merchant: merchant.name,
            from: categoryById[merchant.platformCategoryId] ?? '',
            to: categoryById[target.platformCategoryId] ?? '',
            fromRegion: merchant.region,
            toRegion: target.region,
            action: '并入「${target.name}」，转走 $moved 条权益',
          ),
        );
        continue;
      }
      final used = await db
          .customSelect(
            'SELECT COUNT(*) AS c FROM asset_base WHERE platform_id = ?',
            variables: [Variable.withInt(merchant.id)],
          )
          .getSingle();
      final assetCount = used.data['c'] as int;
      if (assetCount > 0) {
        rows.add(
          _RepairRow(
            merchant: merchant.name,
            from: categoryById[merchant.platformCategoryId] ?? '',
            to: '',
            fromRegion: merchant.region,
            toRegion: merchant.region,
            action: '清单已删除，但仍被 $assetCount 条权益引用，保留',
          ),
        );
        continue;
      }
      await (db.update(db.merchants)..where((m) => m.id.equals(merchant.id)))
          .write(const MerchantsCompanion(isActive: Value(false)));
      rows.add(
        _RepairRow(
          merchant: merchant.name,
          from: categoryById[merchant.platformCategoryId] ?? '',
          to: '',
          fromRegion: merchant.region,
          toRegion: merchant.region,
          action: '清单已删除且无引用，已下线',
        ),
      );
    }

    // 没有任何实际变化就不打扰用户：不生成对照表。
    if (!rows.any((row) => row.action != '一致')) return null;
    return _writeReport(rows, reportDir);
  }

  /// 校正失败不阻断启动，但要留痕：写到应用支持目录，便于排查。
  static Future<void> logFailure(Object error, StackTrace stack) async {
    try {
      final home = Platform.environment['HOME'] ?? '';
      final dir = Directory(
        p.join(
          home,
          'Library/Application Support/com.omnipass.omnipass/OmniPass',
        ),
      );
      if (!await dir.exists()) await dir.create(recursive: true);
      final file = File(p.join(dir.path, 'merchant-type-repair.log'));
      await file.writeAsString(
        '${DateTime.now().toIso8601String()}\n$error\n$stack\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // 诊断写不进去就放弃，不影响启动。
    }
  }

  static Future<String> _writeReport(
    List<_RepairRow> rows,
    Directory? reportDir,
  ) async {
    final dir = reportDir ?? await _desktopDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final file = File(p.join(dir.path, '$reportFileNamePrefix-$stamp.csv'));

    final buffer = StringBuffer()..writeln('商户,原商户类型,校正后商户类型,原地域,校正后地域,处理结果');
    for (final row in rows) {
      buffer.writeln(
        [
          row.merchant,
          row.from,
          row.to,
          row.fromRegion,
          row.toRegion,
          row.action,
        ].map(_csvCell).join(','),
      );
    }
    // 带 BOM，Excel / Numbers 打开不乱码。
    await file.writeAsBytes([
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode(buffer.toString()),
    ]);
    return file.path;
  }

  static String _csvCell(String value) {
    final needsQuote = value.contains(',') || value.contains('"');
    final escaped = value.replaceAll('"', '""');
    return needsQuote ? '"$escaped"' : escaped;
  }

  static Future<Directory> _desktopDirectory() async {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      final desktop = Directory(p.join(home, 'Desktop'));
      if (await desktop.exists()) return desktop;
    }
    return Directory.systemTemp;
  }

  /// 商户维度的设置（条目模板/权益类型/场景提示）存在 prefs 的 JSON 里、
  /// 按商户名做键；并库时一并搬过去，否则模板会丢。
  static const List<String> _merchantScopedPrefKeys = [
    'merchant_item_templates',
    'merchant_varieties',
    'merchant_scene_hints',
  ];

  static Future<void> _mergeMerchantPrefs(
    SharedPreferences prefs,
    String from,
    String to,
  ) async {
    for (final key in _merchantScopedPrefKeys) {
      await _mergeTemplates(prefs, from, to, key);
    }
  }

  /// 合并一个 prefs 键；`merchant_varieties` 是嵌套结构（merchants 子表）。
  static Future<void> _mergeTemplates(
    SharedPreferences prefs,
    String from,
    String to,
    String key,
  ) async {
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final root = Map<String, dynamic>.from(decoded);
      // merchant_varieties: {'version':1,'merchants':{商户:[...]}}
      final map = root['merchants'] is Map
          ? Map<String, dynamic>.from(root['merchants'] as Map)
          : root;
      final moved = map.remove(from);
      if (moved == null) return;
      map.putIfAbsent(to, () => moved);
      if (identical(map, root)) {
        await prefs.setString(key, jsonEncode(map));
      } else {
        root['merchants'] = map;
        await prefs.setString(key, jsonEncode(root));
      }
    } on FormatException {
      // 模板 JSON 坏了就不动它，别把用户的模板清空。
    }
  }
}

class _RepairRow {
  _RepairRow({
    required this.merchant,
    required this.from,
    required this.to,
    required this.action,
    this.fromRegion = '',
    this.toRegion = '',
  });

  final String merchant;
  final String from;
  final String to;
  final String action;
  final String fromRegion;
  final String toRegion;
}

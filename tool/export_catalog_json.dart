import 'dart:convert';
import 'dart:io';

import 'package:omnipass/core/constants/catalog_constants.dart';

/// 导出三层清单为 JSON，供生成对账表格使用（一次性工具）。
void main() {
  final merchants = [
    for (final s in catalogMerchantSeeds)
      {
        'name': s.$1,
        'short': s.$2,
        'group': s.$3,
        'type': s.$4,
        'region': s.$5,
      },
  ];
  final types = [
    for (final t in catalogMerchantTypes)
      {
        'id': t.id,
        'name': t.name,
        'group': t.group,
        'scene': t.defaultSceneId,
        'sceneName': sceneNameById(t.defaultSceneId),
        'generic': genericVarietiesForMerchantType(t.name),
        'specific': specificVarietiesForMerchantType(t.name),
        'all': varietiesForMerchantType(t.name),
      },
  ];
  final scenes = [
    for (final s in catalogScenes) {'id': s.id, 'name': s.name},
  ];
  stdout.writeln(
    jsonEncode({
      'merchants': merchants,
      'types': types,
      'scenes': scenes,
      'varietyCount': allCatalogVarietyNames().length,
    }),
  );
}

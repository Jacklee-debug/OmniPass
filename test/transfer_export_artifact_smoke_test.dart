import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';

/// 导出物的形状契约：录几条权益 → 导出到真实文件 → 解回 JSON 检查表与行数。
///
/// 这是「空跑验证」的自动化版本：不依赖界面，也不碰真实用户库。
/// 产物键是表名（`asset_base` / `merchants` / `asset_points` …），
/// 不是 `assets`；按类型存的权益不会在 `asset_items` 里出现。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('导出三条权益：JSON 结构、行数与表名符合契约', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'smoke-user');

    await service.createPointsAsset(
      platformId: 1,
      name: '咖啡店积分卡',
      initialPoints: 320,
    );
    await service.createStoredValueAsset(
      platformId: 2,
      name: '超市储值卡',
      initialBalance: 200,
    );
    await service.createSubscriptionAsset(
      platformId: 3,
      name: '洗车月卡',
      planName: '月卡',
    );

    final stage = await Directory.systemTemp.createTemp('smoke-stage-');
    final destDir = await Directory.systemTemp.createTemp('smoke-dest-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
      if (await destDir.exists()) await destDir.delete(recursive: true);
    });
    final dest = File('${destDir.path}/omnipass_smoke_export.json');

    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => dest.path,
      stagingRoot: () async => stage,
    );

    final artifact = await adapter.exportToUserFile('omnipass_smoke.json');
    expect(artifact, isNotNull, reason: '导出应返回 artifact');
    expect(await dest.exists(), isTrue, reason: '文件应落在用户选的位置');

    final bytes = await dest.readAsBytes();
    expect(bytes.length, greaterThan(1000), reason: '空档案也要有结构');
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    expect(json['format'], 'omnipass-assets');
    expect(json['schemaVersion'], AppDatabase.schemaVersionValue);

    final tables = (json['tables'] as Map).cast<String, dynamic>();
    int rows(String name) => (tables[name] as List?)?.length ?? 0;

    final names =
        (tables['asset_base'] as List)
            .map((e) => (e as Map)['name']?.toString())
            .whereType<String>()
            .toList()
          ..sort();

    // ignore: avoid_print
    print(
      'SMOKE 导出: ${bytes.length} 字节, 权益 ${rows('asset_base')} 条 ${names.isEmpty ? '' : names}, '
      '商户 ${rows('merchants')}, 积分 ${rows('asset_points')}, '
      '储值 ${rows('asset_stored_value')}, 订阅 ${rows('asset_subscription')}',
    );

    expect(rows('asset_base'), 3);
    expect(names, ['咖啡店积分卡', '洗车月卡', '超市储值卡']);
    expect(rows('merchants'), 3);
    expect(rows('asset_points'), 1);
    expect(rows('asset_stored_value'), 1);
    expect(rows('asset_subscription'), 1);
    expect(await stage.list().toList(), isEmpty, reason: '交付后暂存目录应清空');
  });
}

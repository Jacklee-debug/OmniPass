import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';

import 'support/temp_workspace.dart';

/// CSV 导出不再有默认目录：位置一律由用户在系统面板里选。
/// 用户取消时不得产生任何文件。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  late Directory work;

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    await service.createStoredValueAsset(
      platformId: 1,
      name: '星巴克储值卡',
      initialBalance: 100,
    );
    work = await createTestDirectory('csv-out-');
  });

  tearDown(() async {
    await db.close();
    if (await work.exists()) await work.delete(recursive: true);
  });

  test('用户选定的位置才写入，内容是有损摘要', () async {
    final target = '${work.path}/我的账本.csv';
    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => target,
    );

    final path = await adapter.exportCsvToUserFile('omnipass.csv');

    expect(path, target);
    final file = File(target);
    expect(await file.exists(), isTrue);
    final text = await file.readAsString();
    expect(text, startsWith('ID,名称,平台'));
    expect(text, contains('星巴克储值卡'));
  });

  test('用户取消时不落任何文件', () async {
    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => null,
    );

    expect(await adapter.exportCsvToUserFile('omnipass.csv'), isNull);
    expect(work.listSync(), isEmpty);
  });
}

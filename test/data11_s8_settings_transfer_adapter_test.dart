import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';

import 'support/temp_workspace.dart';

// DATA11 S8 行为 RED：Settings 文件迁移 adapter 的交付/取消/导入接线。
// 当前实现（桩）抛 UnimplementedError，断言应失败。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('导出：artifact 交付到保存位置且 stage 无残留', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '迁移测试',
      initialPoints: 100,
    );

    final stage = await createTestDirectory('s8-export-stage-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });
    final destDir = await createTestDirectory('s8-export-dest-');
    addTearDown(() async {
      if (await destDir.exists()) await destDir.delete(recursive: true);
    });
    final destPath = '${destDir.path}/chosen-dest.json';

    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => destPath,
      stagingRoot: () async => stage,
    );

    final artifact = await adapter.exportToUserFile('omnipass_test.json');

    expect(artifact, isNotNull, reason: '导出应返回 artifact');
    expect(await File(destPath).exists(), isTrue, reason: 'artifact 应交付到保存位置');
    expect(await File(destPath).length(), greaterThan(0));
    expect(await stage.list().toList(), isEmpty, reason: '交付后 stage 应无残留');
  });

  test('导出取消：零副作用', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '迁移测试',
      initialPoints: 100,
    );

    final stage = await createTestDirectory('s8-export-cancel-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => null, // 用户取消
      stagingRoot: () async => stage,
    );

    final artifact = await adapter.exportToUserFile('x.json');

    expect(artifact, isNull, reason: '取消应返回 null');
    expect(await stage.list().toList(), isEmpty, reason: '取消应零副作用');
  });

  test('导入：从文件导入完整迁移成功', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'synthetic-A');
    await a.createPointsAsset(platformId: 1, name: '迁移测试', initialPoints: 100);

    // 先用 v2 导出生成有效迁移文件。
    final exportStage = await createTestDirectory('s8-import-export-');
    addTearDown(() async {
      if (await exportStage.exists()) await exportStage.delete(recursive: true);
    });
    final exported = await a.exportToFile(stagingRoot: exportStage);
    final importStage = await createTestDirectory('s8-import-stage-');
    addTearDown(() async {
      if (await importStage.exists()) await importStage.delete(recursive: true);
    });

    final b = AssetService(db, currentUserId: () async => 'synthetic-B');
    final adapter = SettingsTransferAdapter(
      assetService: b,
      openImportFile: () async => exported.path,
      stagingRoot: () async => importStage,
    );

    final result = await adapter.importFromUserFile();

    expect(result, isNotNull, reason: '导入应返回结果');
    expect(result!.assetCount, greaterThan(0));
    expect(
      await importStage.list().toList(),
      isEmpty,
      reason: '导入后 stage 应无残留',
    );
  });

  test('导出 copy 失败：清理 .part + stage 无残留 + 抛 FileSystemException', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '迁移测试',
      initialPoints: 100,
    );

    final stage = await createTestDirectory('s8-export-copyfail-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final adapter = SettingsTransferAdapter(
      assetService: service,
      // parent 目录不存在 → File.copy 抛 FileSystemException
      saveLocation: (_) async => '${stage.path}/no-such-dir/x.json',
      stagingRoot: () async => stage,
    );

    await expectLater(
      adapter.exportToUserFile('x.json'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await stage.list().toList(), isEmpty, reason: 'copy 失败后 stage 应无残留');
  });

  test('导入取消：零副作用', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');

    final stage = await createTestDirectory('s8-import-cancel-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final adapter = SettingsTransferAdapter(
      assetService: service,
      openImportFile: () async => null, // 用户取消
      stagingRoot: () async => stage,
    );

    final result = await adapter.importFromUserFile();

    expect(result, isNull, reason: '取消应返回 null');
    expect(await stage.list().toList(), isEmpty, reason: '取消应零副作用');
  });

  test('导入文件读取失败：抛 FileSystemException', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');

    final stage = await createTestDirectory('s8-import-readfail-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final adapter = SettingsTransferAdapter(
      assetService: service,
      openImportFile: () async => '${stage.path}/nonexistent.json', // 不存在
      stagingRoot: () async => stage,
    );

    await expectLater(
      adapter.importFromUserFile(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('移动端导出：交给系统另存为，并清理临时明文', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '移动导出',
      initialPoints: 42,
    );
    final stage = await createTestDirectory('s8-mobile-stage-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final written = <List<int>>[];
    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stage,
      chooseMobileDestination: (name) async => 'content://omnipass/$name',
      writeMobileFile: (_, path) async =>
          written.add(await File(path).readAsBytes()),
    );

    final artifact = await adapter.exportToMobileFile('omnipass_mobile.json');

    expect(artifact, isNotNull);
    expect(artifact!.assetCount, 1);
    expect(written, hasLength(1), reason: '字节应交给系统保存');
    expect(written.single, isNotEmpty);
    expect(await stage.list().toList(), isEmpty, reason: '临时明文必须清理');
  });

  test('移动端导出取消：返回 null 且不留临时明文', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '移动取消',
      initialPoints: 5,
    );
    final stage = await createTestDirectory('s8-mobile-cancel-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });

    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stage,
      chooseMobileDestination: (_) async => null,
    );

    expect(await adapter.exportToMobileFile('x.json'), isNull);
    expect(await stage.list().toList(), isEmpty);
  });

  test('移动端部分写入失败会撤销目标并清理暂存', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '移动导出',
      initialPoints: 42,
    );
    final root = await createTestDirectory('saf-partial-export-');
    addTearDown(() => root.delete(recursive: true));
    final stage = Directory('${root.path}/stage');
    final destination = File('${root.path}/selected.json');
    var discarded = 0;
    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stage,
      chooseMobileDestination: (_) async => destination.path,
      writeMobileFile: (path, source) async {
        final bytes = await File(source).openRead(0, 16).first;
        await File(path).writeAsBytes(bytes);
        throw const FileSystemException('provider failed after partial write');
      },
      finishMobileDestination: (_) async =>
          fail('partial export must not commit'),
      discardMobileDestination: (path) async {
        discarded++;
        expect(await File(path).length(), 16);
        await File(path).delete();
      },
    );

    await expectLater(
      adapter.exportToMobileFile('selected.json'),
      throwsA(isA<FileSystemException>()),
    );
    expect(discarded, 1);
    expect(await destination.exists(), isFalse);
    expect(await stage.list().toList(), isEmpty);
  });

  for (final providerFails in [false, true]) {
    test('移动端分块导入在读取${providerFails ? '失败' : '完成'}后释放所选文件', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final source = AssetService(db, currentUserId: () async => 'synthetic-A');
      final target = AssetService(db, currentUserId: () async => 'synthetic-B');
      await source.createPointsAsset(
        platformId: 1,
        name: '分块迁移',
        initialPoints: 100,
      );
      final root = await createTestDirectory('saf-stream-import-');
      addTearDown(() => root.delete(recursive: true));
      final exported = await source.exportToFile(stagingRoot: root);
      final selected = File(exported.path);
      final original = await selected.readAsBytes();
      final stage = Directory('${root.path}/import');
      final closed = <String>[];
      var chunks = 0;
      final adapter = SettingsTransferAdapter(
        assetService: target,
        stagingRoot: () async => stage,
        chooseMobileImport: () async => 'selected-uri',
        readMobileImport: (token) async* {
          expect(token, 'selected-uri');
          for (var start = 0; start < original.length; start += 32) {
            final end = (start + 32).clamp(0, original.length);
            chunks++;
            yield original.sublist(start, end);
            if (providerFails) {
              throw const FileSystemException('provider lost access');
            }
          }
        },
        closeMobileImport: (token) async => closed.add(token),
      );

      if (providerFails) {
        await expectLater(
          adapter.importFromUserFile(),
          throwsA(isA<FileSystemException>()),
        );
        expect(chunks, 1);
      } else {
        expect((await adapter.importFromUserFile())?.assetCount, 1);
        expect(chunks, greaterThan(1));
      }
      expect(
        await target.getAllAssetsWithPlatform(),
        hasLength(providerFails ? 0 : 1),
      );
      expect(closed, ['selected-uri']);
      expect(await selected.readAsBytes(), original);
      expect(await stage.list().toList(), isEmpty);
    });
  }
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/authenticated_fixture.dart';
import 'support/auth_secure_storage_backend.dart';
import 'support/temp_workspace.dart';
import 'remediation_transfer_session_test.dart' show snapshot;

/// 导入只剩 JSON 完整迁移一条路（CSV 只导出，不导回）。
///
/// 会话绑定由服务层保证：挑选文件的过程中登出或换账号，导入必须整体失败，
/// 不落半份数据。这里直接验适配器/服务层，不依赖界面点击。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SessionManager session;
  late AssetService service;
  late Directory fixtureDir;
  late Directory stageDir;
  late String fixturePath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    await session.saveFixtureSession(db, 'A');
    service = AssetService(db, currentUserId: session.getCurrentUserId);
    fixtureDir = await createTestDirectory('imp-fixture-');
    stageDir = await createTestDirectory('imp-stage-');

    // 独立库导出 1 条权益，作为导入源文件。
    final sourceDb = AppDatabase.test(NativeDatabase.memory());
    final sourceService = AssetService(sourceDb, currentUserId: () async => 'A');
    await sourceService.createStoredValueAsset(
      platformId: 1,
      name: 'fixture asset',
      initialBalance: 10,
    );
    final artifact = await sourceService.exportToFile(stagingRoot: fixtureDir);
    fixturePath = '${fixtureDir.path}/fixture.json';
    await File(artifact.path).copy(fixturePath);
    await sourceDb.close();
  });

  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
    if (await fixtureDir.exists()) await fixtureDir.delete(recursive: true);
    if (await stageDir.exists()) await stageDir.delete(recursive: true);
  });

  test('未换会话：导入成功并落 1 条权益', () async {
    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stageDir,
      openImportFile: () async => fixturePath,
    );

    final result = await adapter.importFromUserFile();

    expect(result, isNotNull);
    expect(result!.assetCount, 1);
    expect(await db.getAllAssets(userId: 'A'), hasLength(1));
  });

  test('挑选文件时登出：整体失败且库无变化', () async {
    final before = await snapshot(db);
    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stageDir,
      openImportFile: () async {
        await session.logout();
        return fixturePath;
      },
    );

    await expectLater(adapter.importFromUserFile(), throwsA(anything));
    expect(await snapshot(db), before);
  });

  test('挑选文件时换账号：整体失败且目标账号无数据', () async {
    final adapter = SettingsTransferAdapter(
      assetService: service,
      stagingRoot: () async => stageDir,
      openImportFile: () async {
        await session.logout();
        await session.saveFixtureSession(db, 'B');
        return fixturePath;
      },
    );

    await expectLater(adapter.importFromUserFile(), throwsA(anything));
    // 换账号本身会新增 users 行，因此这里只看「权益数据有没有被写进去」。
    expect(await db.getAllAssets(userId: 'A'), isEmpty);
    expect(await db.getAllAssets(userId: 'B'), isEmpty);
  });
}

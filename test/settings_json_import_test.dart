import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

// Settings 纵向入口（v2 文件迁移）的 UI 接线：导入权益迁移文件、拒绝无效文件。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;
  late Directory directory;
  String clipboardText = '';
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  setUp(() async {
    directory = await createTestDirectory('omnipass-import-ui-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String;
          }
          if (call.method == 'Clipboard.getData') {
            return {'text': clipboardText};
          }
          return null;
        });
    database = AppDatabase.test(NativeDatabase.memory());
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await SessionManager(database).saveFixtureSession(database, 'target');
  });
  tearDown(() async {
    await database.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await directory.delete(recursive: true);
  });

  Future<void> openImportFileDialog(
    WidgetTester tester,
    String filePath,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          settingsTransferAdapterProvider.overrideWithValue(
            SettingsTransferAdapter(
              assetService: AssetService(
                database,
                currentUserId: () async => 'target',
              ),
              openImportFile: () async => filePath,
              stagingRoot: () async => directory,
            ),
          ),
        ],
        child: const MaterialApp(home: SettingsCenterPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('数据管理'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('导入数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入数据'));
    await tester.pumpAndSettle();
    // CSV 导回入口已移除：导入只剩完整迁移文件。
    expect(find.text('导入 CSV 摘要'), findsNothing);
    expect(find.textContaining('CSV 只用于查看与分享'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('导入权益迁移文件'));
      // 导入是真实文件 IO：固定 sleep 100ms 在机器忙时会不够（偶发失败）。
      // 改为等结果文案出现，最多 6 秒。
      for (var i = 0; i < 300; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (find.textContaining('已导入').evaluate().isNotEmpty ||
            find.textContaining('导入失败').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('settings imports transfer file preserving item current', (
    tester,
  ) async {
    final source = AssetService(database, currentUserId: () async => 'source');
    final filePath = (await tester.runAsync(() async {
      final asset = await source.createStoredValueAsset(
        platformId: 1,
        name: '迁移副本',
      );
      await source.addItem(
        assetId: asset,
        itemType: 'balance',
        name: '储值余额',
        unit: '元',
        baseline: 50,
        current: 35,
      );
      // v2 导出生成有效迁移文件。
      final stage = await createTestDirectory('s8-import-src-');
      addTearDown(() async {
        if (await stage.exists()) await stage.delete(recursive: true);
      });
      final exported = await source.exportToFile(stagingRoot: stage);
      final dest = '${directory.path}/transfer-src.json';
      await File(exported.path).copy(dest);
      return dest;
    }))!;

    await openImportFileDialog(tester, filePath);

    expect(find.text('已导入 1 条权益'), findsOneWidget);
    final target = AssetService(database, currentUserId: () async => 'target');
    await tester.runAsync(() async {
      final copied = await target.getAllAssetsWithPlatform();
      expect(copied, hasLength(1));
      expect(
        (await target.getItems(copied.single.asset.id)).single.current,
        35,
      );
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'settings rejects invalid transfer file without a false success message',
    (tester) async {
      final invalidPath = '${directory.path}/invalid.json';
      await tester.runAsync(() async {
        await File(invalidPath).writeAsString('[]');
      });

      await openImportFileDialog(tester, invalidPath);

      expect(find.textContaining('迁移文件无效'), findsOneWidget);
      expect(find.textContaining('已导入 '), findsNothing);
      await tester.runAsync(() async {
        expect(await database.select(database.assetBase).get(), isEmpty);
      });
      await tester.pumpWidget(const SizedBox());
    },
  );
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'support/temp_workspace.dart';

// DATA10 C E1 生命周期边界：接口形态 A（服务自持 artifact）下的取消/清理/失效语义。
// 每个用例都断言 stagingRoot 在失败或成功后不留加密暂存或半成品 artifact。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DATA10 export leaves no staging residue on success', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'A');
    await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);
    final root = await createTestDirectory('data10-export-lifecycle-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final artifact = await a.exportToFile(stagingRoot: root);
    // The artifact file survives for the adapter, but the encrypted stage
    // (asset-transfer-*) must be gone; only the artifact dir remains.
    final children = await root.list().toList();
    final names = children.map((e) => e.path.split('/').last).toList();
    expect(names.where((n) => n.startsWith('asset-transfer-')), isEmpty);
    expect(names.where((n) => n.startsWith('asset-export-')), hasLength(1));
    expect(await File(artifact.path).exists(), isTrue);
  });

  test(
    'DATA10 export rejects epoch change before delivering any artifact',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      var calls = 0;
      final a = AssetService(
        db,
        currentUserId: () async {
          if (++calls > 1) {
            SessionNotificationAction.invalidate();
          }
          return 'A';
        },
      );
      await db.customStatement(
        'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name) '
        "VALUES ('A',1,'other','other','seed')",
      );
      final root = await createTestDirectory('data10-export-lifecycle-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AssetExportArtifact? delivered;
      await expectLater(
        () async => delivered = await a.exportToFile(stagingRoot: root),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
      expect(delivered, isNull);
      // No artifact dir left behind; encrypted stage is cleaned up in finally.
      final names = (await root.list().toList()).map(
        (e) => e.path.split('/').last,
      );
      expect(names.where((n) => n.startsWith('asset-export-')), isEmpty);
      expect(names.where((n) => n.startsWith('asset-transfer-')), isEmpty);
    },
  );

  test(
    'DATA10 export rejects account switch before delivering any artifact',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      var calls = 0;
      final a = AssetService(
        db,
        currentUserId: () async {
          if (++calls > 1) return 'B';
          return 'A';
        },
      );
      await db.customStatement(
        'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name) '
        "VALUES ('A',1,'other','other','seed')",
      );
      final root = await createTestDirectory('data10-export-lifecycle-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AssetExportArtifact? delivered;
      await expectLater(
        () async => delivered = await a.exportToFile(stagingRoot: root),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', '迁移期间账户已切换'),
        ),
      );
      expect(delivered, isNull);
      final names = (await root.list().toList()).map(
        (e) => e.path.split('/').last,
      );
      expect(names.where((n) => n.startsWith('asset-export-')), isEmpty);
      expect(names.where((n) => n.startsWith('asset-transfer-')), isEmpty);
    },
  );
}

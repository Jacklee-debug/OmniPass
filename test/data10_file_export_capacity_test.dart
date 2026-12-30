// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'support/temp_workspace.dart';

// DATA10 C 容量实测（只加测试，不改产品）。E1 三条保留断言之一：
// 128 MiB / 1 M 行是工程假设，实测前不得作承诺。本文件给出两个真实数据点——
// (1) 数万行规模的有界往返（keyset 分页无重无漏、产物可回导、真实字节/行/耗时）；
// (2) 单行超 2 MiB 的 fail-closed（可识别错误 + 不产出 artifact）。
// 注意：这是代表性数据点，不是 128 MiB 全量实测；不得据此宣称支持上限。

class _PageGate extends QueryInterceptor {
  final pageSizes = <int>[];
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (statement.contains('__rowid')) pageSizes.add(rows.length);
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'DATA10 capacity: tens-of-thousands row export round-trips bounded',
    // 分类清单锁死后种子变大（54 类型 + 49 预置商户），整库导出略慢；
    // 断言仍是「能跑完且在预算内」，超时放宽到 120s。
    timeout: const Timeout(Duration(minutes: 2)),
    () async {
      final gate = _PageGate();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'cap-A');
      final b = AssetService(db, currentUserId: () async => 'cap-B');
      await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);

      // 20,000 standalone rows (450 B remark each) ≈ 21 MiB wire (measured).
      const rowCount = 20000;
      final remark = 'cap-only-' * 50; // 450 B
      final sw = Stopwatch()..start();
      for (var i = 0; i < rowCount; i++) {
        await db.customStatement(
          'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
          "VALUES ('cap-A',1,'other','other','cap-$i',?)",
          [remark],
        );
      }
      sw.stop();
      final seedMs = sw.elapsedMilliseconds;

      final root = await createTestDirectory('data10-capacity-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      sw
        ..reset()
        ..start();
      final artifact = await a.exportToFile(stagingRoot: root);
      sw.stop();
      final exportMs = sw.elapsedMilliseconds;

      expect(artifact.assetCount, rowCount + 1);
      expect(artifact.byteCount, greaterThan(2 * 1024 * 1024));

      sw
        ..reset()
        ..start();
      final result = await b.importFromJsonStream(
        File(artifact.path).openRead(),
        stagingRoot: root,
      );
      sw.stop();
      final importMs = sw.elapsedMilliseconds;

      expect(result.assetCount, rowCount + 1);
      final target = await db
          .customSelect(
            "SELECT COUNT(*) n FROM asset_base WHERE user_id='cap-B'",
          )
          .getSingle();
      expect(target.read<int>('n'), rowCount + 1);

      // keyset pagination: no page exceeds the page size, and many pages ran.
      expect(gate.pageSizes, isNotEmpty);
      expect(
        gate.pageSizes.every((n) => n <= AssetServiceFileExport.exportPageSize),
        isTrue,
      );
      final pages = gate.pageSizes.length;
      print(
        'DATA10_CAPACITY ${jsonEncode({'rowCount': rowCount, 'artifactBytes': artifact.byteCount, 'seedMs': seedMs, 'exportMs': exportMs, 'importMs': importMs, 'pageReads': pages, 'maxPage': gate.pageSizes.reduce((x, y) => x > y ? x : y)})}',
      );
      expect(pages, greaterThan(5), reason: '数万行必须走多页 keyset 分页');
    },
  );

  test(
    'DATA10 capacity: single row over 2 MiB fails closed with no artifact',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'cap-A');
      await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);
      // ~700,000 CJK chars ≈ 2.1 MB UTF-8 > 2 MiB, but < 1 M chars so the
      // TEXT-length field check (1e6 chars) does not fire first.
      final huge = '账' * 700000;
      await db.customStatement(
        'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
        "VALUES ('cap-A',1,'other','other','huge',?)",
        [huge],
      );

      final root = await createTestDirectory('data10-capacity-row-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      AssetExportArtifact? delivered;
      await expectLater(
        () async => delivered = await a.exportToFile(stagingRoot: root),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            '单条迁移记录超过导入预算',
          ),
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

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'support/temp_workspace.dart';

// DATA10 C 验证补片（只加测试，不改产品）：补 E1 验收挂起的两项保留断言——
// (1) 分页有界见证：exportToFile 的 keyset 分页读取每次 SELECT 返回行数 ≤ 页大小；
// (2) 目标库关闭重开：导入结果在独立重开后仍可核对（持久 receipt + 业务行）。

/// Records row counts of every SELECT that the paginated export issues.
class _PaginationGate extends QueryInterceptor {
  final maxRows = <int>[];
  int pageReads = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (statement.contains('__rowid')) {
      pageReads++;
      maxRows.add(rows.length);
    }
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'DATA10 exportToFile paginates: no single SELECT exceeds the page size',
    () async {
      final gate = _PaginationGate();
      final db = AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'synthetic-A');
      await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);
      final remark = 'synthetic-only-' * 90;
      for (var i = 0; i < 1800; i++) {
        await db.customStatement(
          'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
          "VALUES ('synthetic-A',1,'other','other','synthetic-$i',?)",
          [remark],
        );
      }

      final root = await createTestDirectory('data10-verify-page-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final artifact = await a.exportToFile(stagingRoot: root);

      // 1801 asset_base rows across a page size of 256 ⇒ multiple pages.
      expect(gate.pageReads, greaterThan(1), reason: '1801 行必须以多页读取，单页读不出多页');
      expect(
        gate.maxRows.every((n) => n <= AssetServiceFileExport.exportPageSize),
        isTrue,
        reason: '任何一页都不得超过分页上限',
      );
      expect(
        gate.maxRows.reduce((x, y) => x > y ? x : y),
        AssetServiceFileExport.exportPageSize,
        reason: '最大页应恰好达到页大小，证明分页确实发生',
      );
      expect(artifact.assetCount, 1801);
    },
  );

  test('DATA10 import persists across target database reopen', () async {
    final dir = await createTestDirectory('data10-verify-reopen-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/target.db');
    final source = AppDatabase.test(NativeDatabase.memory());
    addTearDown(source.close);
    final a = AssetService(source, currentUserId: () async => 'src');
    await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 5);
    final staging = await createTestDirectory('data10-verify-reopen-stg-');
    addTearDown(() async {
      if (await staging.exists()) await staging.delete(recursive: true);
    });
    final artifact = await a.exportToFile(stagingRoot: staging);

    var db = AppDatabase.test(NativeDatabase(file));
    var b = AssetService(db, currentUserId: () async => 'dst');
    final result = await b.importFromJsonStream(
      File(artifact.path).openRead(),
      stagingRoot: staging,
    );
    expect(
      await b.checkFileTransfer(result.operationId),
      AssetFileTransferCheck.committed,
    );
    await db.close();

    // Reopen the same physical target file; the receipt and rows must remain.
    db = AppDatabase.test(NativeDatabase(file));
    addTearDown(db.close);
    b = AssetService(db, currentUserId: () async => 'dst');
    expect(
      await b.checkFileTransfer(result.operationId),
      AssetFileTransferCheck.committed,
    );
    final rows = await db
        .customSelect("SELECT COUNT(*) n FROM asset_base WHERE user_id='dst'")
        .getSingle();
    expect(rows.read<int>('n'), 1);
    final receipt = await db
        .customSelect(
          "SELECT * FROM asset_transfer_receipts WHERE user_id='dst'",
        )
        .getSingle();
    expect(receipt.data['operation_id'], result.operationId);
  });
}

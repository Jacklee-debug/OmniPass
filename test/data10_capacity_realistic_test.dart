// ignore_for_file: avoid_print
// 真实规模容量实测（进日常门禁，约 5-15 秒）。
//
// 依据：极端重度用户 ≈ 1000 张卡 × 10 条目 ≈ 1.1 万行，已是十年使用量的
// 三四倍冗余。`provisionalMaxFileRows = 1000000` 只是文件护栏，不是产品目标。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'support/temp_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('capacity: realistic heavy user (1000 cards x 10 items) round-trips', () async {
    const cardCount = 1000;
    const itemsPerCard = 10;

    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'cap-A');
    final b = AssetService(db, currentUserId: () async => 'cap-B');
    await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);

    var peakRss = 0;
    void sample() {
      final rss = ProcessInfo.currentRss;
      if (rss > peakRss) peakRss = rss;
    }

    final sw = Stopwatch()..start();
    await db.transaction(() async {
      for (var i = 0; i < cardCount; i++) {
        await db.customStatement(
          'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
          "VALUES ('cap-A',1,'other','other','card-$i',?)",
          ['重度用户模拟'],
        );
      }
      final ids = (await db
              .customSelect(
                "SELECT id FROM asset_base WHERE user_id='cap-A' ORDER BY id",
              )
              .get())
          .map((r) => r.read<int>('id'))
          .toList();
      for (final id in ids) {
        for (var j = 0; j < itemsPerCard; j++) {
          await db.customStatement(
            'INSERT INTO asset_items (user_id, asset_id, item_type, name, unit, current) '
            "VALUES ('cap-A', ?, 'times', 'item-$j', '次', 10)",
            [id],
          );
        }
      }
    });
    sw.stop();
    final seedMs = sw.elapsedMilliseconds;
    sample();

    final root = await createTestDirectory('data10-realistic-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    sw
      ..reset()
      ..start();
    final artifact = await a.exportToFile(stagingRoot: root);
    sw.stop();
    final exportMs = sw.elapsedMilliseconds;
    sample();

    sw
      ..reset()
      ..start();
    final result = await b.importFromJsonStream(
      File(artifact.path).openRead(),
      stagingRoot: root,
    );
    sw.stop();
    final importMs = sw.elapsedMilliseconds;
    sample();

    final cards = await db
        .customSelect("SELECT COUNT(*) n FROM asset_base WHERE user_id='cap-B'")
        .getSingle();
    final items = await db
        .customSelect("SELECT COUNT(*) n FROM asset_items WHERE user_id='cap-B'")
        .getSingle();
    final itemsA = await db
        .customSelect("SELECT COUNT(*) n FROM asset_items WHERE user_id='cap-A'")
        .getSingle();

    expect(artifact.assetCount, cardCount + 1);
    expect(result.assetCount, cardCount + 1);
    expect(cards.read<int>('n'), cardCount + 1);
    // 条目总数必须与源库一致（含 createPointsAsset 自带的条目）。
    expect(items.read<int>('n'), itemsA.read<int>('n'));
    expect(items.read<int>('n'), greaterThanOrEqualTo(itemsPerCard * cardCount));

    print(
      'DATA10_CAPACITY_REALISTIC ${jsonEncode({
        'cards': cardCount,
        'itemsPerCard': itemsPerCard,
        'rows': cardCount + itemsPerCard * cardCount,
        'artifactBytes': artifact.byteCount,
        'seedMs': seedMs,
        'exportMs': exportMs,
        'importMs': importMs,
        'peakRssMiB': (peakRss / 1024 / 1024).toStringAsFixed(1),
      })}',
    );
  });

  test('capacity: stream larger than the byte budget is rejected before parsing', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'cap-A');

    final root = await createTestDirectory('data10-oversize-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    // 合法开头 + 129 MiB 空白：空白被扫描器跳过，字节预算先于语法错误触发。
    final blanks = List<int>.filled(1024 * 1024, 32); // ' '
    final stream = Stream<List<int>>.fromIterable([
      utf8.encode('{'),
      ...List<List<int>>.generate(129, (_) => blanks),
    ]);

    await expectLater(
      () => a.importFromJsonStream(stream, stagingRoot: root),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          '迁移文件超过暂定工程预算',
        ),
      ),
    );

    // 拒绝后不得留下 staging 残留。
    final leftovers = (await root.list().toList())
        .map((e) => e.path.split('/').last)
        .where((n) => n.startsWith('asset-transfer-'))
        .toList();
    expect(leftovers, isEmpty);
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/storage/app_paths.dart';
import 'package:path/path.dart' as p;

/// 库位置迁移：新位置优先、旧库复制并留档、失败回退旧位置。
void main() {
  late Directory root;
  late Directory documents;
  late Directory support;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('omnipass_paths_');
    documents = Directory(p.join(root.path, 'Documents'))..createSync();
    support = Directory(p.join(root.path, 'Support'))..createSync();
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('全新安装：库建在应用支持目录，文稿里不留文件', () async {
    final file = await resolveDatabaseFile(
      documentsDir: documents,
      supportDir: support,
    );
    expect(file.path, p.join(support.path, 'OmniPass', 'omnipass.db'));
    expect(await file.parent.exists(), isTrue);
    expect(
      Directory(documents.path).listSync().whereType<File>(),
      isEmpty,
      reason: '文稿目录不应因为建库而多出文件',
    );
  });

  test('旧库存在：复制到新位置，旧文件改名留档', () async {
    final legacy = File(p.join(documents.path, 'omnipass.db'));
    await legacy.writeAsBytes(List<int>.generate(2048, (i) => i % 256));

    final file = await resolveDatabaseFile(
      documentsDir: documents,
      supportDir: support,
    );

    expect(file.path, p.join(support.path, 'OmniPass', 'omnipass.db'));
    expect(await file.length(), 2048);
    expect(await legacy.exists(), isFalse, reason: '旧文件应被改名');
    final archived = documents
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('omnipass.db.migrated-'))
        .toList();
    expect(archived, hasLength(1));
    expect(await archived.single.length(), 2048, reason: '留档必须是原始字节');
  });

  test('新位置已有库：不覆盖、不动旧文件', () async {
    final target = File(p.join(support.path, 'OmniPass', 'omnipass.db'));
    await target.parent.create(recursive: true);
    await target.writeAsBytes([9, 9, 9]);
    final legacy = File(p.join(documents.path, 'omnipass.db'));
    await legacy.writeAsBytes([1, 1, 1, 1]);

    final file = await resolveDatabaseFile(
      documentsDir: documents,
      supportDir: support,
    );

    expect(await file.readAsBytes(), [9, 9, 9]);
    expect(await legacy.exists(), isTrue);
  });

  test('旧库是空文件：不迁移，继续用旧位置', () async {
    final legacy = File(p.join(documents.path, 'omnipass.db'));
    await legacy.writeAsBytes([]);

    final file = await resolveDatabaseFile(
      documentsDir: documents,
      supportDir: support,
    );

    expect(file.path, legacy.path, reason: '空文件迁移没有意义，回退旧位置');
    expect(await legacy.exists(), isTrue);
  });
}

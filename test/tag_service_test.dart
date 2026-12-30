import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/tag_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TagService 标签与打标', () {
    late AppDatabase db;
    late TagService service;
    String currentUserId = 'user-a';

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = TagService(db, currentUserId: () async => currentUserId);
      currentUserId = 'user-a';
    });

    tearDown(() async {
      await db.close();
    });

    test('标签创建/列表/删除', () async {
      final id = await service.createTag('重要', color: '#EF4444');
      expect(id, greaterThan(0));
      final tags = await service.listTags();
      expect(tags, hasLength(1));
      expect(tags.single.name, '重要');
      expect(tags.single.color, '#EF4444');

      await service.deleteTag(id);
      expect(await service.listTags(), isEmpty);
    });

    test('空名称拒绝', () async {
      await expectLater(service.createTag('  '), throwsException);
    });

    test('打标/取消打标/幂等/账户隔离', () async {
      // 直接建权益（绕过 UI 层）
      final assetId = await db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('测试权益'),
        platformId: const Value(1),
        assetType: const Value('points'),
      ));
      final tagId = await service.createTag('旅行');

      await service.assignTag(assetId, tagId);
      await service.assignTag(assetId, tagId); // 幂等，不重复
      var tags = await service.getTagsForAsset(assetId);
      expect(tags, hasLength(1));

      await service.removeTag(assetId, tagId);
      tags = await service.getTagsForAsset(assetId);
      expect(tags, isEmpty);

      // 跨账户读取为空
      currentUserId = 'user-b';
      expect(await service.getTagsForAsset(assetId), isEmpty);
    });
  });
}

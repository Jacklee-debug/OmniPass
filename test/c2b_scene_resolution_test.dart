// 分类清单锁死后的回归：商户类型只给默认场景，场景由权益类型决定。
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/asset_categories.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('商户类型 → 默认场景只产出规范分类 id', () {
    test('54 个商户类型的默认场景都在 12 类里，且没有 service', () {
      for (final type in catalogMerchantTypes) {
        expect(
          assetCategoryIds,
          contains(type.defaultSceneId),
          reason: '${type.name} 的默认场景 ${type.defaultSceneId} 必须是规范 id',
        );
        expect(type.defaultSceneId, isNot('service'));
        expect(
          EquityCatalogService.sceneKeysForCategory(type.name),
          [type.defaultSceneId],
          reason: '每个商户类型只有一个默认场景',
        );
      }
    });

    test('未知商户类型返回空，不臆造分类', () {
      expect(EquityCatalogService.sceneKeysForCategory('不存在的行业'), isEmpty);
      expect(EquityCatalogService.sceneKeysForCategory(null), isEmpty);
    });
  });

  group('权益类型 → 场景', () {
    test('专属类型的场景都是规范 id', () {
      for (final v in catalogVarieties.where((v) => !v.isGeneric)) {
        expect(assetCategoryIds, contains(v.sceneId));
        expect(EquityCatalogService.sceneKeyOfVariety(v.name), v.sceneId);
      }
    });

    test('通用类型不绑场景，旧调用回落 other', () {
      for (final name in catalogGenericVarieties) {
        expect(EquityCatalogService.sceneIdOfVariety(name), isNull);
        expect(EquityCatalogService.sceneKeyOfVariety(name), 'other');
      }
      expect(EquityCatalogService.sceneKeyOfVariety('完全没见过的品种'), 'other');
    });

    test('通用类型按商户解析出场景', () {
      expect(
        EquityCatalogService.resolveSceneFor(
          variety: '会员卡',
          merchantTypeName: '在线影视',
        ),
        'media',
      );
      expect(
        EquityCatalogService.resolveSceneFor(
          variety: '会员卡',
          merchantTypeName: '在线旅游平台',
          learnedSceneId: 'daily',
        ),
        'daily',
      );
    });
  });

  group('按场景取专属类型', () {
    test('娱乐影音只出本场景专属，不串工具订阅', () async {
      final list = await EquityCatalogService().varietiesForScene('media');
      expect(list, containsAll(['电影票', '游戏账号', '游戏装备']));
      expect(list, isNot(contains('软件订阅')));
      expect(list, isNot(contains('会员卡')));
    });

    test('日常消费没有专属类型', () async {
      expect(await EquityCatalogService().varietiesForScene('daily'), isEmpty);
    });
  });
}

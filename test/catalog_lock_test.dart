// 分类清单锁死：结构完整性与组合表断言（契约见 docs/分类清单锁死设计-2026-10-29.md）。
import 'package:flutter_test/flutter_test.dart';
import 'dart:io';

import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/core/constants/item_types.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  group('三层清单结构', () {
    test('场景 12 项，id 与名称唯一', () {
      expect(catalogScenes.length, 12);
      expect(catalogScenes.map((s) => s.id).toSet().length, 12);
      expect(catalogScenes.map((s) => s.name).toSet().length, 12);
      expect(catalogScenes.any((s) => s.id == 'other'), isTrue);
    });

    test('商户类型 54 项，id/名称唯一且默认场景合法', () {
      expect(catalogMerchantTypes.length, 54);
      expect(catalogMerchantTypes.map((m) => m.id).toSet().length, 54);
      expect(catalogMerchantTypes.map((m) => m.name).toSet().length, 54);
      for (final m in catalogMerchantTypes) {
        expect(
          catalogSceneById(m.defaultSceneId),
          isNotNull,
          reason: '${m.name} 的默认场景 ${m.defaultSceneId} 不存在',
        );
        expect(m.group.trim().isNotEmpty, isTrue);
      }
    });

    test('权益类型 42 项 = 通用 5 + 专属 37，名称唯一', () {
      expect(catalogVarieties.length, 42);
      expect(catalogVarieties.map((v) => v.name).toSet().length, 42);
      expect(catalogGenericVarieties.length, 5);
      expect(catalogVarieties.where((v) => v.isGeneric).length, 5);
      expect(catalogVarieties.where((v) => !v.isGeneric).length, 37);
      for (final v in catalogVarieties.where((v) => !v.isGeneric)) {
        expect(
          catalogSceneById(v.sceneId!),
          isNotNull,
          reason: '${v.name} 的场景 ${v.sceneId} 不存在',
        );
      }
    });

    test('专属类型覆盖 11 个场景，日常消费无专属', () {
      final scenes = catalogVarieties
          .where((v) => !v.isGeneric)
          .map((v) => v.sceneId!)
          .toSet();
      expect(scenes.contains('daily'), isFalse);
      expect(scenes.length, 11);
    });
  });

  group('通用形态组合表', () {
    test('54 个商户类型都有条目，出现组合合计 141', () {
      expect(genericVarietiesByMerchantType.length, 54);
      final total = genericVarietiesByMerchantType.values.fold<int>(
        0,
        (sum, list) => sum + list.length,
      );
      expect(total, 141);
    });

    test('只允许清单内的通用形态，且无重复', () {
      for (final entry in genericVarietiesByMerchantType.entries) {
        expect(catalogMerchantTypeByName(entry.key), isNotNull);
        expect(
          entry.value.toSet().length,
          entry.value.length,
          reason: '${entry.key} 有重复组合',
        );
        for (final v in entry.value) {
          expect(
            catalogGenericVarieties.contains(v),
            isTrue,
            reason: '${entry.key} 出现了非通用形态 $v',
          );
        }
      }
    });

    test('4 个商户整行无通用形态', () {
      const empty = ['个人房东', '地产中介/开发商', '保险公司', '证书培训机构'];
      for (final name in empty) {
        expect(genericVarietiesByMerchantType[name], isEmpty, reason: name);
      }
    });

    test('组合表可推出选单：航空公司优先里程，券包退出常规推荐', () {
      final list = varietiesForMerchantType('航空公司');
      expect(list, containsAll(['会员卡', '积分账户']));
      expect(list, isNot(contains('优惠券包')));
      expect(list, containsAll(['里程账户', '机场贵宾权益']));
      expect(list.contains('储值预存卡'), isFalse);
      expect(list.length, 4);
      // 审查修订版显式表优先：结果必须与表一致。
      expect(list, varietiesByMerchantTypeOverride['航空公司']);
    });

    test('无通用形态的商户只剩专属类型', () {
      expect(varietiesForMerchantType('个人房东'), ['租赁合同', '车位租赁']);
      expect(varietiesForMerchantType('个人房东'), isNot(contains('会员卡')));
      expect(
        varietiesForMerchantType('地产中介/开发商'),
        containsAll(['租赁合同', '车位租赁']),
      );
      // 保险公司无通用形态，只剩「权益保障」场景的专属类型（含保修与体检，
      // 按场景给候选；按商户细分专属属于后续可选优化）。
      expect(varietiesForMerchantType('保险公司').first, '保险');
      expect(varietiesForMerchantType('保险公司'), isNot(contains('储值预存卡')));
    });
  });

  group('场景解析', () {
    test('专属型直接用自己的场景', () {
      expect(
        resolveSceneId(varietyName: '里程账户', merchantTypeName: '电商平台'),
        'travel',
      );
      expect(
        resolveSceneId(varietyName: '租赁合同', merchantTypeName: '银行'),
        'housing',
      );
    });

    test('通用型按商户类型默认场景兜底', () {
      expect(
        resolveSceneId(varietyName: '会员卡', merchantTypeName: '在线影视'),
        'media',
      );
      expect(
        resolveSceneId(varietyName: '会员卡', merchantTypeName: '移动运营商'),
        'telecom',
      );
    });

    test('商户历史优先于默认场景', () {
      expect(
        resolveSceneId(
          varietyName: '会员卡',
          merchantTypeName: '在线旅游平台',
          learnedSceneId: 'family',
        ),
        'travel',
        reason: 'family 不在锁定清单里，视为无效历史，回落默认场景',
      );
      expect(
        resolveSceneId(
          varietyName: '会员卡',
          merchantTypeName: '在线旅游平台',
          learnedSceneId: 'daily',
        ),
        'daily',
      );
    });

    test('未知权益类型与未知商户落其他', () {
      expect(resolveSceneId(varietyName: '不存在的类型'), 'other');
      expect(
        resolveSceneId(varietyName: '会员卡', merchantTypeName: '不存在的商户类型'),
        'other',
      );
    });
  });

  group('权益类型 ↔ 默认条目模板', () {
    test('「AI 服务」不再是权益类型（它是商户类型），新增「API 额度」', () {
      final names = catalogVarieties.map((v) => v.name).toSet();
      expect(
        names.contains('AI 服务'),
        isFalse,
        reason: 'AI 服务是商户行业分类，不是「你拿到的东西」',
      );
      expect(names.contains('API 额度'), isTrue);
      expect(catalogVarieties.length, 42, reason: '删一个加一个，数量不变');
      expect(catalogVersion, '2026.10.31.1');
    });

    test('API 额度归 tools 场景，独立使用额度，单位待确认', () {
      final variety = catalogVarieties.firstWhere((v) => v.name == 'API 额度');
      expect(variety.sceneId, 'tools');
      final tpl = catalogDefaultTemplatesFor('API 额度').single;
      expect(tpl.type, 'usage_quota');
      expect(tpl.unit, isEmpty);
    });

    test('软件订阅默认按月服务期；软件授权无周期', () {
      final sub = catalogDefaultTemplatesFor('软件订阅').single;
      expect(sub.type, 'service');
      expect(sub.name, '服务期');
      expect(sub.renewCycle, 'monthly');
      expect(sub.autoRenew, isFalse);

      final lic = catalogDefaultTemplatesFor('软件授权').single;
      expect(lic.renewCycle, 'none');
    });

    test('没有配置的权益类型返回空列表，不臆造余额事实', () {
      expect(catalogDefaultTemplatesFor('其他'), isEmpty);
    });
  });

  group('条目类型锁死清单', () {
    test('十种条目类型，id/名称/单位唯一且固定', () {
      expect(kItemTypes.length, 10);
      expect(kItemTypes.map((t) => t.id).toSet().length, 10);
      expect(kItemTypes.map((t) => t.label).toSet().length, 10);
      expect(itemTypeUnit('duration'), '小时');
      expect(itemTypeUnit('ticket'), '张');
      expect(itemTypeUnit('balance'), '元');
    });

    test('时长与张数计入数量型条目', () {
      expect(kQuantityItemTypes.contains('duration'), isTrue);
      expect(kQuantityItemTypes.contains('ticket'), isTrue);
    });
  });

  group('预设条目名称与条目类型关联', () {
    test('每个默认模板的条目名称都在对应类型的预设名单里', () {
      for (final entry in catalogDefaultTemplates.entries) {
        for (final tpl in entry.value) {
          final names =
              EquityCatalogService.defaultItemNames[tpl.type] ??
              const <String>[];
          expect(
            names,
            contains(tpl.name),
            reason: '${entry.key} 的默认条目「${tpl.name}」应预置在 ${tpl.type} 类型下',
          );
        }
      }
    });

    test('十种条目类型都有预设名称，且名称不跨类型重复', () {
      const types = [
        'balance',
        'times',
        'duration',
        'ticket',
        'points',
        'mileage',
        'service',
        'credit',
        'debt',
        'usage_quota',
      ];
      final seen = <String>{};
      for (final type in types) {
        final names = EquityCatalogService.defaultItemNames[type]!;
        expect(names, isNotEmpty, reason: '$type 需要预设名称');
        for (final name in names) {
          expect(seen.add(name), isTrue, reason: '「$name」在多个类型里重复');
        }
      }
    });

    test('商户建档不再提供「新建权益类型」入口', () {
      final source = File(
        'lib/features/settings/presentation/merchant_manage_page.dart',
      ).readAsStringSync();
      expect(source.contains('新建权益类型'), isFalse);
      expect(source.contains('移除该模板'), isTrue);
    });

    test('分类清单入口只读，且标注清单随版本更新', () {
      // v1.0.0 起，商户/权益/条目三类清单从「设置」移到账户页的「分类清单」，
      // 设置里不再出现只读清单入口。
      final settings = File(
        'lib/features/settings/presentation/settings_center_page.dart',
      ).readAsStringSync();
      expect(settings.contains('锁定清单，随版本更新'), isFalse);
      expect(
        settings.contains("context.push('/merchant-categories')"),
        isFalse,
      );
      expect(settings.contains("context.push('/equity-varieties')"), isFalse);
      expect(settings.contains("context.push('/equity-types')"), isFalse);

      final catalog = File(
        'lib/features/settings/presentation/catalog_reference_page.dart',
      ).readAsStringSync();
      expect(catalog.contains('清单版本'), isTrue);
      expect(catalog.contains('只读'), isTrue);
    });
  });
}

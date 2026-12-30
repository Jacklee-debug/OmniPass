import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/asset_types.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/core/constants/item_types.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final scenario in <(String, List<String>, bool, String)>[
    ('储值预存卡', ['balance'], false, AssetTypes.storedValue),
    ('API 额度', ['balance'], false, AssetTypes.storedValue),
    ('软件订阅', ['balance'], false, AssetTypes.subscription),
    ('会员卡', ['service'], true, AssetTypes.subscription),
    ('通信套餐', ['service', 'balance'], true, AssetTypes.subscription),
    ('软件授权', ['service'], false, AssetTypes.other),
    ('账号与凭证', ['service'], false, AssetTypes.other),
    ('次卡', ['times'], false, AssetTypes.other),
    ('云资源', ['duration'], false, AssetTypes.other),
    ('优惠券包', ['ticket'], false, AssetTypes.other),
    ('积分账户', ['points'], false, AssetTypes.points),
    ('信用卡', ['credit', 'balance'], false, AssetTypes.credit),
    ('里程账户', ['mileage'], false, AssetTypes.mileage),
    ('消费贷账户', ['debt'], false, AssetTypes.debt),
    ('其他', [], false, AssetTypes.other),
  ]) {
    test('${scenario.$1} uses its facts and contract, not its scene', () {
      expect(
        assetTypeForItemProfile(
          scenario.$2,
          variety: scenario.$1,
          hasRecurringService: scenario.$3,
        ),
        scenario.$4,
      );
    });
  }

  test(
    'all merchant industries recommend valid unique catalog varieties',
    () async {
      final catalog = EquityCatalogService();
      for (final merchantType in catalogMerchantTypes) {
        final choices = await catalog.varietiesForMerchant(
          'fixture-${merchantType.id}',
          merchantType.name,
        );
        expect(
          choices.toSet().length,
          choices.length,
          reason: merchantType.name,
        );
        for (final choice in choices) {
          expect(
            catalogVarietyByName(choice),
            isNotNull,
            reason: merchantType.name,
          );
          expect(
            catalogSceneById(
              EquityCatalogService.resolveSceneFor(
                variety: choice,
                merchantTypeName: merchantType.name,
              ),
            ),
            isNotNull,
          );
        }
      }
    },
  );

  test('every provided template uses a supported unit and item type', () {
    for (final variety in catalogVarieties) {
      for (final item in catalogDefaultTemplatesFor(variety.name)) {
        expect(isKnownItemType(item.type), isTrue, reason: variety.name);
        expect(item.unit, isEmptyOrMatches(item.type));
        expect([
          'none',
          'monthly',
          'quarterly',
          'yearly',
        ], contains(item.renewCycle));
      }
    }
    expect(catalogDefaultTemplatesFor('其他'), isEmpty);
    expect(catalogDefaultTemplatesFor('数字资产账户'), isEmpty);
  });

  test(
    'Deepseek prepaid recommendations and scene ignore stale investing history',
    () async {
      final catalog = EquityCatalogService();
      final choices = await catalog.varietiesForMerchant(
        'Deepseek',
        '数字资产平台',
        recommendationsOnly: true,
      );
      expect(choices, containsAll(['储值预存卡', 'API 额度']));
      expect(choices, isNot(contains('数字资产账户')));
      expect(
        EquityCatalogService.resolveSceneFor(
          variety: '储值预存卡',
          merchantName: 'Deepseek',
          merchantTypeName: '其他',
          learnedSceneId: 'investing',
        ),
        'tools',
      );
      // An explicitly selected specialized variety keeps its own meaning.
      expect(
        EquityCatalogService.resolveSceneFor(
          variety: '数字资产账户',
          merchantName: 'Deepseek',
          merchantTypeName: 'AI 服务',
        ),
        'investing',
      );
    },
  );

  test(
    'merchant setup retains industry choices while asset forms use recommendations',
    () async {
      final catalog = EquityCatalogService();
      expect(
        await catalog.varietiesForMerchant('ChatGPT', 'AI 服务'),
        contains('软件授权'),
      );
      expect(
        await catalog.varietiesForMerchant(
          'ChatGPT',
          'AI 服务',
          recommendationsOnly: true,
        ),
        isNot(contains('软件授权')),
      );
    },
  );

  test(
    'configured multi-item relationships survive name recommendations',
    () async {
      final catalog = EquityCatalogService();
      await catalog.learnMerchantItemTemplates('ChatGPT', '会员卡', const [
        EquityItemTemplate(type: 'balance', name: '储值'),
        EquityItemTemplate(type: 'points', name: '积分'),
      ]);
      expect(
        await catalog.varietiesForMerchant('ChatGPT', '航空公司'),
        containsAll(['会员卡', '软件订阅', 'API 额度']),
      );
      final configured = (await catalog
          .merchantItemTemplates())['ChatGPT']!['会员卡']!;
      expect(configured.map((item) => item.type), ['balance', 'points']);
    },
  );

  test(
    'neutral item profiles keep their own expiry, owner and idempotent identity',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      Future<int> create() => service.createItemAsset(
        platformId: 1,
        name: '账号资料',
        subCategory: '账号与凭证',
        categoryId: 'tools',
        effectiveUntil: DateTime(2030),
        operationId: 'account-create',
      );
      final id = await create();
      expect(await create(), id);
      final detail = (await service.getAssetDetail(id))!;
      expect(detail.asset.assetType, AssetTypes.other);
      expect(detail.asset.userId, 'A');
      expect(detail.extension, isNull);
      expect(detail.transactions, isEmpty);
      final facts = AssetFactProjection(
        asset: detail.asset,
        items: detail.items,
      );
      expect(facts.currentByTypeAndUnit, isEmpty);
      expect(facts.effectiveUntil, DateTime(2030));
      expect(await db.getPointsExtension(id, userId: 'A'), isNull);
      expect(await db.getSubscriptionExtension(id, userId: 'A'), isNull);
    },
  );

  test(
    'a stale parent points type cannot rename a typed balance as points',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'Deepseek',
        subCategory: '数字资产账户',
        categoryId: 'investing',
        typedItems: true,
      );
      await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'API余额',
        unit: '元',
        current: 125,
      );
      final detail = (await service.getAssetDetail(id))!;
      final facts = AssetFactProjection(
        asset: detail.asset,
        items: detail.items,
      );
      expect(facts.varietyLabel, '数字资产账户');
      expect(facts.quantityTitle, '可用余额');
      expect(facts.currentByTypeAndUnit, {
        'balance': {'元': 125.0},
      });
    },
  );
}

Matcher isEmptyOrMatches(String type) => anyOf(isEmpty, itemTypeUnit(type));

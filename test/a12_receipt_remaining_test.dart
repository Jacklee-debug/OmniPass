// A1-2 补齐：update / delete / batch delete / item 增改删 / 批量导入 的幂等回执。

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/command_receipt_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  var owner = 'receipt-owner';

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
    owner = 'receipt-owner';
  });
  tearDown(() => db.close());

  Future<int> newAsset({String name = '卡'}) => service.createStoredValueAsset(
    platformId: 1,
    name: name,
    initialBalance: 100,
  );

  group('资产更新', () {
    test('同 operationId 重放返回原结果，不重复写入', () async {
      final id = await newAsset();
      final companion = AssetBaseCompanion(
        id: Value(id),
        name: const Value('改名后'),
      );

      final first = await service.updateAsset(companion, operationId: 'upd-1');
      final second = await service.updateAsset(companion, operationId: 'upd-1');

      expect(first, second);
      final stored = await db.getAssetById(id, userId: owner);
      expect(stored!.name, '改名后');
    });

    test('同 operationId 不同 payload 拒绝', () async {
      final id = await newAsset();
      await service.updateAsset(
        AssetBaseCompanion(id: Value(id), name: const Value('A')),
        operationId: 'upd-2',
      );

      await expectLater(
        service.updateAsset(
          AssetBaseCompanion(id: Value(id), name: const Value('B')),
          operationId: 'upd-2',
        ),
        throwsA(isA<CommandConflictException>()),
      );
      expect((await db.getAssetById(id, userId: owner))!.name, 'A');
    });

    test('不传 operationId 时行为不变', () async {
      final id = await newAsset();
      final rows = await service.updateAsset(
        AssetBaseCompanion(id: Value(id), name: const Value('无回执')),
      );
      expect(rows, 1);
      expect((await db.getAssetById(id, userId: owner))!.name, '无回执');
    });
  });

  group('资产删除', () {
    test('同 operationId 重放不报错也不复活', () async {
      final id = await newAsset();

      await service.deleteAsset(id, operationId: 'del-1');
      await service.deleteAsset(id, operationId: 'del-1');

      expect(await db.getAssetById(id, userId: owner), isNull);
    });

    test('同 operationId 指向另一个资产时拒绝', () async {
      final a = await newAsset(name: 'A');
      final b = await newAsset(name: 'B');
      await service.deleteAsset(a, operationId: 'del-2');

      await expectLater(
        service.deleteAsset(b, operationId: 'del-2'),
        throwsA(isA<CommandConflictException>()),
      );
      expect(await db.getAssetById(b, userId: owner), isNotNull);
    });
  });

  group('批量删除', () {
    test('同批不同顺序视为同一命令，可安全重放', () async {
      final a = await newAsset(name: 'A');
      final b = await newAsset(name: 'B');

      await service.batchDeleteAssets([a, b], operationId: 'batch-1');
      await service.batchDeleteAssets([b, a], operationId: 'batch-1');

      expect(await db.getAssetById(a, userId: owner), isNull);
      expect(await db.getAssetById(b, userId: owner), isNull);
    });

    test('同 operationId 不同批次拒绝', () async {
      final a = await newAsset(name: 'A');
      final b = await newAsset(name: 'B');
      await service.batchDeleteAssets([a], operationId: 'batch-2');

      await expectLater(
        service.batchDeleteAssets([b], operationId: 'batch-2'),
        throwsA(isA<CommandConflictException>()),
      );
      expect(await db.getAssetById(b, userId: owner), isNotNull);
    });
  });

  group('条目增改删', () {
    test('addItem 重放返回同一个条目 ID，不重复插入', () async {
      final assetId = await newAsset();

      final first = await service.addItem(
        assetId: assetId,
        itemType: 'times',
        name: '十次卡',
        baseline: 10,
        current: 10,
        operationId: 'item-add-1',
      );
      final second = await service.addItem(
        assetId: assetId,
        itemType: 'times',
        name: '十次卡',
        baseline: 10,
        current: 10,
        operationId: 'item-add-1',
      );

      expect(second, first);
      expect(await service.getItems(assetId), hasLength(1));
    });

    test('updateItem 重放不重复修改，异 payload 拒绝', () async {
      final assetId = await newAsset();
      final itemId = await service.addItem(
        assetId: assetId,
        itemType: 'times',
        name: '十次卡',
        baseline: 10,
        current: 10,
      );

      final patch = AssetItemsCompanion(
        id: Value(itemId),
        current: const Value(7),
      );
      await service.updateItem(itemId, patch, operationId: 'item-upd-1');
      await service.updateItem(itemId, patch, operationId: 'item-upd-1');
      expect((await service.getItem(itemId))!.current, 7);

      await expectLater(
        service.updateItem(
          itemId,
          AssetItemsCompanion(id: Value(itemId), current: const Value(3)),
          operationId: 'item-upd-1',
        ),
        throwsA(isA<CommandConflictException>()),
      );
      expect((await service.getItem(itemId))!.current, 7);
    });

    test('deleteItem 重放不报错', () async {
      final assetId = await newAsset();
      final itemId = await service.addItem(
        assetId: assetId,
        itemType: 'balance',
        name: '余额',
        unit: '元',
        current: 5,
      );

      await service.deleteItem(itemId, operationId: 'item-del-1');
      await service.deleteItem(itemId, operationId: 'item-del-1');

      expect(await service.getItem(itemId), isNull);
    });
  });

  group('批量导入（走自己的内容摘要幂等，不改用 command_receipt）', () {
    test('同一份 JSON 导入两次只落一次，第二次返回相同数量', () async {
      await newAsset(name: '源卡');
      final exported = await service.exportToJson();

      owner = 'import-owner';
      final first = await service.importFromJson(exported);
      final second = await service.importFromJson(exported);

      expect(second, first);
      expect(await db.getAllAssets(userId: owner), hasLength(first));
    });

    test('同一份 CSV 导入两次只落一次，第二次返回相同数量', () async {
      const csv = '名称,平台,分类,类型,余额,单位\n'
          '洗车卡,某洗车店,生活,stored_value,100,元';

      owner = 'import-owner-3';
      final first = await service.importFromCsv(csv);
      final second = await service.importFromCsv(csv);

      expect(first, 1);
      expect(second, first);
      expect(await db.getAllAssets(userId: owner), hasLength(1));
    });

    test('内容不同的 CSV 仍然正常导入（去重不能挡住新文件）', () async {
      const first = '名称,平台,分类,类型,余额,单位\n'
          '洗车卡,某洗车店,生活,stored_value,100,元';
      const second = '名称,平台,分类,类型,余额,单位\n'
          '美容卡,某美容店,生活,stored_value,200,元';

      owner = 'import-owner-4';
      await service.importFromCsv(first);
      final count = await service.importFromCsv(second);

      expect(count, 1);
      expect(await db.getAllAssets(userId: owner), hasLength(2));
    });
  });

  test('回执按账户隔离：另一个账户可用同一个 operationId', () async {
    final id = await newAsset();
    await service.deleteAsset(id, operationId: 'shared-op');

    owner = 'another-owner';
    final other = await newAsset(name: '别人的卡');
    await service.deleteAsset(other, operationId: 'shared-op');

    expect(await db.getAssetById(other, userId: owner), isNull);
  });

  test('回执结果可跨服务实例重放（持久化）', () async {
    final id = await newAsset();
    final companion = AssetBaseCompanion(
      id: Value(id),
      name: const Value('持久'),
    );
    await service.updateAsset(companion, operationId: 'persist-1');

    final secondService = AssetService(db, currentUserId: () async => owner);
    final replayed = await secondService.updateAsset(
      companion,
      operationId: 'persist-1',
    );

    expect(replayed, 1);
    final receipts = await db.customSelect(
      'SELECT COUNT(*) AS n FROM command_receipt WHERE operation_id = ?',
      variables: [Variable.withString('persist-1')],
    ).getSingle();
    expect(receipts.read<int>('n'), 1);
  });

  test('空 operationId 拒绝', () async {
    final id = await newAsset();
    await expectLater(
      service.deleteAsset(id, operationId: ''),
      throwsA(isA<ArgumentError>()),
    );
  });
}

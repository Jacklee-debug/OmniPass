// 契约 6.x（幂等回执）专项钉扎：ID 由调用方给一次、同 ID 同 payload 回放、
// 异 payload 拒绝、回执独立于业务行。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/command_receipt_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<List<CommandReceiptData>> receipts() => db.select(db.commandReceipt).get();

  test('6.1 / 6.4 operationId 由调用方传入，服务不自行生成', () async {
    const op = 'op-caller-supplied-1';
    await service.createStoredValueAsset(
      platformId: 1,
      name: '无回执卡',
      initialBalance: 100,
    );
    expect(await receipts(), isEmpty, reason: '不传 operationId 时不应凭空写回执');

    await service.createStoredValueAsset(
      platformId: 1,
      name: '带回执卡',
      initialBalance: 100,
      operationId: op,
    );
    final rows = await receipts();
    expect(rows, hasLength(1));
    expect(rows.single.operationId, op, reason: '必须原样使用调用方传来的 ID');
  });

  test('6.2 回执 ID 校验：空串与超长被拒（不依赖时钟/计数器）', () async {
    await expectLater(
      service.createStoredValueAsset(
        platformId: 1,
        name: '空ID',
        operationId: '',
      ),
      throwsArgumentError,
    );
    await expectLater(
      service.createStoredValueAsset(
        platformId: 1,
        name: '超长ID',
        operationId: 'x' * 129,
      ),
      throwsArgumentError,
    );
  });

  test('6.3 UI 保存按钮复用同一个 operationId（源码级断言）', () {
    final source =
        File('lib/features/asset/presentation/add_asset_page.dart')
            .readAsStringSync();
    expect(source.contains('_saveOperationId'), isTrue);
    expect(
      source.contains('_saveOperationId = const Uuid().v4()'),
      isTrue,
      reason: '成功后才换新 ID，重试必须沿用同一个',
    );
  });

  test('6.6 唯一性按 (user_id, operation_id) 复合：不同账户可复用同一 ID', () async {
    const op = 'shared-op';
    final other = AssetService(db, currentUserId: () async => 'B');
    await service.createStoredValueAsset(
      platformId: 1,
      name: 'A 的卡',
      operationId: op,
    );
    await other.createStoredValueAsset(
      platformId: 1,
      name: 'B 的卡',
      operationId: op,
    );
    final rows = await receipts();
    expect(rows.where((r) => r.operationId == op), hasLength(2));
    expect(rows.map((r) => r.userId).toSet(), {'A', 'B'});
  });

  test('6.8 同 ID 同 payload 回放原结果，不重复写业务', () async {
    const op = 'replay-op';
    final first = await service.createStoredValueAsset(
      platformId: 1,
      name: '幂等卡',
      initialBalance: 50,
      operationId: op,
    );
    final second = await service.createStoredValueAsset(
      platformId: 1,
      name: '幂等卡',
      initialBalance: 50,
      operationId: op,
    );
    expect(second, first, reason: '回放必须返回原资产 ID');
    final assets = await db.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '幂等卡'), hasLength(1));
    expect(await receipts(), hasLength(1));
  });

  test('6.5 / 6.7 同 ID 异 payload 拒绝，不覆盖旧结果', () async {
    const op = 'conflict-op';
    await service.createStoredValueAsset(
      platformId: 1,
      name: '原始名称',
      operationId: op,
    );
    final before = (await receipts()).single;
    await expectLater(
      service.createStoredValueAsset(
        platformId: 1,
        name: '改名后的名称',
        operationId: op,
      ),
      throwsA(isA<CommandConflictException>()),
    );
    final after = (await receipts()).single;
    expect(after.payloadHash, before.payloadHash, reason: '回执不得被覆盖');
    final assets = await db.getAllAssets(userId: 'A');
    expect(assets.where((a) => a.name == '改名后的名称'), isEmpty);
  });

  test('6.9 回执持久保存命令类型、payload_hash 与结果，且独立于业务行', () async {
    const op = 'durable-op';
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: '可删卡',
      operationId: op,
    );
    final row = (await receipts()).single;
    expect(row.commandType, isNotEmpty);
    expect(row.payloadHash, hasLength(64), reason: 'SHA-256 十六进制');
    expect(row.resultJson, contains('$assetId'));

    // 业务行删除后回执仍在（不随业务行级联）。
    await service.deleteAsset(assetId);
    expect(await receipts(), hasLength(1));
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

import 'support/temp_workspace.dart';

/// 迁移导出的枚举白名单必须覆盖实际写入路径用到的 tx_type。
/// 之前漏了 purchase / renewal，导致「记过花钱」的账号导不出迁移文件。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final txType in const ['purchase', 'renewal']) {
    test('导出包含 tx_type=$txType 的流水不会被白名单拦下', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final assetId = await service.createStoredValueAsset(
        platformId: 1,
        name: 'paid asset',
        initialBalance: 100,
      );
      await db
          .into(db.transactionLedger)
          .insert(
            TransactionLedgerCompanion.insert(
              assetId: assetId,
              txType: txType,
              txDirection: 'out',
              txAmount: 30,
              txUnit: const Value('元'),
              cashDirection: const Value('out'),
              paidAmountCents: const Value(3000),
              paidCurrency: const Value('USD'),
              paidBaseCents: const Value(21600),
              fxRateMicros: const Value(7200000),
            ),
          );

      final staging = await createTestDirectory('tx-type-export-');
      addTearDown(() async {
        if (await staging.exists()) await staging.delete(recursive: true);
      });

      final artifact = await service.exportToFile(stagingRoot: staging);
      expect(artifact.assetCount, 1);
      expect(artifact.byteCount, greaterThan(0));
    });
  }
}

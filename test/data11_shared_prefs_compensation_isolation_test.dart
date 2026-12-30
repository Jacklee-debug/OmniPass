import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

import 'support/delayed_flush_store.dart';

// DATA11 切片 2 行为 RED：A 空间商户目录写入失败触发补偿（prefs.reload 全局
// 清 cache + 恢复 before），不得抹掉 B 空间并发成功写入的目录数据。
//
// 用延迟落盘 store 复现真实平台的异步落盘窗口：B 空间 setString 已写 cache
// 但尚未落盘，A 空间补偿 reload() 清空 cache 从平台重读，B 的写入丢失。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;

  setUp(() async {
    await installDelayedStore();
    db = AppDatabase.test(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() => db.close());

  test(
    'DATA11 space A compensation must not erase space B successful catalog write',
    () async {
      final catalogA = EquityCatalogService(
        context: DatabaseContext(DatabaseSpaceId.generate()),
      );
      final catalogB = EquityCatalogService(
        context: DatabaseContext(DatabaseSpaceId.generate()),
      );

      // B 空间成功写入一个商户目录（cache 已更新，但 store 延迟落盘）。
      await catalogB.runMerchantCatalogWrite(db, (w) async {
        await w.save(1, 'B商户', {'储值卡': []}, knownMerchants: {1: 'B商户'});
      });

      // 注意：此时 B 的写入在 cache 里，store._data 里没有（延迟落盘）。
      // A 空间写另一个商户，事务内抛错触发补偿；补偿 reload() 清 cache 重读，
      // 会丢掉 B 未落盘的写入。
      await expectLater(
        catalogA.runMerchantCatalogWrite(db, (w) async {
          await w.save(2, 'A商户', {'储值卡': []}, knownMerchants: {2: 'A商户'});
          throw StateError('simulated A failure');
        }),
        throwsStateError,
      );

      // B 的目录必须保留。但若 A 的补偿 reload 抹掉了 B 的 cache 写入，
      // 这里读到的将是空目录。
      final bCatalog = await catalogB.merchantCatalogFor(
        1,
        'B商户',
        knownMerchants: {1: 'B商户'},
      );
      expect(
        bCatalog.templates.containsKey('储值卡'),
        isTrue,
        reason: 'A 空间补偿不得抹掉 B 空间已成功写入的商户目录',
      );
    },
  );
}

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/merchant_type_repair.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('系统商户类型按清单写回，并生成桌面同款对照表', () async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final dir = await Directory.systemTemp.createTemp('repair-report-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final airline = (await db.getAllPlatformCategories('u')).firstWhere(
      (c) => c.name == '航空公司',
    );
    final aiService = (await db.getAllPlatformCategories('u')).firstWhere(
      (c) => c.name == 'AI 服务',
    );
    // 老库错位：ChatGPT 被记成出行类
    await (db.update(db.merchants)
          ..where((m) => m.name.equals('ChatGPT')))
        .write(MerchantsCompanion(platformCategoryId: Value(airline.id)));

    final path = await MerchantTypeRepair.runOnce(db, reportDir: dir);
    expect(path, isNotNull);
    expect(await File(path!).exists(), isTrue);

    final chatgpt = await (db.select(
      db.merchants,
    )..where((m) => m.name.equals('ChatGPT'))).getSingle();
    expect(chatgpt.platformCategoryId, aiService.id);

    final csv = await File(path).readAsString();
    expect(csv, contains('商户,原商户类型,校正后商户类型,原地域,校正后地域,处理结果'));
    expect(csv, contains('ChatGPT,航空公司,AI 服务,未限定/通用,未限定/通用,已校正'));
    expect(csv, contains('一致'));

    // 只跑一次
    final second = await MerchantTypeRepair.runOnce(db, reportDir: dir);
    expect(second, isNull);
  });

  test('自建商户不在校正范围', () async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final dir = await Directory.systemTemp.createTemp('repair-report-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final airline = (await db.getAllPlatformCategories('u')).firstWhere(
      (c) => c.name == '航空公司',
    );
    final id = await db.insertMerchant(
      MerchantsCompanion.insert(
        name: '我自己的 ChatGPT 号',
        category: 'custom',
        userId: const Value('u'),
        platformCategoryId: Value(airline.id),
      ),
    );

    await MerchantTypeRepair.runOnce(db, reportDir: dir);
    final mine = await (db.select(
      db.merchants,
    )..where((m) => m.id.equals(id))).getSingle();
    expect(mine.platformCategoryId, airline.id, reason: '自建商户的类型不能被动');
  });
}

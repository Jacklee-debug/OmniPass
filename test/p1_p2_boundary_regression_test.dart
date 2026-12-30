// 补充边界审计（2026-10-27）6 项修复的回归测试。
// 只使用合成账户、内存库与临时目录，不接触真实用户数据。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/auth_secure_storage_backend.dart';
import 'support/temp_workspace.dart';

const _key = 'synthetic-boundary-key-repro-only';

/// 在 SQLite 真正发送 COMMIT 之前执行一次钩子。
///
/// 与「事务进入前」的伪钩子不同，这里拦截的是 native commit 边界：
/// 钩子里的会话失效必须在 COMMIT 发出前被准入检查发现并整体回滚。
class _NativeCommitHook extends QueryInterceptor {
  Future<void> Function()? beforeCommit;

  @override
  Future<void> commitTransaction(TransactionExecutor executor) async {
    final hook = beforeCommit;
    beforeCommit = null;
    await hook?.call();
    await executor.send();
  }
}

/// 造一个当前 schema 的合成加密库（空表也要建齐）。
Future<void> _createEncryptedAppDb(File file) async {
  final db = AppDatabase.test(
    NativeDatabase(
      file,
      setup: (raw) => DatabaseEncryptionService.applyKey(raw, _key),
    ),
  );
  try {
    await db.select(db.users).get(); // 触发 open + migrate
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
  });

  tearDown(() {
    SecureStorageService.resetBackendForTesting();
  });

  // ---------------------------------------------------------------
  // F1（2026-10-28 验收）：清空必须绑定真实会话租约 + COMMIT 准入
  // ---------------------------------------------------------------
  test('F1 会话代次变化后清空被拒绝', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final auth = AuthService(db);

    await db.into(db.assetBase).insert(
      AssetBaseCompanion.insert(
        userId: 'A',
        name: Value('保留'),
        platformId: 1,
        assetType: 'points',
        categoryId: Value('daily'),
      ),
    );

    final lease = SessionNotificationAction.captureBusinessLease();
    // 模拟普通登录 / 同账户重登 / 退出 —— 它们只推进会话代次
    SessionNotificationAction.invalidate();

    await expectLater(
      auth.clearUserDataIfCurrent(userId: 'A', sessionLease: lease),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect((await db.select(db.assetBase).get()).length, 1, reason: '不得清空');
  });

  test('F1 会话代次未变时清空正常执行', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final auth = AuthService(db);

    await db.into(db.assetBase).insert(
      AssetBaseCompanion.insert(
        userId: 'A',
        name: Value('保留'),
        platformId: 1,
        assetType: 'points',
        categoryId: Value('daily'),
      ),
    );

    final lease = SessionNotificationAction.captureBusinessLease();
    await auth.clearUserDataIfCurrent(userId: 'A', sessionLease: lease);

    expect(await db.select(db.assetBase).get(), isEmpty);
  });

  test('F1 原生 COMMIT 发送前会话失效使清空回滚', () async {
    final hook = _NativeCommitHook();
    final db = AppDatabase.test(NativeDatabase.memory().interceptWith(hook));
    addTearDown(db.close);
    final auth = AuthService(db);

    for (final name in ['A1', 'A2']) {
      await db.into(db.assetBase).insert(
        AssetBaseCompanion.insert(
          userId: 'A',
          name: Value(name),
          platformId: 1,
          assetType: 'points',
          categoryId: Value('daily'),
        ),
      );
    }

    final lease = SessionNotificationAction.captureBusinessLease();
    // 只在清空这次事务真正发送 COMMIT 之前推进会话代次。
    hook.beforeCommit = () async {
      SessionNotificationAction.invalidate();
    };

    await expectLater(
      auth.clearUserDataIfCurrent(userId: 'A', sessionLease: lease),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect(
      (await db.select(db.assetBase).get()).length,
      2,
      reason: 'COMMIT 前失效必须整体回滚',
    );
  });

  // ---------------------------------------------------------------
  // P1-2：committed 恢复必须先验证候选库，再删保留原库
  // ---------------------------------------------------------------
  test('P1-2 候选库损坏时保留 .restore-old 不删除', () async {
    final dir = await createTestDirectory('p1-2-restore-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final dbFile = File('${dir.path}/omnipass.db');

    // 1. 造一个带数据的原库
    final writer = sqlite.sqlite3.open(dbFile.path);
    DatabaseEncryptionService.applyKey(writer, _key);
    writer.execute('CREATE TABLE t(x TEXT);');
    writer.execute("INSERT INTO t VALUES('original-data');");
    writer.close();

    // 2. 原库改名到 .restore-old（等价于 install 之后）
    final saved = File('${dbFile.path}.restore-old');
    await dbFile.rename(saved.path);

    // 3. 安装一个「已提交但内容损坏」的候选
    await File(dbFile.path).writeAsString('NOT A SQLITE DATABASE');

    // 4. 写 committed 状态
    await File('${dbFile.path}.restore-state').writeAsString(
      jsonEncode({'version': 1, 'committed': true, 'originals': ['']}),
    );

    // 5. 启动路径应报错
    await expectLater(
      DatabaseEncryptionService.ensureEncryptedDatabase(dbFile, _key),
      throwsA(anything),
    );

    // 6. 关键断言：原库备份必须还在
    expect(
      await saved.exists(),
      isTrue,
      reason: '候选验证失败时不得删除 .restore-old',
    );
    expect(
      await File('${dbFile.path}.restore-state').exists(),
      isTrue,
      reason: '状态文件应保留，供人工恢复',
    );
  });

  // ---------------------------------------------------------------
  // P2-3：账户删除必须清理私有字典（三张表）
  // ---------------------------------------------------------------
  test('P2-3 清空账户删除私有行业/适配/商户，保留系统预设', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    // 系统预设（userId NULL）
    final presetCategoryId = await db.into(db.platformCategory).insert(
      PlatformCategoryCompanion.insert(name: '系统预设行业'),
    );
    // 账户 A 私有
    final privateCategoryId = await db.into(db.platformCategory).insert(
      PlatformCategoryCompanion.insert(name: 'A 私有行业', userId: const Value('A')),
    );
    await db.into(db.platformCategoryAssetType).insert(
      PlatformCategoryAssetTypeCompanion.insert(
        platformCategoryId: privateCategoryId,
        assetCategoryId: 'daily',
        userId: const Value('A'),
      ),
    );
    await db.into(db.merchants).insert(
      MerchantsCompanion.insert(
        name: 'A 私有商户',
        category: 'test',
        userId: const Value('A'),
      ),
    );

    await db.clearUserData('A');

    final categories = await db.select(db.platformCategory).get();
    final types = await db.select(db.platformCategoryAssetType).get();
    final merchants = await db.select(db.merchants).get();

    expect(
      categories.any((c) => c.userId == 'A'),
      isFalse,
      reason: '私有行业必须被删除',
    );
    expect(
      categories.any((c) => c.userId == null),
      isTrue,
      reason: '系统预设必须保留',
    );
    expect(types.any((t) => t.userId == 'A'), isFalse);
    expect(merchants.any((m) => m.userId == 'A'), isFalse);
    expect(
      categories.any((c) => c.id == presetCategoryId),
      isTrue,
      reason: '系统预设行 id 不变',
    );
  });

  // ---------------------------------------------------------------
  // F2（2026-10-28 验收）：0 字节 / 缺表候选必须在清理前拒绝
  // ---------------------------------------------------------------
  test('F2 0 字节候选取拒绝并保留原库', () async {
    final dir = await createTestDirectory('f2-empty-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final dbFile = File('${dir.path}/omnipass.db');
    await _createEncryptedAppDb(dbFile);
    final saved = File('${dbFile.path}.restore-old');
    await dbFile.rename(saved.path);

    await File(dbFile.path).writeAsBytes(const <int>[]);
    await File('${dbFile.path}.restore-state').writeAsString(
      jsonEncode({'version': 1, 'committed': true, 'originals': ['']}),
    );

    await expectLater(
      DatabaseEncryptionService.ensureEncryptedDatabase(dbFile, _key),
      throwsA(anything),
    );
    expect(await saved.exists(), isTrue, reason: '0 字节候选不得销毁原库');
    expect(
      await File('${dbFile.path}.restore-state').exists(),
      isTrue,
      reason: '状态应保留供人工恢复',
    );
  });

  test('F2 缺应用表的候选取拒绝并保留原库', () async {
    final dir = await createTestDirectory('f2-missing-table-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final dbFile = File('${dir.path}/omnipass.db');
    await _createEncryptedAppDb(dbFile);
    // 删掉一张应用表：SQLite 内部仍完整，quick_check 仍 ok
    final raw = sqlite.sqlite3.open(dbFile.path);
    DatabaseEncryptionService.applyKey(raw, _key);
    raw.execute('DROP TABLE users;');
    raw.close();

    // 先复制一份「破坏后的候选」，再把原库整体改名到 .restore-old
    final candidate = File('${dir.path}/candidate.db');
    await dbFile.copy(candidate.path);
    final saved = File('${dbFile.path}.restore-old');
    await dbFile.rename(saved.path);
    await candidate.rename(dbFile.path);
    await File('${dbFile.path}.restore-state').writeAsString(
      jsonEncode({'version': 1, 'committed': true, 'originals': ['']}),
    );

    await expectLater(
      DatabaseEncryptionService.ensureEncryptedDatabase(dbFile, _key),
      throwsA(anything),
    );
    expect(await saved.exists(), isTrue, reason: '缺表候选不得销毁原库');
  });

  // ---------------------------------------------------------------
  // F3（2026-10-28 验收）：商户创建也要校验行业归属
  // ---------------------------------------------------------------
  test('F3 创建商户引用他人私有行业被拒绝且零写入', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    final bCategory = await db.into(db.platformCategory).insert(
      PlatformCategoryCompanion.insert(
        name: 'B 私有行业',
        userId: const Value('B'),
      ),
    );

    final service = AssetService(db, currentUserId: () async => 'A');
    await expectLater(
      service.insertMerchant(
        MerchantsCompanion.insert(
          name: 'A 越权商户',
          category: 'test',
          platformCategoryId: Value(bCategory),
        ),
      ),
      throwsA(isA<StateError>()),
    );

    final merchants = await db.select(db.merchants).get();
    expect(
      merchants.any((m) => m.name == 'A 越权商户'),
      isFalse,
      reason: '非法行业引用必须零写入',
    );
  });


  test('P2-4 跨账户 platformId 创建被拒绝且零写入', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    // B 的私有商户
    final bMerchantId = await db.into(db.merchants).insert(
      MerchantsCompanion.insert(
        name: 'B 私有商户',
        category: 'test',
        userId: const Value('B'),
      ),
    );

    final service = AssetService(db, currentUserId: () async => 'A');
    await expectLater(
      service.createStoredValueAsset(
        platformId: bMerchantId,
        name: '越权资产',
      ),
      throwsA(isA<StateError>()),
    );

    final assets = await db.select(db.assetBase).get();
    expect(assets, isEmpty, reason: '非法引用必须零写入');
  });

  test('P2-4 本账户私有商户仍可正常引用', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);

    final aMerchantId = await db.into(db.merchants).insert(
      MerchantsCompanion.insert(
        name: 'A 私有商户',
        category: 'test',
        userId: const Value('A'),
      ),
    );

    final service = AssetService(db, currentUserId: () async => 'A');
    final id = await service.createStoredValueAsset(
      platformId: aMerchantId,
      name: '合法资产',
    );
    expect(id, greaterThan(0));
    expect((await db.select(db.assetBase).get()).length, 1);
  });

  // ---------------------------------------------------------------
  // P2-5：导出不得覆盖用户已有的同名 .part 文件
  // ---------------------------------------------------------------
  test('P2-5 导出不覆盖用户已有的 chosen.json.part', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'synthetic-A');
    await service.createPointsAsset(
      platformId: 1,
      name: '导出测试',
      initialPoints: 100,
    );

    final stage = await createTestDirectory('p2-5-stage-');
    addTearDown(() async {
      if (await stage.exists()) await stage.delete(recursive: true);
    });
    final destDir = await createTestDirectory('p2-5-dest-');
    addTearDown(() async {
      if (await destDir.exists()) await destDir.delete(recursive: true);
    });

    const userContent = 'UNRELATED-USER-DATA';
    final userPart = File('${destDir.path}/chosen.json.part');
    await userPart.writeAsString(userContent);

    final adapter = SettingsTransferAdapter(
      assetService: service,
      saveLocation: (_) async => '${destDir.path}/chosen.json',
      stagingRoot: () async => stage,
    );

    await adapter.exportToUserFile('omnipass_test.json');

    expect(await File('${destDir.path}/chosen.json').exists(), isTrue);
    expect(
      await userPart.readAsString(),
      userContent,
      reason: '用户自己的 .part 文件不得被覆盖或删除',
    );
  });

  // ---------------------------------------------------------------
  // P2-6：订阅金额必须是有限非负数
  // ---------------------------------------------------------------
  test('P2-6 Infinity 订阅费被拒绝且零写入', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');

    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '非法订阅',
        actualPrice: double.infinity,
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(await db.select(db.assetBase).get(), isEmpty);
  });

  test('P2-6 负数订阅费被拒绝', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');

    await expectLater(
      service.createSubscriptionAsset(
        platformId: 1,
        name: '非法订阅',
        renewPrice: -1,
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('P2-6 有限金额仍可正常创建', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');

    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: '合法订阅',
      actualPrice: 19.9,
    );
    expect(id, greaterThan(0));
  });
}

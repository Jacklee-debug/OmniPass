// Pro 判定唯一入口：开源构建恒全功能，商店构建按本地已购标记限制空间数。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/billing/pro_entitlement.dart';
import 'package:omnipass/core/billing/pro_store.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/auth/presentation/register_page.dart';
import 'package:omnipass/services/session_manager.dart';

import 'support/auth_secure_storage_backend.dart';


class _FakeStore implements ProStore {
  _FakeStore({this.outcome = ProPurchaseOutcome.purchased, this.restores = true});
  ProPurchaseOutcome outcome;
  bool restores;
  var purchases = 0;
  var restoresCalled = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<ProPurchaseOutcome> purchase() async {
    purchases++;
    return outcome;
  }

  @override
  Future<bool> restore() async {
    restoresCalled++;
    return restores;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProEntitlement 判定', () {
    test('开源构建：任何空间数都允许，永远全功能', () {
      final e = ProEntitlement(storeBuild: false);
      expect(e.isPro, isTrue);
      expect(e.canCreateSpace(0), isTrue);
      expect(e.canCreateSpace(99), isTrue);
    });

    test('商店构建未购买：只允许第 1 个空间', () {
      final e = ProEntitlement(storeBuild: true, purchased: false);
      expect(e.isPro, isFalse);
      expect(e.canCreateSpace(0), isTrue);
      expect(e.canCreateSpace(1), isFalse);
      expect(e.canCreateSpace(2), isFalse);
    });

    test('已购买后空间不限', () {
      final e = ProEntitlement(storeBuild: true, purchased: true);
      expect(e.isPro, isTrue);
      expect(e.canCreateSpace(10), isTrue);
    });

    test('购买标记落盘并可重新读回', () async {
      SharedPreferences.setMockInitialValues({});
      final seller = ProEntitlement(storeBuild: true);
      await seller.setPurchased(true);
      expect((await SharedPreferences.getInstance()).getBool(ProEntitlement.prefsKey), isTrue);

      final reloaded = ProEntitlement(storeBuild: true);
      await reloaded.load();
      expect(reloaded.isPro, isTrue);
    });

    test('开源构建不写购买标记（不污染自编译用户）', () async {
      SharedPreferences.setMockInitialValues({});
      final open = ProEntitlement(storeBuild: false);
      await open.setPurchased(true);
      expect((await SharedPreferences.getInstance()).getBool(ProEntitlement.prefsKey), isNull);
    });
  });

  group('注册页空间限制', () {
    late AppDatabase db;
    late SessionManager session;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      db = AppDatabase.test(NativeDatabase.memory());
      session = SessionManager(db);
    });

    tearDown(() async {
      await db.close();
      SecureStorageService.resetBackendForTesting();
    });

    Future<void> pumpRegister(WidgetTester tester, ProEntitlement entitlement) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sessionManagerProvider.overrideWithValue(session),
            proEntitlementProvider.overrideWithValue(entitlement),
          ],
          child: const MaterialApp(home: RegisterPage()),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> fillForm(WidgetTester tester, String name) async {
      // 字段顺序：用户名 / 邮箱 / 显示名称（可选）/ 密码 / 确认密码
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), name);
      await tester.enterText(fields.at(1), '$name@example.test');
      await tester.enterText(fields.at(3), 'secret123');
      await tester.enterText(fields.at(4), 'secret123');
      await tester.pumpAndSettle();
    }

    testWidgets('商店版已有 1 个空间时注册第 2 个被拦下', (tester) async {
      await session.authService.register(
        username: 'first-space',
        email: 'first@example.test',
        password: 'secret123',
      );
      await pumpRegister(tester, ProEntitlement(storeBuild: true));

      await fillForm(tester, 'second-space');
      final button = find.widgetWithText(ElevatedButton, '注册');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 800));
      });
      await tester.pumpAndSettle();

      expect(find.text('多账户库是 Pro 功能'), findsOneWidget);
      expect(await db.countUsers(), 1, reason: '被拦下时不得写入新账户');
    });

    testWidgets('开源构建在同样情况下照常注册', (tester) async {
      await session.authService.register(
        username: 'first-space',
        email: 'first@example.test',
        password: 'secret123',
      );
      await pumpRegister(tester, ProEntitlement(storeBuild: false));

      await fillForm(tester, 'second-space');
      final button = find.widgetWithText(ElevatedButton, '注册');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      });
      // 注册流程停在「保存恢复码」对话框上，页面还有加载动画，不能用 pumpAndSettle。
      await tester.pump(const Duration(milliseconds: 300));

      // 开源构建不拦：流程继续走到保存恢复码这一步。
      expect(find.text('多账户库是 Pro 功能'), findsNothing);
      expect(find.text('请保存你的恢复码'), findsOneWidget);
    });
  });

  group('购买与恢复（无真实商店，用注入的假通道）', () {
    test('没有通道时：返回 unavailable，不伪造购买成功', () async {
      SharedPreferences.setMockInitialValues({});
      final e = ProEntitlement(storeBuild: true);
      expect(e.canPurchase, isFalse);
      expect(await e.purchase(), ProPurchaseOutcome.unavailable);
      expect(e.isPro, isFalse);
    });

    test('商店确认购买成功后才落本地标记', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _FakeStore(outcome: ProPurchaseOutcome.purchased);
      final e = ProEntitlement(storeBuild: true, store: store);
      expect(e.canPurchase, isTrue);

      expect(await e.purchase(), ProPurchaseOutcome.purchased);
      expect(store.purchases, 1);
      expect(e.isPro, isTrue);
      expect((await SharedPreferences.getInstance())
          .getBool(ProEntitlement.prefsKey), isTrue);
    });

    test('用户取消：状态不变', () async {
      SharedPreferences.setMockInitialValues({});
      final e = ProEntitlement(
        storeBuild: true,
        store: _FakeStore(outcome: ProPurchaseOutcome.cancelled),
      );
      expect(await e.purchase(), ProPurchaseOutcome.cancelled);
      expect(e.isPro, isFalse);
    });

    test('恢复购买成功才解锁；失败不写标记', () async {
      SharedPreferences.setMockInitialValues({});
      final ok = ProEntitlement(storeBuild: true, store: _FakeStore(restores: true));
      expect(await ok.restorePurchase(), isTrue);
      expect(ok.isPro, isTrue);

      SharedPreferences.setMockInitialValues({});
      final none = ProEntitlement(storeBuild: true, store: _FakeStore(restores: false));
      expect(await none.restorePurchase(), isFalse);
      expect(none.isPro, isFalse);
    });

    test('非商店构建：即使注入可用通道也不发起购买', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _FakeStore();
      final e = ProEntitlement(storeBuild: false, store: store);
      expect(e.canPurchase, isFalse);
      expect(await e.purchase(), ProPurchaseOutcome.unavailable);
      expect(store.purchases, 0);
    });
  });
}

// 分类锁死的 UI 契约：设置里没有「场景」入口，类型清单只读，不能新建。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/features/settings/presentation/equity_catalog_manage.dart';
import 'package:omnipass/features/settings/presentation/merchant_category_page.dart';

void main() {
  testWidgets('权益类型页只读：42 项、无新增按钮', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EquityVarietyPage()));
    await tester.pumpAndSettle();

    expect(find.text('权益类型'), findsOneWidget);
    expect(find.textContaining('共 42 项'), findsOneWidget);
    // 通用 5 项
    expect(find.text('会员卡'), findsOneWidget);
    expect(find.text('储值预存卡'), findsOneWidget);
    // 没有新建入口
    expect(find.text('新增品种'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('商户类型页只读：54 项、无新增按钮', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: MerchantCategoryManagePage()),
    );
    await tester.pumpAndSettle();

    expect(find.text('商户类型'), findsOneWidget);
    expect(find.textContaining('共 54 项'), findsOneWidget);
    expect(find.text('航空公司'), findsOneWidget);
    expect(find.text('新增分类'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  test('路由里不再有场景页', () {
    final router = File('lib/app/router.dart').readAsStringSync();
    expect(router.contains('/equity-scenes'), isFalse);
    expect(router.contains('EquityScenePage'), isFalse);
  });

  test('服务层不再提供自建分类的写入口', () {
    final source =
        File('lib/services/equity_catalog_service.dart').readAsStringSync();
    for (final gone in [
      'Future<void> addScene(',
      'Future<void> addVariety(',
      'Future<void> removeCustomScene(',
      'Future<void> removeCustomVariety(',
    ]) {
      expect(source.contains(gone), isFalse, reason: '仍存在 $gone');
    }
  });
}

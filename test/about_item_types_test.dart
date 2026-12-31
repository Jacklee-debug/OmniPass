import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/item_types.dart';
import 'package:omnipass/features/settings/presentation/about_page.dart';

Future<void> _pumpAbout(WidgetTester tester, double width, double scale) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    MaterialApp(
      key: ValueKey('$width-$scale'),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: const AboutPage(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectOnScreen(WidgetTester tester, Finder finder) {
  final rect = tester.getRect(finder);
  final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
  final height = tester.view.physicalSize.height / tester.view.devicePixelRatio;
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(width));
  expect(rect.bottom, lessThanOrEqualTo(height));
}

void main() {
  testWidgets('速查卡片列出十类及关键字段', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpAbout(tester, 800, 1);
    final stepText =
        tester.widget<Text>(find.textContaining('3. 录条目：')).data ?? '';
    final scrollable = find.byType(Scrollable).first;
    final title = find.text('条目类型速查');
    await tester.scrollUntilVisible(title, 300, scrollable: scrollable);
    expect(tester.takeException(), isNull);
    final card = find.ancestor(of: title, matching: find.byType(Card)).first;
    final texts = tester
        .widgetList<Text>(
          find.descendant(of: card, matching: find.byType(Text)),
        )
        .map((text) => text.data ?? '')
        .toList();
    final rows = texts
        .where(
          (text) => kItemTypes.any((item) => text.startsWith('${item.label}：')),
        )
        .toList();
    expect(rows, hasLength(kItemTypes.length));
    for (final item in kItemTypes) {
      expect(
        rows.where((row) => row.startsWith('${item.label}：')),
        hasLength(1),
        reason: item.label,
      );
    }
    final checks = <String, List<String>>{
      '余额': ['初始储值', '当前余额', 'API 预付金额'],
      '次数': ['总次数', '剩余次数'],
      '时长': ['小时', '总时长', '剩余时长'],
      '张数': ['按张', '总张数', '剩余张数'],
      '积分': ['初始可空', '当前积分'],
      '里程': ['初始可空', '当前里程'],
      '服务权益': ['无数量', '服务期限', '续费'],
      '信用额度': ['总授信', '当前可用额度'],
      '欠款': ['原始欠款', '当前待还'],
      '使用额度': ['初始额度', '当前可用量', 'Credits/Token'],
    };
    for (final entry in checks.entries) {
      final row = rows.singleWhere((text) => text.startsWith('${entry.key}：'));
      for (final term in entry.value) {
        expect(row, contains(term), reason: entry.key);
      }
    }
    expect(stepText, '3. 录条目：先选条目类型，再按提示填写对应字段');
  });

  testWidgets('展开选型问答并滚动到回答时无溢出', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final (width, scale) in [
      (360.0, 1.0),
      (1200.0, 1.0),
      (360.0, 1.5),
      (1200.0, 1.5),
    ]) {
      await _pumpAbout(tester, width, scale);
      expect(tester.takeException(), isNull);
      final scrollable = find.byType(Scrollable).first;
      final question = find.text('条目类型怎么选？');
      await tester.scrollUntilVisible(question, 250, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      expect(question.hitTestable(), findsOneWidget);
      _expectOnScreen(tester, question);
      await tester.tap(question);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final answer = find.textContaining('例如，API 预付金额');
      expect(answer, findsOneWidget);
      await tester.scrollUntilVisible(answer, 200, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      _expectOnScreen(tester, answer);
      final answerText = tester.widget<Text>(answer).data ?? '';
      expect(answerText, contains('API 预付金额选“余额”'));
      expect(answerText, contains('Credits/Token 选“使用额度”'));
      expect(answerText, contains('服务期限和续费'));
      expect(answerText, contains('总授信与当前可用额度'));
      expect(answerText, contains('当前待还'));
    }
  });
}

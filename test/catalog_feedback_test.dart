import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/app_info.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/core/feedback/catalog_feedback.dart';
import 'package:omnipass/core/feedback/catalog_feedback_ui.dart';
import 'package:omnipass/features/settings/presentation/about_page.dart';

void main() {
  test('分类反馈只生成可核对的层级、版本和空白建议栏', () {
    final text = buildCatalogFeedbackText(
      layer: '权益类型',
      appVersion: kAppVersionWithBuild,
    );
    expect(text.split('\n'), [
      '分类建议（OmniPass）',
      '',
      '层级：权益类型',
      '清单版本：$catalogVersion',
      'App 版本：$kAppVersionWithBuild',
      '',
      '建议添加的分类及用途（请使用虚构示例）：',
      '',
    ]);
  });

  void checkGuidance() {
    expect(find.textContaining('内测邀请人'), findsNothing);
    expect(find.textContaining('SECURITY.md'), findsOneWidget);
    expect(find.textContaining('私下'), findsOneWidget);
    if (projectFeedbackEmail.isEmpty) {
      expect(find.textContaining('Jacklee-debug/OmniPass'), findsOneWidget);
      expect(find.textContaining('Issue'), findsOneWidget);
    } else {
      expect(find.textContaining(projectFeedbackEmail), findsOneWidget);
      expect(find.textContaining('Jacklee-debug/OmniPass'), findsNothing);
    }
  }

  for (final (layout, size, scale) in [
    ('手机大字', const Size(360, 800), 1.5),
    ('桌面', const Size(1200, 820), 1.0),
  ]) {
    Widget app(WidgetTester tester, Widget home) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      return MaterialApp(
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: home,
      );
    }

    testWidgets('$layout 分类建议只在点击时复制核对过的正文', (tester) async {
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        app(
          tester,
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    showCatalogFeedbackDialog(context, layer: '权益类型'),
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();
      expect(copied, isNull);
      checkGuidance();
      expect(find.textContaining('请勿补充真实商户名'), findsOneWidget);
      final preview = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data;
      expect(
        preview,
        buildCatalogFeedbackText(
          layer: '权益类型',
          appVersion: kAppVersionWithBuild,
        ),
      );
      await tester.tap(find.text('复制正文'));
      await tester.pumpAndSettle();
      expect(copied, preview);
      expect(find.textContaining('正文已复制'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$layout 关于页仅在显式配置邮箱时显示并允许复制地址', (tester) async {
      final copies = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        app(tester, AboutPage(embedded: size.width > 600)),
      );
      await tester.pumpAndSettle();
      final feedback = find.text('用户反馈', skipOffstage: false);
      await tester.scrollUntilVisible(
        feedback,
        320,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      checkGuidance();
      expect(copies, isEmpty);
      expect(find.textContaining('虚构'), findsWidgets);
      if (projectFeedbackEmail.isEmpty) {
        expect(find.byIcon(Icons.copy), findsNothing);
      } else {
        expect(find.text(projectFeedbackEmail), findsOneWidget);
        expect(find.byIcon(Icons.copy), findsOneWidget);
        await tester.ensureVisible(find.byIcon(Icons.copy));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.copy));
        await tester.pumpAndSettle();
        expect(copies, [projectFeedbackEmail]);
      }
      expect(tester.takeException(), isNull);
    });
  }
}

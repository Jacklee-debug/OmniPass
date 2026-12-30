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

  testWidgets('复制内容与预览一致，不自动带入商户和权益', (tester) async {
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
      MaterialApp(
        home: Builder(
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
    expect(
      find.textContaining(
        projectFeedbackEmail.isEmpty ? '内测邀请人' : projectFeedbackEmail,
      ),
      findsOneWidget,
    );
    final preview = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data;
    expect(
      preview,
      buildCatalogFeedbackText(layer: '权益类型', appVersion: kAppVersionWithBuild),
    );
    await tester.tap(find.text('复制正文'));
    await tester.pumpAndSettle();
    expect(copied, preview);
  });

  testWidgets('项目邮箱仅在显式配置时显示复制入口', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.pumpAndSettle();
    final feedback = find.text('用户反馈', skipOffstage: false);
    await tester.scrollUntilVisible(
      feedback,
      320,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    if (projectFeedbackEmail.isEmpty) {
      expect(find.textContaining('内测邀请人'), findsOneWidget);
      expect(find.byIcon(Icons.copy), findsNothing);
    } else {
      expect(find.text(projectFeedbackEmail), findsOneWidget);
      expect(find.byIcon(Icons.copy), findsOneWidget);
    }
  });
}

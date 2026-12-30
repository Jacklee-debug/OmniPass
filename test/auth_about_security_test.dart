import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/features/settings/presentation/about_page.dart';

void main() {
  testWidgets('privacy copy reflects local accounts and suspended pairing', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.scrollUntilVisible(find.text('隐私说明'), 300);
    await tester.ensureVisible(find.text('隐私说明'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无账号体系'), findsNothing);
    expect(find.textContaining('扫码解锁仅限局域网：端到端加密'), findsNothing);
    expect(find.textContaining('本机账户'), findsOneWidget);
    expect(find.textContaining('扫码配对和手机解锁已暂停'), findsOneWidget);
  });

  testWidgets(
    'recovery FAQ states the weaker legacy policy and local-only matching',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AboutPage()));
      await tester.scrollUntilVisible(find.text('恢复码丢了怎么办？'), 300);
      await tester.ensureVisible(find.text('恢复码丢了怎么办？'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复码丢了怎么办？'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已设置恢复码的账户必须提供正确恢复码'), findsOneWidget);
      expect(find.textContaining('未设置恢复码的老账户'), findsOneWidget);
      expect(find.textContaining('不会发送邮件验证码'), findsOneWidget);
      expect(find.textContaining('不能证明邮箱所有权'), findsOneWidget);
      expect(find.textContaining('唯一凭据'), findsNothing);
    },
  );

  testWidgets('device FAQ describes suspension, not available revocation', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.scrollUntilVisible(find.text('手机丢了，扫码解锁怎么办？'), 300);
    await tester.ensureVisible(find.text('手机丢了，扫码解锁怎么办？'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手机丢了，扫码解锁怎么办？'));
    await tester.pumpAndSettle();
    expect(find.textContaining('设备互信已暂停'), findsOneWidget);
    expect(find.textContaining('不会读取或使用历史托管凭据'), findsOneWidget);
    expect(find.textContaining('解绑该手机'), findsNothing);
  });
}

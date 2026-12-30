import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/app.dart';

void main() {
  testWidgets('OmniPass app smoke test', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    // Build our app with ProviderScope and trigger a frame.
    await tester.pumpWidget(
      const ProviderScope(
        child: OmniPassApp(),
      ),
    );

    // GoRouter runs the session-validation redirect asynchronously.
    await tester.pumpAndSettle();

    // Verify that the login page is displayed (initial route)
    expect(find.text('OmniPass'), findsOneWidget);
    expect(find.text('个人数字权益管理'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.text('注册新账号'), findsOneWidget);
    expect(find.text('忘记密码'), findsOneWidget);
  });
}

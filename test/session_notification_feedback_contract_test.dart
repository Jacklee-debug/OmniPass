import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/widgets/notification_feedback.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('notification feedback retries through its session-bound action',
      (tester) async {
    SharedPreferences.setMockInitialValues({'current_user_id': 'user-a'});
    var calls = 0;
    final action = await SessionNotificationAction.capture(
      operation: (_) async {
        calls++;
        return true;
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                showNotificationFeedback(
                  ScaffoldMessenger.of(context),
                  savedMessage: '已保存',
                  synced: false,
                  action: action,
                );
              });
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('重试提醒'));
      // Drain the real preferences reload used by the bound action.
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('提醒已更新'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    // hideCurrentSnackBar's animation continuation was created in runAsync;
    // drain that real-zone continuation before unmounting its messenger.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an obsolete feedback action cannot run after session change',
      (tester) async {
    SharedPreferences.setMockInitialValues({'current_user_id': 'user-a'});
    var calls = 0;
    final action = await SessionNotificationAction.capture(
      operation: (_) async {
        calls++;
        return true;
      },
    );
    SessionNotificationAction.invalidate();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                showNotificationFeedback(
                  ScaffoldMessenger.of(context),
                  savedMessage: '已保存',
                  synced: false,
                  action: action,
                );
              });
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('重试提醒'));
      // Drain the real preferences reload used by the bound action.
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();

    expect(calls, 0);
    expect(find.textContaining('会话已变更'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    // hideCurrentSnackBar's animation continuation was created in runAsync;
    // drain that real-zone continuation before unmounting its messenger.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

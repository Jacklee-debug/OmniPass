// 通知隐私：锁屏只显示标题，不显示权益名称与日期。
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omnipass/services/notification_service.dart';

void main() {
  test('到期提醒的锁屏可见性为 private（隐藏正文）', () {
    final details = NotificationService.androidDetailsForTest;
    expect(details.visibility, NotificationVisibility.private);
    expect(details.importance, Importance.high, reason: '提醒仍需能弹出');
  });
}

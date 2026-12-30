import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/reminder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// DATA11 S2a 行为 RED：ReminderService 与 BackupService 的数据库-scoped 设置
// 都是无命名空间全局 key，同进程第二个空间会串读到第一个空间的设置。
// GREEN 目标 = 加 DatabaseContext（默认 legacy），读写走 context.prefsKey()。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'DATA11 two spaces must not share reminder/backup preference keys',
    () async {
      // Same preferences backend (setMockInitialValues is process-global).
      // Two independent spaces, each with its own context.
      final contextA = DatabaseContext(DatabaseSpaceId.generate());
      final contextB = DatabaseContext(DatabaseSpaceId.generate());

      final reminderA = ReminderService(context: contextA);
      final reminderB = ReminderService(context: contextB);
      final backupA = BackupService(context: contextA);
      final backupB = BackupService(context: contextB);

      await reminderA.setEnabled(false);
      await reminderA.setReminderDays(7);
      await backupA.setAutoBackupEnabled(false);

      // B must observe its own defaults, not A's values (cross-space leak).
      expect(
        await reminderB.isEnabled(),
        isTrue,
        reason: '第二个空间不得串读到第一个空间的 expiry_reminder_enabled',
      );
      expect(
        await reminderB.getReminderDays(),
        30,
        reason: '第二个空间不得串读到第一个空间的 reminder_days',
      );
      expect(
        await backupB.isAutoBackupEnabled(),
        isTrue,
        reason: '第二个空间不得串读到第一个空间的 auto_backup_enabled',
      );
    },
  );
}

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/backup_service.dart';

void main() {
  group('BackupService 自动备份策略', () {
    test('从备份文件名解析时间', () {
      expect(
        BackupService.parseBackupTimestamp(
            '/data/omnipass_backups/omnipass_20261004_093015_123.db'),
        DateTime(2026, 10, 4, 9, 30, 15),
      );
      expect(
        BackupService.parseBackupTimestamp('/data/omnipass_before_restore_x.db'),
        isNull,
      );
    });

    test('无备份或超过 7 天触发自动备份', () {
      final now = DateTime(2026, 10, 4, 10);
      expect(
        BackupService.shouldAutoBackup(lastBackupAt: null, now: now),
        isTrue,
      );
      expect(
        BackupService.shouldAutoBackup(
          lastBackupAt: now.subtract(const Duration(days: 7)),
          now: now,
        ),
        isTrue,
      );
      expect(
        BackupService.shouldAutoBackup(
          lastBackupAt: now.subtract(const Duration(days: 6)),
          now: now,
        ),
        isFalse,
      );
    });
  });
}

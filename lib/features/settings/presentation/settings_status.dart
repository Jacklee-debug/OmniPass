import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../app/providers.dart';
import '../../../services/notification_service.dart';

/// 账户首页及二级页共享读取结果。目录 I/O 与提醒、身份互不等待。
typedef BackupStatus = ({
  bool enabled,
  bool failed,
  DateTime? last,
  String path,
});
final backupStatusProvider = FutureProvider.autoDispose<BackupStatus>((
  ref,
) async {
  final backup = ref.watch(backupServiceProvider);
  Future<BackupStatus> read() async => (
    enabled: await backup.isAutoBackupEnabled(),
    failed: await backup.hasAutoBackupFailure(),
    last: await backup.lastBackupTime(),
    path: await backup.getBackupDirPath(),
  );
  // 页面切换或服务失效时回收超时任务，不让旧读取更新新状态。
  final limit = Completer<BackupStatus>();
  final timer = Timer(
    const Duration(seconds: 8),
    () => limit.completeError(TimeoutException('备份状态读取超时')),
  );
  ref.onDispose(timer.cancel);
  try {
    return await Future.any([read(), limit.future]);
  } finally {
    timer.cancel();
  }
});

String backupLabel(BackupStatus status) {
  if (status.failed) return '自动备份失败';
  final last = status.last;
  if (last == null) return '暂无备份';
  final now = DateTime.now();
  final today =
      last.year == now.year && last.month == now.month && last.day == now.day;
  return DateFormat(
    today
        ? '今天 HH:mm'
        : last.year == now.year
        ? 'MM-dd HH:mm'
        : 'yyyy-MM-dd',
  ).format(last);
}

typedef ReminderStatus = ({bool enabled, int days, bool? permission});
final reminderStatusProvider = FutureProvider.autoDispose<ReminderStatus>((
  ref,
) async {
  final reminder = ref.watch(reminderServiceProvider);
  return (
    enabled: await reminder.isEnabled(),
    days: await reminder.getReminderDays(),
    permission: await NotificationService.areNotificationsAllowed(),
  );
});

String reminderLabel(ReminderStatus status) {
  if (!status.enabled) return '已关闭';
  return switch (status.permission) {
    true => '已开启',
    false => '未授权',
    null => '权限待确认',
  };
}

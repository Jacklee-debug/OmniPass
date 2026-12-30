import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import '../core/lifecycle/asset_lifecycle.dart';

import 'asset_service.dart';
import 'reminder_service.dart';
import 'database_context.dart';
import 'session_manager.dart' show SessionManager;
import 'session_notification_action.dart';

/// 一条到期提醒排程（纯数据，便于测试）。
class ReminderPlan {
  final int assetId;
  final String assetName;
  final DateTime expireAt;
  final DateTime fireAt;

  const ReminderPlan({
    required this.assetId,
    required this.assetName,
    required this.expireAt,
    required this.fireAt,
    required this.notificationId,
    this.autoRenew = false,
  });

  /// 通知唯一 id（顺序段位分配，无哈希冲突面）。
  final int notificationId;
  final bool autoRenew;
}

/// 轻量权益引用：排程输入，避免测试依赖 Drift 生成类型。
class ExpiringAssetRef {
  final int assetId;
  final String name;
  final DateTime? expireAt;
  final bool autoRenew;

  const ExpiringAssetRef({
    required this.assetId,
    required this.name,
    required this.expireAt,
    this.autoRenew = false,
  });
}

/// 到期提醒排程的纯计算部分（不触碰插件）。
///
/// 防遗忘多档规则：
/// 1. 提醒档位 = {用户主提前天数 days} ∪ [extraOffsets]（默认 7/3/1/0 天），
///    各档时点 = 到期日 - 档位天数，当天 09:00；已过的档位跳过（后续档位会来）；
/// 2. 逾期追催：到期未处理 → 到期后 [chaseDays] 天内每天 09:00 追催一次；
/// 3. 永久（无到期日）/ 已排过同一时点（[plannedFireAts]）→ 跳过；
/// 4. 单次最多排 [maxPlans] 条，未过期提醒优先，同组按时间排序。
List<ReminderPlan> buildReminderPlans({
  required List<ExpiringAssetRef> assets,
  required int days,
  required DateTime now,
  required Map<String, int> plannedFireAts,
  int maxPlans = 60,
  List<int> extraOffsets = const [7, 3, 1, 0],
  int chaseDays = 15,
}) {
  final offsets = <int>{days, ...extraOffsets};
  final plans = <ReminderPlan>[];
  final today = DateTime(now.year, now.month, now.day);

  void schedule(ExpiringAssetRef asset, DateTime expireDay, DateTime fireAt) {
    if (!fireAt.isAfter(now)) return;
    final key =
        '${asset.assetId}:${expireDay.millisecondsSinceEpoch}:${fireAt.millisecondsSinceEpoch}';
    if (plannedFireAts.containsKey(key)) return;
    plans.add(
      ReminderPlan(
        assetId: asset.assetId,
        assetName: asset.name,
        expireAt: asset.expireAt!,
        fireAt: fireAt,
        notificationId: 0, // 占位，排序后统一分配顺序段位
        autoRenew: asset.autoRenew,
      ),
    );
  }

  for (final asset in assets) {
    final expireAt = asset.expireAt;
    if (expireAt == null) continue;
    final expireDay = DateTime(expireAt.year, expireAt.month, expireAt.day);

    if (!expireDay.isAfter(today)) {
      // 到期当天：若今日 9 点未过，补催一次「今天到期」
      if (expireDay == today) {
        final today9 = DateTime(today.year, today.month, today.day, 9);
        final fire = today9.isAfter(now)
            ? today9
            : now.add(const Duration(minutes: 1));
        if (fire.day == today.day &&
            fire.month == today.month &&
            fire.year == today.year) {
          schedule(asset, expireDay, fire);
        }
      }
      // 逾期追催（自动续费不追催）：到期次日起每天 09:00，共 chaseDays 天
      if (asset.autoRenew) continue;
      for (var d = 1; d <= chaseDays; d++) {
        schedule(
          asset,
          expireDay,
          DateTime(expireDay.year, expireDay.month, expireDay.day + d, 9),
        );
      }
      continue;
    }
    if (asset.autoRenew) {
      // 自动续费：仅到期前 3 天提醒确认，不追催（续费动作由平台执行）
      schedule(
        asset,
        expireDay,
        DateTime(
              expireDay.year,
              expireDay.month,
              expireDay.day - 3,
              9,
            ).isAfter(now)
            ? DateTime(expireDay.year, expireDay.month, expireDay.day - 3, 9)
            : now.add(const Duration(minutes: 1)),
      );
    } else {
      for (final offset in offsets) {
        schedule(
          asset,
          expireDay,
          DateTime(
            expireDay.year,
            expireDay.month,
            expireDay.day,
            9,
          ).subtract(Duration(days: offset)),
        );
      }
    }
  }
  plans.sort((a, b) {
    final aOverdue = a.expireAt.isBefore(today);
    final bOverdue = b.expireAt.isBefore(today);
    if (aOverdue != bOverdue) return aOverdue ? 1 : -1;
    return a.fireAt.compareTo(b.fireAt);
  });
  final first = <ReminderPlan>[];
  final rest = <ReminderPlan>[];
  final seen = <int>{};
  for (final plan in plans) {
    (seen.add(plan.assetId) ? first : rest).add(plan);
  }
  final ordered = [...first, ...rest];
  final capped = ordered.take(maxPlans).toList();
  capped.sort((a, b) => a.fireAt.compareTo(b.fireAt));
  // 顺序段位 id：4 0000 段位（< 10000 条），全局唯一无冲突
  return [
    for (var i = 0; i < capped.length; i++)
      ReminderPlan(
        assetId: capped[i].assetId,
        assetName: capped[i].assetName,
        expireAt: capped[i].expireAt,
        fireAt: capped[i].fireAt,
        notificationId: 400000000 + i,
        autoRenew: capped[i].autoRenew,
      ),
  ];
}

enum NotificationSyncFailure {
  enqueueException,
  schedulePartial,
  staleBeforeCancel,
  staleAfterCancel,
  staleAfterPending,
  staleAfterClearPlanned,
  staleAfterEnabled,
  staleAfterPermission,
  noUser,
  staleBeforeCollect,
  staleDuringCollect,
  staleAfterCollect,
  homeAutoSyncFailed,
}

typedef _NotificationSyncResult = ({
  bool synced,
  List<ReminderPlan> retryPlans,
});

/// 本地通知封装：初始化、权限申请、到期提醒排程。
class NotificationService {
  static final uncoveredReminderCount = _coverageNotifier();
  static ValueNotifier<int> _coverageNotifier() {
    final notifier = ValueNotifier<int>(0);
    SessionNotificationAction.generationChanges.addListener(
      () => notifier.value = 0,
    );
    return notifier;
  }

  NotificationService._();

  static const _diagnosticLogLimit = 32 * 1024;
  static Future<void> _diagnosticWrites = Future.value();

  static Future<Directory> _diagnosticDirectory() async {
    final dir = await getApplicationDocumentsDirectory();
    return Directory(p.join(dir.path, 'omnipass_exports'));
  }

  static Future<File> _diagnosticLog() async {
    final dir = await _diagnosticDirectory();
    // The old log may contain native exception text. Only read the new format.
    return File(p.join(dir.path, 'notif-debug-v2.log'));
  }

  static Future<void> _discardLegacyDiagnosticLog() async {
    try {
      final dir = await _diagnosticDirectory();
      await File(p.join(dir.path, 'notif-debug.log')).delete();
    } catch (_) {
      // An absent or inaccessible legacy log must not affect startup.
    }
  }

  static String _diagnosticErrorCode(Object error) {
    if (error is MissingPluginException) return 'missing_plugin';
    if (error is! PlatformException) return 'unexpected_error';
    return switch (error.code) {
      'zonedSchedule_error' ||
      'exact_alarms_not_permitted' ||
      'invalid_icon' ||
      'invalid_sound' => error.code,
      _ => 'platform_error',
    };
  }

  /// Persist only fixed stages, allowlisted error codes and numeric counts.
  static Future<void> logSyncFailure(
    NotificationSyncFailure stage, {
    Object? error,
    int? scheduled,
    int? planned,
  }) => _diagnosticWrites = _diagnosticWrites.then((_) async {
    try {
      final file = await _diagnosticLog();
      await file.parent.create(recursive: true);
      final record = [
        DateTime.now().toIso8601String(),
        stage.name,
        if (error != null) 'code=${_diagnosticErrorCode(error)}',
        if (scheduled != null && planned != null)
          'scheduled=$scheduled/$planned',
      ].join(' ');
      final rotate =
          await file.exists() &&
          (await file.length()) + record.length + 1 > _diagnosticLogLimit;
      await file.writeAsString(
        '$record\n',
        mode: rotate ? FileMode.write : FileMode.append,
        flush: true,
      );
    } catch (_) {
      // 诊断日志本身失败不影响主流程
    }
  });

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static const AndroidNotificationDetails _androidDetails =
      AndroidNotificationDetails(
        'expiry_reminders',
        '到期提醒',
        channelDescription: '权益到期提醒通知',
        importance: Importance.high,
        priority: Priority.high,
        // 锁屏上只显示「到期提醒」标题，隐藏权益名称与日期：
        // 旁观者不该看到你持有什么卡；解锁后仍能看到完整内容。
        visibility: NotificationVisibility.private,
      );

  /// 仅供测试断言通知的隐私设置，不参与运行期逻辑。
  @visibleForTesting
  static AndroidNotificationDetails get androidDetailsForTest =>
      _androidDetails;

  static const NotificationDetails _details = NotificationDetails(
    android: _androidDetails,
    iOS: DarwinNotificationDetails(),
    macOS: DarwinNotificationDetails(),
  );

  /// 初始化插件（幂等）。不在此处请求权限，由调用方按需触发。
  static Future<void> init() async {
    try {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
          macOS: DarwinInitializationSettings(),
        ),
      );
    } catch (_) {
      // 通知为 best-effort：插件不可用（如测试环境）不阻断启动
    }
    unawaited(_discardLegacyDiagnosticLog());
  }

  /// 读最近 [limit] 条排程失败记录（诊断用；没有返回空列表）。
  /// 只给阶段与错误摘要，不含权益内容。
  static Future<List<String>> readRecentSyncFailures({int limit = 5}) async {
    if (limit <= 0) return const [];
    try {
      await _diagnosticWrites;
      final file = await _diagnosticLog();
      if (!await file.exists()) return const [];
      final lines = (await file.readAsString())
          .trim()
          .split('\n')
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.length <= limit) return lines;
      return lines.sublist(lines.length - limit);
    } on Object {
      return const [];
    }
  }

  /// 读最近一次排程失败原因（诊断用；没有返回 null）。
  static Future<String?> readLastSyncFailure() async {
    final lines = await readRecentSyncFailures(limit: 1);
    return lines.isEmpty ? null : lines.single;
  }

  /// 当前是否已获得系统通知权限（true/false）；无法查询返回 null。
  static Future<bool?> areNotificationsAllowed() async {
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) return await android.areNotificationsEnabled();
      final ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      if (ios != null) {
        return (await ios.checkPermissions())?.isEnabled ?? false;
      }
      final macos = _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      if (macos != null) {
        final options = await macos.checkPermissions();
        return options?.isEnabled ?? false;
      }
    } on Object {
      return null;
    }
    return null;
  }

  /// 申请通知权限（macOS 弹系统授权框；Android 13+ 弹运行时权限框）。
  ///
  /// 返回值：`true` 已授予、`false` 被拒绝、`null` 当前平台无需或无法查询。
  /// 调用方必须处理拒绝分支——B-4：原来 fire-and-forget，用户点了没有任何反馈。
  static Future<bool?> requestPermissions({
    bool Function()? requireCurrent,
  }) async {
    if (requireCurrent?.call() == false) return false;
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission();
    }
    if (requireCurrent?.call() == false) return false;
    final ios = _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    if (ios != null) {
      return await ios.requestPermissions(alert: true, sound: false);
    }
    final macos = _plugin
        .resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin
        >();
    if (macos != null) {
      return await macos.requestPermissions(alert: true, sound: false);
    }
    return null;
  }

  // 插件操作串行执行；失效的收集不占用此队列。
  static Future<void> _syncQueue = Future<void>.value();
  static int _generation = 0;
  static const _syncFailed = (synced: false, retryPlans: <ReminderPlan>[]);
  static const _syncSucceeded = (synced: true, retryPlans: <ReminderPlan>[]);

  /// 失效在途请求，并在已开始的插件写入结束后清空通知。
  /// 清空/验证失败返回 false；不会阻断会话本身的退出。
  static Future<bool> clearSession({
    bool Function()? requireCurrent,
    DatabaseContext? context,
  }) {
    // Mandatory transition cleanup drains even after another transition starts.
    // A retry only has a veto: an expired retry must not invalidate newer work.
    if (requireCurrent?.call() == false) return Future.value(false);
    final generation = ++_generation;
    bool current() =>
        requireCurrent == null ||
        (generation == _generation && requireCurrent());
    final next = _syncQueue.then((_) async {
      try {
        return await _clearQueue(requireCurrent: current, context: context);
      } catch (_) {
        return false;
      }
    });
    _syncQueue = next.then<void>((_) {});
    return next;
  }

  /// Retry authority is frozen at creation, not when a snackbar is tapped.
  static SessionNotificationAction captureCleanupAction({
    DatabaseContext? context,
  }) {
    final generation = SessionNotificationAction.commitEpoch.value;
    return SessionNotificationAction(
      userId: null,
      operation: () => clearSession(
        context: context,
        requireCurrent: () =>
            generation == SessionNotificationAction.commitEpoch.value,
      ),
    );
  }

  static Future<bool> _clearQueue({
    bool Function()? requireCurrent,
    DatabaseContext? context,
  }) async {
    if (requireCurrent?.call() == false) return false;
    await _plugin.cancelAll();
    if (requireCurrent?.call() == false) return false;
    final pending = await _plugin.pendingNotificationRequests();
    if (requireCurrent?.call() == false) return false;
    if (pending.isNotEmpty) {
      throw StateError('通知队列未清空，拒绝复用排程 ID');
    }
    await ReminderService(
      context: context,
    ).clearPlanned(requireCurrent: requireCurrent);
    return requireCurrent?.call() != false;
  }

  /// 全量重建排程。best-effort：失败或失效返回 false，不抛插件异常。
  static Future<bool> syncNow(
    Iterable<ExpiringAssetRef> assets, {
    Duration? retryDelay,
  }) {
    final generation = ++_generation;
    final snapshot = assets.toList();
    bool isCurrent() => generation == _generation;
    return _syncWithRetry(
      () => _enqueueSync(() => _syncNow(snapshot, isCurrent), isCurrent),
      isCurrent,
      retryDelay,
    );
  }

  static Future<bool> _syncWithRetry(
    Future<_NotificationSyncResult> Function() rebuild,
    bool Function() isCurrent,
    Duration? retryDelay,
  ) async {
    final first = await rebuild();
    if (first.synced || retryDelay == null || !isCurrent()) return first.synced;
    // Let the queue drain during the delay. A newer round or a revoked session
    // invalidates this one before it can reuse its plan IDs.
    await Future<void>.delayed(retryDelay);
    if (!isCurrent()) return false;
    final result = first.retryPlans.isEmpty
        ? await rebuild()
        : await _enqueueSync(
            () => _schedulePlans(first.retryPlans, isCurrent),
            isCurrent,
          );
    return result.synced;
  }

  static Future<_NotificationSyncResult> _enqueueSync(
    Future<_NotificationSyncResult> Function() operation,
    bool Function() isCurrent,
  ) {
    // Plugin writes from different rounds never interleave.
    final next = _syncQueue.then((_) async {
      try {
        if (!isCurrent()) return _syncFailed;
        return await operation();
      } catch (e) {
        unawaited(
          logSyncFailure(NotificationSyncFailure.enqueueException, error: e),
        );
        assert(() {
          // 只在 debug 打印：真机/桌面上定位「提醒更新失败」的原因。
          // ignore: avoid_print
          print('[notif] sync failed: ${_diagnosticErrorCode(e)}');
          return true;
        }());
        return _syncFailed;
      }
    });
    _syncQueue = next.then<void>((_) {});
    return next;
  }

  static Future<_NotificationSyncResult> _syncNow(
    Iterable<ExpiringAssetRef> assets,
    bool Function() isCurrent, {
    DatabaseContext? context,
  }) async {
    final reminder = ReminderService(context: context);
    void dbg(String m) {
      assert(() {
        // ignore: avoid_print
        print('[notif] $m');
        return true;
      }());
    }

    if (!isCurrent()) {
      dbg('stale before cancel');
      unawaited(logSyncFailure(NotificationSyncFailure.staleBeforeCancel));
      return _syncFailed;
    }
    await _plugin.cancelAll();
    if (!isCurrent()) {
      dbg('stale after cancel');
      unawaited(logSyncFailure(NotificationSyncFailure.staleAfterCancel));
      return _syncFailed;
    }
    if ((await _plugin.pendingNotificationRequests()).isNotEmpty) {
      throw StateError('通知队列未清空，拒绝复用排程 ID');
    }
    if (!isCurrent()) {
      dbg('stale after pending');
      unawaited(logSyncFailure(NotificationSyncFailure.staleAfterPending));
      return _syncFailed;
    }
    await reminder.clearPlanned(requireCurrent: isCurrent);
    if (!isCurrent()) {
      dbg('stale after clearPlanned');
      unawaited(logSyncFailure(NotificationSyncFailure.staleAfterClearPlanned));
      return _syncFailed;
    }
    final enabled = await reminder.isEnabled();
    dbg('enabled=$enabled');
    if (!isCurrent()) {
      dbg('stale after isEnabled');
      unawaited(logSyncFailure(NotificationSyncFailure.staleAfterEnabled));
      return _syncFailed;
    }
    if (!enabled || assets.isEmpty) return _syncSucceeded;
    final granted = await requestPermissions(requireCurrent: isCurrent);
    dbg('permission=$granted');
    if (!isCurrent()) {
      dbg('stale after permission');
      unawaited(logSyncFailure(NotificationSyncFailure.staleAfterPermission));
      return _syncFailed;
    }
    if (granted == false) return _syncFailed;
    final days = await reminder.getReminderDays();
    if (!isCurrent()) return _syncFailed;
    final now = DateTime.now();
    final input = assets.toList();
    final plans = buildReminderPlans(
      assets: input,
      days: days,
      now: now,
      plannedFireAts: const {},
    );
    dbg('plans=${plans.length}');
    final full = buildReminderPlans(
      assets: input,
      days: days,
      now: now,
      plannedFireAts: const {},
      maxPlans: 1000000,
    );
    final scheduled = plans.map((plan) => (plan.assetId, plan.fireAt)).toSet();
    final coverage = full
        .where((plan) => !scheduled.contains((plan.assetId, plan.fireAt)))
        .map((plan) => plan.assetId)
        .toSet()
        .length;
    uncoveredReminderCount.value = coverage;
    final result = await _schedulePlans(plans, isCurrent);
    return coverage > 0 ? _syncFailed : result;
  }

  static Future<_NotificationSyncResult> _schedulePlans(
    List<ReminderPlan> plans,
    bool Function() isCurrent,
  ) async {
    final failed = <ReminderPlan>[];
    Object? firstError;
    for (final plan in plans) {
      if (!isCurrent()) return _syncFailed;
      try {
        await _plugin.zonedSchedule(
          id: plan.notificationId,
          title: 'OmniPass 到期提醒',
          body: plan.autoRenew
              ? '「${plan.assetName}」将于 ${_formatDate(plan.expireAt)} 自动续费，请确认'
              : '「${plan.assetName}」将于 ${_formatDate(plan.expireAt)} 到期，请续费',
          scheduledDate: _toTZ(plan.fireAt),
          notificationDetails: _details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      } on Object catch (e) {
        // 单条失败不再拖垮整轮：记下首个错误，其余照排。
        failed.add(plan);
        firstError ??= e;
      }
    }
    if (!isCurrent()) return _syncFailed;
    if (firstError != null) {
      unawaited(
        logSyncFailure(
          NotificationSyncFailure.schedulePartial,
          error: firstError,
          scheduled: plans.length - failed.length,
          planned: plans.length,
        ),
      );
    }
    if (failed.isEmpty) return _syncSucceeded;
    if (failed.length == plans.length) return _syncFailed;
    return (synced: false, retryPlans: failed);
  }

  /// 绝对时刻调度：把本地墙钟算出的时点转成 UTC 瞬时，规避时区库本地区设置问题。
  static tz.TZDateTime _toTZ(DateTime localTime) =>
      tz.TZDateTime.from(localTime.toUtc(), tz.UTC);

  /// Capture one session-bound intent for the initial sync and every retry.
  static Future<SessionNotificationAction> captureActionFor(
    AssetService service, {
    Duration? firstRetryDelay,
  }) {
    var retryDelay = firstRetryDelay;
    return SessionNotificationAction.capture(
      operation: (userId) {
        if (userId == null) return Future.value(false);
        final delay = retryDelay;
        retryDelay = null;
        return syncFor(service, retryDelay: delay);
      },
    );
  }

  /// 从权益服务全量重排（入口统一放这里，调用方一行触发）。
  ///
  /// 除权益级到期提醒外，积分权益追加批次级过期提醒（先过期的批次先提醒）。
  /// 返回 false 表示通知未成功重建（包括会话/新轮次使请求失效）。
  static Future<bool> syncFor(
    AssetService service, {
    Duration? retryDelay,
    // A caller may only add a veto. Keep it through collection and every queued
    // plugin/preference write, not just before starting this async operation.
    bool Function()? requireCurrent,
  }) async {
    final generation = ++_generation;
    // Capture before the first await; preferences alone never authorize sync.
    final leaseCurrent = SessionManager.captureNotificationFence();
    final prefs = await SharedPreferences.getInstance();
    final userId = prefs.getString(SessionManager.activeCurrentUserIdKey);
    bool authoritativeCurrent() =>
        generation == _generation &&
        leaseCurrent(userId) &&
        prefs.getString(SessionManager.activeCurrentUserIdKey) == userId;
    bool isCurrent() {
      if (!authoritativeCurrent()) return false;
      if (requireCurrent?.call() == false) return false;
      // Extension callbacks may synchronously revoke/rebuild. Their true cannot
      // override the closed process lease, epoch or notification round.
      return authoritativeCurrent();
    }

    if (userId == null) {
      unawaited(logSyncFailure(NotificationSyncFailure.noUser));
      return false;
    }
    Future<_NotificationSyncResult> rebuild() async {
      if (!isCurrent()) {
        unawaited(logSyncFailure(NotificationSyncFailure.staleBeforeCollect));
        return _syncFailed;
      }
      final List<ExpiringAssetRef> refs;
      try {
        refs = await _collectRefs(service, isCurrent: isCurrent);
      } on ExpiredBusinessIntent {
        unawaited(logSyncFailure(NotificationSyncFailure.staleDuringCollect));
        return _syncFailed;
      } on Object {
        if (retryDelay == null) rethrow;
        return _syncFailed;
      }
      if (!isCurrent()) {
        unawaited(logSyncFailure(NotificationSyncFailure.staleAfterCollect));
        return _syncFailed;
      }
      return _enqueueSync(
        () => _syncNow(refs, isCurrent, context: service.databaseContext),
        isCurrent,
      );
    }

    return _syncWithRetry(rebuild, isCurrent, retryDelay);
  }

  /// 汇集全部到期引用（权益级/批次级/条目级）——纯逻辑，便于测试锁定。
  static Future<List<ExpiringAssetRef>> collectRefs(AssetService service) =>
      _collectRefs(service);

  static Future<List<ExpiringAssetRef>> _collectRefs(
    AssetService service, {
    bool Function()? isCurrent,
  }) async {
    bool stale() => isCurrent != null && !isCurrent();
    if (stale()) return [];
    final items = await service.getAllAssetsWithPlatform();
    if (stale()) return [];
    final refs = <ExpiringAssetRef>[];
    for (final item in items) {
      final facts = await service.getFactProjection(item.asset);
      final assetItems = facts.items;
      if (stale()) return [];
      if (!tracksExpiryDates(
        status: facts.asset.status,
        isDeleted: facts.asset.isDeleted,
      )) {
        continue;
      }
      // 已迁移权益以条目为事实源；父到期/旧批次只适配无条目的 legacy。
      if (assetItems.isEmpty && !facts.asset.itemsAuthoritative) {
        final subscription = item.asset.assetType == 'subscription'
            ? (await service.getAssetDetail(item.asset.id))?.extension
            : null;
        if (stale()) return [];
        refs.add(
          ExpiringAssetRef(
            assetId: item.asset.id,
            name: item.asset.name ?? '未命名权益',
            expireAt: facts.effectiveUntil,
            autoRenew: subscription?.autoRenew == true,
          ),
        );
        if (item.asset.assetType == 'points') {
          final batches = await service.getPointsBatchesForAsset(item.asset.id);
          if (stale()) return [];
          for (final batch in batches) {
            if (batch.status != 'active' || batch.expiresAt == null) continue;
            refs.add(
              ExpiringAssetRef(
                assetId: _batchNotificationId(batch.id),
                name:
                    '${item.asset.name ?? '未命名权益'}的 ${_trimAmount(batch.remainingAmount)} 积分批次',
                expireAt: batch.expiresAt,
              ),
            );
          }
        }
      }
      // 权益条目到期（v9）：会员期/保险/年审等条目级到期事项——核心防遗忘面
      for (final it in assetItems) {
        final baseName = item.asset.name ?? '未命名权益';
        final debt = it.itemType == 'debt';
        final owed =
            (debt && it.current > 0) ||
            (it.itemType == 'balance' && it.current < 0);
        // A debt has one payment deadline. Never also schedule expiry of
        // the same debt, or send a payment reminder after settlement.
        if (it.expiresAt != null && !debt && !owed) {
          refs.add(
            ExpiringAssetRef(
              assetId: _itemNotificationId(it.id, 0),
              name: '$baseName·${it.name}${it.autoRenew ? '（将自动续费）' : ''}',
              expireAt: it.expiresAt,
              autoRenew: it.autoRenew,
            ),
          );
        }
        // 周期属性（v10）：还款日/账单日按月滚动取下次
        if (it.dueDay != null && !debt && !owed) {
          refs.add(
            ExpiringAssetRef(
              assetId: _itemNotificationId(it.id, 1),
              name: '$baseName·${it.name} 还款日',
              expireAt: _nextMonthlyDay(it.dueDay!),
            ),
          );
        }
        if (it.billingDay != null) {
          refs.add(
            ExpiringAssetRef(
              assetId: _itemNotificationId(it.id, 2),
              name: '$baseName·${it.name} 账单日',
              expireAt: _nextMonthlyDay(it.billingDay!),
            ),
          );
        }
        // 欠款/负余额待缴（防停机）
        if (owed) {
          refs.add(
            ExpiringAssetRef(
              assetId: _itemNotificationId(it.id, 3),
              name:
                  '$baseName·${it.name} ${it.dueDay == null ? '待缴' : '还款日待缴'}',
              expireAt:
                  it.expiresAt ??
                  _nextMonthlyDay(it.dueDay ?? DateTime.now().day),
            ),
          );
        }
      }
    }
    return refs;
  }

  /// 批次通知 id 独立段位，避免与权益 id 撞号。
  static int _batchNotificationId(int batchId) => 2000000000 + batchId;

  /// 条目通知 id 独立段位（v9；slot 区分到期/还款日/账单日/待缴）。
  static int _itemNotificationId(int itemId, [int slot = 0]) =>
      3000000000 + itemId * 10 + slot;

  /// 月度周期日的下次发生（今天 N 日未过=今天，否则下月 N 日）。
  static DateTime _nextMonthlyDay(int day) {
    final now = DateTime.now();
    DateTime inMonth(int month) => DateTime(
      now.year,
      month,
      day.clamp(1, DateTime(now.year, month + 1, 0).day),
    );
    final thisMonth = inMonth(now.month);
    return thisMonth.isBefore(DateTime(now.year, now.month, now.day))
        ? inMonth(now.month + 1)
        : thisMonth;
  }

  static String _trimAmount(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';

  static String _formatDate(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
}

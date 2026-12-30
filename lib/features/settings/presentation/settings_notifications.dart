part of 'settings_center_page.dart';

class _ReminderSettings extends ConsumerStatefulWidget {
  const _ReminderSettings();
  @override
  ConsumerState<_ReminderSettings> createState() => _ReminderSettingsState();
}

class _ReminderSettingsState extends ConsumerState<_ReminderSettings> {
  bool _saving = false;
  bool _requesting = false;
  Future<void> _save({bool? enabled, int? days}) async {
    if (_saving) return;
    final service = ref.read(assetServiceProvider);
    final preferences = ref.read(reminderServiceProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _saving = true);
    try {
      final action = await NotificationService.captureActionFor(service);
      if (enabled != null) {
        await preferences.setEnabled(enabled);
      } else {
        await preferences.setReminderDays(days!);
      }
      if (container.exists(reminderStatusProvider)) {
        container.invalidate(reminderStatusProvider);
      }
      final synced = await attemptNotificationSync(action.run);
      if (!mounted) return;
      showNotificationFeedback(
        ScaffoldMessenger.of(context),
        savedMessage: enabled == null
            ? '提前提醒天数已保存'
            : enabled
            ? '到期提醒设置已开启'
            : '到期提醒设置已关闭',
        synced: synced,
        clearing: enabled == false,
        action: action,
      );
    } catch (_) {
      if (mounted) {
        ref.invalidate(reminderStatusProvider);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('提醒设置保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _request() async {
    if (_requesting) return;
    setState(() => _requesting = true);
    bool? granted;
    try {
      granted = await NotificationService.requestPermissions();
    } catch (_) {
      granted = null;
    }
    if (!mounted) return;
    setState(() => _requesting = false);
    ref.invalidate(reminderStatusProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          granted == true
              ? '通知权限已开启'
              : granted == false
              ? '未获得通知权限，请到系统设置里允许 OmniPass 发送通知'
              : '请在系统设置中确认 OmniPass 通知权限',
        ),
      ),
    );
  }

  Future<void> _diagnose() async {
    final recent = await NotificationService.readRecentSyncFailures();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('最近提醒失败记录'),
        content: SelectableText(
          recent.isEmpty ? '暂无提醒失败记录' : recent.join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(reminderStatusProvider);
    return status.when(
      skipLoadingOnRefresh: false,
      loading: () => const ListTile(title: Text('正在读取提醒设置…')),
      error: (_, _) => TextButton(
        onPressed: () => ref.invalidate(reminderStatusProvider),
        child: const Text('读取提醒设置失败，重试'),
      ),
      data: (s) => Column(
        children: [
          AccountGroup(
            heading: '本机权限',
            children: [
              ListTile(
                leading: const Icon(Icons.notifications_active_outlined),
                title: const Text('通知权限'),
                subtitle: s.permission == true
                    ? const Text('已开启')
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: _requesting ? null : _request,
                          child: Text(
                            s.permission == false ? '已被拒绝，去设置' : '确认通知权限',
                          ),
                        ),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          AccountGroup(
            heading: '当前数据库',
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.alarm_outlined),
                title: const Text('到期提醒'),
                subtitle: const Text('到期前多档提醒'),
                value: s.enabled,
                onChanged: _saving ? null : (v) => _save(enabled: v),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  children: [
                    const Text('提前提醒天数'),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IconButton(
                          tooltip: '减少提醒天数',
                          icon: const Icon(Icons.remove),
                          onPressed: !_saving && s.days > 7
                              ? () => _save(days: s.days - 1)
                              : null,
                        ),
                        Text('${s.days}天'),
                        IconButton(
                          tooltip: '增加提醒天数',
                          icon: const Icon(Icons.add),
                          onPressed: !_saving && s.days < 90
                              ? () => _save(days: s.days + 1)
                              : null,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('提醒诊断'),
                subtitle: const Text('查看最近提醒失败记录'),
                onTap: _diagnose,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/app.dart';
import '../../../app/providers.dart';
import '../../../app/theme.dart';
import '../../../core/constants/preferences_keys.dart';
import '../../../core/security/capture_guard.dart';
import '../../../core/security/recovery_code_service.dart';
import '../../../core/settings/display_prefs.dart';
import '../../../core/widgets/notification_feedback.dart';
import '../../../database/app_database.dart' show CommitAdmissionLease;
import '../../../services/asset_service.dart';
import '../../../services/backup_service.dart';
import '../../../services/notification_service.dart';
import '../../../services/preferences_writer.dart';
import '../../../services/session_notification_action.dart';
import '../../../services/session_manager.dart' show SessionManager;
import '../../asset/presentation/vault_gate.dart';
import '../../auth/presentation/profile_page.dart';
import '../../statistics/presentation/statistics_page.dart';
import '../transfer_file_adapter.dart';
import 'settings_status.dart';
import 'settings_ui_widgets.dart';

part 'settings_page_dialogs.dart';
part 'settings_notifications.dart';
part 'settings_privacy.dart';
part 'settings_display.dart';
part 'settings_data.dart';

enum SettingsSection {
  reminders('到期提醒'),
  backup('备份与迁移'),
  privacy('登录与隐私'),
  display('外观与统计');

  const SettingsSection(this.title);
  final String title;
}

/// 具体分组可嵌在桌面右栏，也可独立入栈。无参数的旧路由保留原有入口。
class SettingsCenterPage extends ConsumerStatefulWidget {
  const SettingsCenterPage({super.key, this.section, this.embedded = false});
  final SettingsSection? section;
  final bool embedded;
  @override
  ConsumerState<SettingsCenterPage> createState() => _SettingsCenterPageState();
}

class _SettingsCenterPageState extends ConsumerState<SettingsCenterPage>
    with WidgetsBindingObserver {
  bool _backupSaving = false;
  Future<void> _setAutoBackup(bool value) async {
    if (_backupSaving) return;
    final backup = ref.read(backupServiceProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _backupSaving = true);
    try {
      await backup.setAutoBackupEnabled(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('自动备份设置保存失败，请重试')));
      }
    } finally {
      if (container.exists(backupStatusProvider)) {
        container.invalidate(backupStatusProvider);
      }
      if (mounted) setState(() => _backupSaving = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !widget.embedded) {
      ref.invalidate(reminderStatusProvider);
      ref.invalidate(backupStatusProvider);
    }
  }

  Widget _section(SettingsSection section) => switch (section) {
    SettingsSection.reminders => const _ReminderSettings(),
    SettingsSection.display => const _DisplaySettings(),
    SettingsSection.backup => _dataSettings(),
    SettingsSection.privacy => _PrivacySettings(
      onRecovery: _showRecoveryCodeDialog,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final colors = Theme.of(context).colorScheme;
    Widget legacy(String title, IconData icon, Widget child) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ExpansionTile(
          title: Text(title),
          leading: Icon(icon),
          collapsedTextColor: colors.onSurface,
          textColor: colors.onSurface,
          children: [child],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(section?.title ?? '设置中心'),
        automaticallyImplyLeading: !widget.embedded,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: section != null
            ? _section(section)
            : Column(
                children: [
                  legacy(
                    '权益设置',
                    Icons.list_alt,
                    ListTile(
                      title: const Text('条目名称'),
                      subtitle: const Text('默认权益名称由商户和权益类型组成'),
                      onTap: () => context.push('/item-names'),
                    ),
                  ),
                  legacy(
                    '商户设置',
                    Icons.storefront_outlined,
                    ListTile(
                      title: const Text('商户管理'),
                      onTap: () => context.push('/platform-manage'),
                    ),
                  ),
                  legacy(
                    '界面设置',
                    Icons.light_mode_outlined,
                    _section(SettingsSection.display),
                  ),
                  legacy(
                    '通知设置',
                    Icons.notifications_outlined,
                    _section(SettingsSection.reminders),
                  ),
                  legacy(
                    '安全设置',
                    Icons.shield_outlined,
                    _section(SettingsSection.privacy),
                  ),
                  legacy(
                    '数据管理',
                    Icons.storage_outlined,
                    _section(SettingsSection.backup),
                  ),
                ],
              ),
      ),
    );
  }
}

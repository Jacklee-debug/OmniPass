import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../../core/widgets/monogram_avatar.dart';
import '../../../core/widgets/notification_feedback.dart';
import '../../../services/notification_service.dart';
import '../../auth/presentation/profile_page.dart';
import 'about_page.dart';
import 'catalog_reference_page.dart';
import 'item_names_manage.dart';
import 'merchant_manage_page.dart';
import 'settings_center_page.dart';
import 'settings_status.dart';
import 'settings_ui_widgets.dart';

enum _Destination {
  profile('个人资料', Icons.person_outline, '/profile'),
  merchant('商户与模板', Icons.storefront_outlined, '/platform-manage'),
  names('条目名称', Icons.sell_outlined, '/item-names'),
  catalog('分类清单', Icons.menu_book_outlined, '/catalog'),
  reminders(
    '到期提醒',
    Icons.notifications_none_outlined,
    null,
    SettingsSection.reminders,
  ),
  backup('备份与迁移', Icons.storage_outlined, null, SettingsSection.backup),
  privacy('登录与隐私', Icons.shield_outlined, null, SettingsSection.privacy),
  display('外观与统计', Icons.light_mode_outlined, null, SettingsSection.display),
  help('帮助与关于', Icons.help_outline, '/about');

  const _Destination(this.label, this.icon, this.path, [this.section]);
  final String label;
  final IconData icon;
  final String? path;
  final SettingsSection? section;

  Widget pane() => switch (this) {
    _Destination.profile => const ProfilePage(embedded: true),
    _Destination.merchant => const MerchantManagePage(embedded: true),
    _Destination.names => const ItemNamesManagePage(embedded: true),
    _Destination.catalog => const CatalogReferencePage(embedded: true),
    _Destination.help => const AboutPage(embedded: true),
    _ => SettingsCenterPage(
      key: ValueKey(this),
      section: section,
      embedded: true,
    ),
  };
}

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  _Destination _selected = _Destination.profile;
  bool _wide = false;
  bool _hasSelection = false;
  bool _routeOpen = false;

  Future<void> _pushDetail(_Destination dest) async {
    if (_routeOpen || !mounted) return;
    _routeOpen = true;
    try {
      await context.push(
        dest.path ?? '/settings-center?section=${dest.section!.name}',
      );
    } finally {
      _routeOpen = false;
      if (mounted) _hasSelection = _wide;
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
    if (state == AppLifecycleState.resumed && mounted) {
      ref.invalidate(reminderStatusProvider);
      ref.invalidate(backupStatusProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final identity = ref.watch(currentUserProvider);
    final reminder = ref.watch(reminderStatusProvider);
    final backup = ref.watch(backupStatusProvider);
    final theme = ref.watch(themeModeProvider);
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('账户'), automaticallyImplyLeading: false),
      body: LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 760 &&
              MediaQuery.textScalerOf(context).scale(16) <= 18;
          final gap = SizedBox(height: wide ? 7 : 14);
          // 从双栏转到单栏时，保留主动打开的详情。初始资料预览不自动跳转。
          if (_wide && !wide && _hasSelection && !_routeOpen) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  !_wide &&
                  _hasSelection &&
                  ModalRoute.of(context)?.isCurrent == true) {
                _pushDetail(_selected);
              }
            });
          }
          _wide = wide;
          void open(_Destination dest) {
            setState(() {
              _selected = dest;
              _hasSelection = true;
            });
            if (!wide) _pushDetail(dest);
          }

          Widget entry(
            _Destination destination, {
            String? status,
            bool warning = false,
          }) => AccountEntry(
            icon: destination.icon,
            title: destination.label,
            onTap: () => open(destination),
            compact: wide,
            selected: wide && _selected == destination,
            status: status,
            warning: warning,
          );
          final current = identity.asData?.value;
          final showProfile = wide && _selected == _Destination.profile;
          final menu = ListView(
            key: const PageStorageKey('account-navigation'),
            padding: EdgeInsets.all(wide ? 10 : 14),
            children: [
              AccountGroup(
                children: [
                  Material(
                    color: showProfile
                        ? colors.primary.withValues(alpha: 0.10)
                        : Colors.transparent,
                    child: InkWell(
                      onTap: identity.hasError
                          ? () => ref.invalidate(currentUserProvider)
                          : current != null
                          ? () => open(_Destination.profile)
                          : null,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: wide ? 9 : 14,
                        ),
                        child: Row(
                          children: [
                            MonogramAvatar(
                              tonal: true,
                              seed: current?.id ?? '',
                              label: current?.accountLabel ?? '…',
                              size: wide ? 40 : 46,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    current?.accountLabel ??
                                        (identity.hasError
                                            ? '资料读取失败'
                                            : identity.isLoading
                                            ? '正在读取…'
                                            : '未登录'),
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                      color: showProfile
                                          ? colors.primary
                                          : colors.onSurface,
                                    ),
                                  ),
                                  if (current != null || identity.hasError)
                                    Text(
                                      current == null
                                          ? '点此重试'
                                          : current.displayName
                                                    ?.trim()
                                                    .isNotEmpty ==
                                                true
                                          ? '@${current.username} · 本机账户'
                                          : '本机账户',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (current != null &&
                                !wide &&
                                box.maxWidth >= 350 &&
                                MediaQuery.textScalerOf(context).scale(16) <=
                                    18)
                              Text(
                                '个人资料',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            if (current != null || identity.hasError)
                              const Icon(Icons.chevron_right, size: 20),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              gap,
              AccountGroup(
                heading: '权益管理',
                children: [
                  entry(_Destination.merchant),
                  entry(_Destination.names),
                  entry(_Destination.catalog, status: '只读'),
                ],
              ),
              gap,
              AccountGroup(
                heading: '设置',
                children: [
                  entry(
                    _Destination.reminders,
                    status: reminder.when(
                      skipLoadingOnRefresh: false,
                      data: reminderLabel,
                      error: (_, _) => '读取失败',
                      loading: () => '读取中',
                    ),
                    warning:
                        reminder.hasError ||
                        reminder.asData?.value.permission == false &&
                            reminder.asData?.value.enabled == true,
                  ),
                  entry(
                    _Destination.backup,
                    status: backup.when(
                      skipLoadingOnRefresh: false,
                      data: backupLabel,
                      error: (_, _) => '读取失败',
                      loading: () => '读取中',
                    ),
                    warning:
                        backup.hasError || backup.asData?.value.failed == true,
                  ),
                  entry(_Destination.privacy),
                  entry(
                    _Destination.display,
                    status: wide
                        ? null
                        : switch (theme) {
                            ThemeMode.light => '浅色',
                            ThemeMode.dark => '深色',
                            ThemeMode.system => '跟随系统',
                          },
                  ),
                ],
              ),
              gap,
              AccountGroup(children: [entry(_Destination.help)]),
              gap,
              if (current != null || identity.hasError)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onSurfaceVariant,
                    minimumSize: Size(0, wide ? 36 : 48),
                    tapTargetSize: wide
                        ? MaterialTapTargetSize.shrinkWrap
                        : null,
                  ),
                  icon: const Icon(Icons.logout, size: 18),
                  label: const Text('退出登录'),
                  onPressed: _logout,
                ),
            ],
          );
          if (!wide) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 580),
                child: menu,
              ),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1060),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: (box.maxWidth * .32).clamp(266, 314).toDouble(),
                    child: menu,
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(2, 8, 12, 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: _selected.pane(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _logout() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('确定要退出登录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      final session = ref.read(sessionManagerProvider);
      final messenger = ScaffoldMessenger.of(context);
      final router = GoRouter.of(context);
      final logout = session.logout();
      final cleanup = NotificationService.captureCleanupAction(
        context: ref.read(activeDatabaseContextProvider),
      );
      var cleared = false;
      try {
        cleared = await logout;
      } on StateError {
        if (mounted) {
          messenger.showSnackBar(
            const SnackBar(content: Text('无法撤销设备免密登录，请检查本机存储')),
          );
        }
      }
      if (!await cleanup.isCurrent() || !mounted) return;
      ref.read(authStateProvider.notifier).setAuthenticated(false);
      router.go('/login');
      if (!cleared) {
        showNotificationFeedback(
          messenger,
          savedMessage: '已退出登录',
          synced: false,
          clearing: true,
          action: cleanup,
        );
      }
    }
  }
}

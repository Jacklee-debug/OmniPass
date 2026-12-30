part of 'settings_center_page.dart';

class _PrivacySettings extends ConsumerStatefulWidget {
  const _PrivacySettings({required this.onRecovery});
  final VoidCallback onRecovery;
  @override
  ConsumerState<_PrivacySettings> createState() => _PrivacySettingsState();
}

class _PrivacySettingsState extends ConsumerState<_PrivacySettings> {
  bool? _capture, _password;
  bool _canCapture = false;
  bool _captureSaving = false, _passwordSaving = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final supported = await CaptureGuard.canEnable();
    final block = await CaptureGuard.isEnabled();
    if (!mounted) return;
    setState(() {
      _canCapture = supported;
      _capture = block;
    });
    try {
      final enabled = await SessionManager.readPasswordOnLaunch();
      if (mounted) setState(() => _password = enabled);
    } catch (_) {
      if (mounted) setState(() => _password = null);
    }
  }

  Future<void> _savePassword(bool value) async {
    if (_passwordSaving) return;
    setState(() => _passwordSaving = true);
    try {
      await ref.read(sessionManagerProvider).setRequirePasswordOnLaunch(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法保存启动密码设置，请检查本机存储')));
      }
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _passwordSaving = false);
    }
  }

  Future<void> _saveCapture(bool value) async {
    if (_captureSaving) return;
    setState(() => _captureSaving = true);
    try {
      await CaptureGuard.setEnabled(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('截屏保护设置未能完成，请检查开关状态并重试')));
      }
    } finally {
      final enabled = await CaptureGuard.isEnabled();
      if (mounted) {
        setState(() {
          _capture = enabled;
          _captureSaving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      AccountGroup(
        heading: '当前 OmniPass 账户',
        children: [
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('修改登录密码'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showPasswordEditor(context),
          ),
          ListTile(
            leading: const Icon(Icons.vpn_key_outlined),
            title: const Text('恢复码'),
            subtitle: const Text('找回本机登录密码，不能用于解密备份'),
            trailing: const Icon(Icons.chevron_right),
            onTap: widget.onRecovery,
          ),
        ],
      ),
      const SizedBox(height: 12),
      AccountGroup(
        heading: '本机保护',
        children: [
          if (_password == null)
            TextButton(onPressed: _load, child: const Text('重新读取启动密码设置'))
          else
            SwitchListTile(
              secondary: const Icon(Icons.password_outlined),
              title: const Text('冷启动时要求密码'),
              subtitle: const Text('应用完全退出后重新打开时生效'),
              value: _password!,
              onChanged: _passwordSaving ? null : _savePassword,
            ),
          SwitchListTile(
            secondary: const Icon(Icons.screenshot_monitor),
            title: const Text('禁止截屏与后台预览'),
            subtitle: Text(
              !_canCapture
                  ? '当前系统不支持此保护，截屏和录屏可能显示应用内容。'
                  : CaptureGuard.isBestEffortOnly
                  ? '可限制部分录屏与屏幕共享，系统截图仍可能成功。'
                  : '通过 Android 系统保护截图、录屏与后台预览。需要截图时请先关闭。',
            ),
            value: _capture ?? false,
            onChanged: !_canCapture || _captureSaving || _capture == null
                ? null
                : _saveCapture,
          ),
        ],
      ),
      const SizedBox(height: 12),
      AccountGroup(
        heading: '商户凭据',
        children: [
          ListTile(
            leading: const Icon(Icons.credit_card),
            title: const Text('查看商户密码时验证'),
            subtitle: const Text('默认跟随设备锁屏，可选每次查看都要密码'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showVaultSettingsDialog(context, ref),
          ),
        ],
      ),
    ],
  );
}

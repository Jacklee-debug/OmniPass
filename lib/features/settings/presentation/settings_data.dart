part of 'settings_center_page.dart';

enum _BackupTask {
  create('创建备份'),
  restore('恢复备份'),
  list('查看备份');

  const _BackupTask(this.label);
  final String label;
}

extension _SettingsData on _SettingsCenterPageState {
  Widget _dataSettings() {
    final legacy = widget.section == null;
    final colors = Theme.of(context).colorScheme;
    final clear = ListTile(
      leading: Icon(Icons.delete_forever_outlined, color: colors.error),
      title: Text('清空当前账户的业务数据', style: TextStyle(color: colors.error)),
      subtitle: const Text('移除权益、流水、商户凭据、自定义商户、分类和标签，保留账户本身。'),
      onTap: () => _showClearDataDialog(context),
    );
    if (legacy) {
      return Column(
        children: [
          ListTile(
            title: const Text('数据导出'),
            subtitle: const Text('当前账户 · 明文 JSON 或 CSV 摘要'),
            onTap: () => _showExportDialog(context),
          ),
          ListTile(
            title: const Text('导入数据'),
            subtitle: const Text('当前账户 · JSON 迁移'),
            onTap: () => _showImportDialog(context),
          ),
          ListTile(
            title: const Text('数据备份'),
            subtitle: const Text('备份与恢复本机所有账户'),
            onTap: () => _showBackupDialog(context),
          ),
          ListTile(
            title: const Text('自动备份与位置'),
            onTap: () => context.push('/settings-center?section=backup'),
          ),
          clear,
        ],
      );
    }
    final status = ref.watch(backupStatusProvider);
    final backup = status.asData?.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AccountGroup(
          children: [
            status.when(
              skipLoadingOnRefresh: false,
              loading: () => const ListTile(title: Text('正在核对备份…')),
              error: (_, _) => ListTile(
                title: const Text('备份状态读取失败'),
                subtitle: const Text('检查备份位置后点此重试'),
                onTap: () => ref.invalidate(backupStatusProvider),
              ),
              data: (value) => ListTile(
                leading: Icon(
                  value.failed
                      ? Icons.warning_amber_outlined
                      : value.last == null
                      ? Icons.info_outline
                      : Icons.check_circle_outline,
                ),
                title: Text(
                  value.failed
                      ? '自动备份失败，请检查位置'
                      : value.last == null
                      ? '暂无可恢复备份'
                      : '最近可恢复备份　${backupLabel(value)}',
                ),
                subtitle: const Text('本机加密保存，恢复需要原设备密钥。'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        AccountGroup(
          heading: '本机数据库 · 所有账户',
          children: [
            ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: const Text('立即备份'),
              subtitle: const Text('保存整库，不含另存的偏好与名称建议'),
              onTap: () => _runBackup(_BackupTask.create),
            ),
            if (backup != null)
              SwitchListTile(
                secondary: const Icon(Icons.schedule),
                title: const Text('自动备份'),
                subtitle: const Text('进入首页时检查，无可恢复备份或距上次满 7 天时尝试'),
                value: backup.enabled,
                onChanged: _backupSaving ? null : _setAutoBackup,
              ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('备份位置'),
              subtitle: Text(backup?.path ?? '位置待确认'),
              onTap: () => _showBackupDirDialog(context),
            ),
            ListTile(
              leading: const Icon(Icons.list_alt),
              title: const Text('查看备份'),
              onTap: () => _runBackup(_BackupTask.list),
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('恢复本机备份'),
              subtitle: const Text('覆盖库中所有账户，恢复后重新登录'),
              onTap: () => _runBackup(_BackupTask.restore),
            ),
          ],
        ),
        const SizedBox(height: 16),
        AccountGroup(
          heading: '换机与导出 · 当前账户',
          children: [
            ListTile(
              leading: const Icon(Icons.upload_outlined),
              title: const Text('导出权益迁移文件'),
              subtitle: const Text('明文 JSON，含历史流水及删除记录，不含登录凭据'),
              onTap: _exportTransferFile,
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('导入权益迁移文件'),
              subtitle: const Text('将 JSON 数据导入当前账户'),
              onTap: () => _showImportDialog(context),
            ),
            ListTile(
              leading: const Icon(Icons.table_view_outlined),
              title: const Text('导出 CSV 摘要'),
              subtitle: const Text('明文，省略条目和流水，无法导回'),
              onTap: () => _showExportDialog(context, csvOnly: true),
            ),
          ],
        ),
        const SizedBox(height: 16),
        AccountGroup(heading: '不可撤销的操作', children: [clear]),
      ],
    );
  }
}

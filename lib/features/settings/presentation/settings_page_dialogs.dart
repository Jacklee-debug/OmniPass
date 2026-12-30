part of 'settings_center_page.dart';

enum _TransferExportMode { complete, cleanLegacy }

/// 设置页弹窗交互：导出/备份/恢复/导入/清空/帮助/反馈。
extension _SettingsCenterDialogs on _SettingsCenterPageState {
  void _showExportDialog(BuildContext context, {bool csvOnly = false}) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(csvOnly ? '导出 CSV 摘要' : '数据导出'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!csvOnly)
              ListTile(
                leading: const Icon(Icons.save_alt),
                title: const Text('导出权益迁移文件'),
                subtitle: const Text('当前账号完整权益（明文迁移，兼容旧版 JSON）'),
                onTap: () {
                  Navigator.pop(ctx);
                  _exportTransferFile();
                },
              ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('导出 CSV 文件'),
              subtitle: const Text('有损摘要：不含条目、标签、流水与完整分类'),
              onTap: () {
                Navigator.pop(ctx);
                _exportToFile();
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('复制 CSV 摘要到剪贴板'),
              subtitle: const Text('明文、有损'),
              onTap: () {
                Navigator.pop(ctx);
                _copyExportToClipboard();
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportToFile() async {
    final adapter = ref.read(settingsTransferAdapterProvider);
    try {
      final lease = await adapter.assetService.captureTransferLease();
      final ts = DateTime.now()
          .toIso8601String()
          .substring(0, 16)
          .replaceAll(':', '-');
      final path = await adapter.exportCsvToUserFile(
        'omnipass_$ts.csv',
        transferLease: lease,
      );
      if (path == null) return; // 用户取消
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Platform.isAndroid ? '已导出到所选位置' : '已导出到 $path'),
          backgroundColor: Colors.green,
        ),
      );
    } on ExpiredBusinessIntent {
      _showTransferError('会话已变更，请重新操作');
    } on FileSystemException {
      _showTransferError('无法写入所选位置');
    } catch (e) {
      _showTransferError('导出失败: $e');
    }
  }

  Future<void> _copyExportToClipboard() async {
    try {
      final assetService = ref.read(assetServiceProvider);
      final lease = await assetService.captureTransferLease();
      final data = await assetService.exportToCsv();
      await assetService.validateTransferLease(lease);
      if (!mounted) return;
      assetService.assertTransferLeaseCurrent(lease);
      await Clipboard.setData(ClipboardData(text: data));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('CSV 已复制到剪贴板，用完请手动清理'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导出失败: $e'), backgroundColor: AppTheme.error),
        );
      }
    }
  }

  Future<void> _exportTransferFile() async {
    try {
      final adapter = ref.read(settingsTransferAdapterProvider);
      // Capture before either modal; neither confirmation nor file selection
      // can authorize a later account's data.
      final lease = await adapter.assetService.captureTransferLease();
      if (!mounted) return;
      final mode = await _confirmPlaintextExport();
      if (mode == null || !mounted) return;
      final cleanLegacy = mode == _TransferExportMode.cleanLegacy;
      final ts = DateTime.now()
          .toIso8601String()
          .substring(0, 16)
          .replaceAll(':', '-');
      final fileName = cleanLegacy
          ? 'omnipass_cleaned_$ts.json'
          : 'omnipass_$ts.json';
      final mobile = Platform.isAndroid || Platform.isIOS;
      final artifact = mobile
          ? await adapter.exportToMobileFile(
              fileName,
              transferLease: lease,
              cleanLegacy: cleanLegacy,
            )
          : await adapter.exportToUserFile(
              fileName,
              transferLease: lease,
              cleanLegacy: cleanLegacy,
            );
      if (artifact == null) return; // 用户取消
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              (mobile
                      ? '已导出 ${artifact.assetCount} 条权益到所选位置'
                      : '已导出 ${artifact.assetCount} 条权益到 ${artifact.path}') +
                  (cleanLegacy
                      ? '\n清理 ${artifact.cleanupCounts.payments} 笔付款字段、'
                            '${artifact.cleanupCounts.prices} 笔约定价，'
                            '略过 ${artifact.cleanupCounts.archives} 份旧对账档案'
                      : ''),
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } on ExpiredBusinessIntent {
      _showTransferError('会话已变更，请重新操作');
    } on StateError {
      _showTransferError('会话已变更，请重新操作');
    } on TransferArtifactCleanupFailure catch (e) {
      _showTransferError('临时文件清理失败：${e.path}');
    } on FileSystemException {
      _showTransferError('无法读写文件');
    } on FormatException catch (e) {
      _showTransferError('无法生成迁移文件：${e.message}');
    } catch (_) {
      _showTransferError('操作失败，请重试');
    }
  }

  Future<_TransferExportMode?> _confirmPlaintextExport() =>
      showDialog<_TransferExportMode>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出权益迁移文件'),
          scrollable: true,
          content: const Text(
            '迁移文件不包含登录凭据，包含已删除权益及历史流水。换机后请核对数据，再处理旧设备。\n'
            '迁移文件包含卡号、绑定手机、邮箱、备注等敏感信息，且为明文（未加密）。\n'
            '请勿上传到不受信位置，导出后请妥善保管。\n\n'
            '选择清理时，仅在迁移副本里将无法迁移的金额或汇率留空，并略过'
            '超限或含异常金额的旧对账档案。本机原库、权益余额和流水均保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, _TransferExportMode.complete),
              child: const Text('继续导出'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(ctx, _TransferExportMode.cleanLegacy),
              child: const Text('清理旧数据并导出'),
            ),
          ],
        ),
      );

  void _showTransferError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: AppTheme.error),
      );
    }
  }

  // ===== 5. 数据备份 =====
  Future<void> _runBackup(_BackupTask task, {int? openedAt}) async {
    final backupService = ref.read(backupServiceProvider);
    final epoch = SessionNotificationAction.commitEpoch;
    final generation = epoch.value;
    if (openedAt != null && generation != openedAt) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    final context = this.context;
    bool current() => context.mounted && epoch.value == generation;
    switch (task) {
      case _BackupTask.create:
        try {
          final path = await backupService.createBackup(sessionLease: lease);
          // Reopening the DB can rebuild the session manager after
          // publication. Preserve the completion feedback on this page.
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('备份已创建: $path'),
                backgroundColor: Colors.green,
              ),
            );
            // 不刷新的话「上次备份」一直停在旧时间，用户以为没备份成功。
            ref.invalidate(backupStatusProvider);
          }
        } catch (e) {
          if (context.mounted && current()) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('备份失败: $e'),
                backgroundColor: AppTheme.error,
              ),
            );
          }
        }
        return;
      case _BackupTask.restore:
        try {
          final user = await ref.read(sessionManagerProvider).getCurrentUser();
          if (!current() || user == null) return;
          final backups = await backupService.getRestoreCandidates();
          if (context.mounted &&
              SessionNotificationAction.commitEpoch.value == generation) {
            _showRestoreDialog(
              context,
              backups,
              backupService,
              lease,
              generation,
              username: user.username,
            );
          }
        } catch (error) {
          if (context.mounted && current()) {
            _showTransferError('读取恢复备份失败：$error');
          }
        }
        return;
      case _BackupTask.list:
        try {
          final backups = await backupService.getBackupManagementEntries();
          if (context.mounted && current()) {
            _showBackupListDialog(context, backups, backupService, lease);
          }
        } catch (error) {
          if (context.mounted && current()) {
            _showTransferError('读取备份列表失败：$error');
          }
        }
        return;
    }
  }

  void _showBackupDialog(BuildContext context) {
    final openedAt = SessionNotificationAction.commitEpoch.value;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('数据备份'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('本机所有账户的加密快照，恢复需要原设备密钥。换机请使用权益迁移文件。'),
            for (final task in _BackupTask.values)
              ListTile(
                title: Text(task.label),
                onTap: () {
                  Navigator.pop(ctx);
                  _runBackup(task, openedAt: openedAt);
                },
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  void _showRestoreDialog(
    BuildContext context,
    List<BackupRestoreCandidate> backups,
    BackupService backupService,
    CommitAdmissionLease sessionLease,
    int generation, {
    required String username,
  }) {
    if (backups.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('暂无备份文件')));
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复备份'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '将覆盖所有账号数据并清除当前会话，恢复后须重新登录。\n'
              '备份用本机密钥加密，只能在本机恢复；换手机请用「导出权益迁移文件(JSON)」。\n'
              '原加密数据库会保留恢复前副本。',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 220,
              width: 360,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: backups.length,
                itemBuilder: (ctx2, i) {
                  final backup = backups[i];
                  final name = File(backup.path).uri.pathSegments.last;
                  return ListTile(
                    title: Text(name, style: const TextStyle(fontSize: 13)),
                    subtitle: backup.isPreRestore ? const Text('恢复前副本') : null,
                    onTap: () async {
                      Navigator.pop(ctx);
                      if (SessionNotificationAction.commitEpoch.value !=
                          generation) {
                        return;
                      }
                      final accountLogin = await _confirmRestoreLogin(
                        context,
                        username,
                        generation,
                      );
                      if (!context.mounted || accountLogin == null) return;
                      try {
                        final messenger = ScaffoldMessenger.of(context);
                        final router = GoRouter.of(context);
                        await backupService.restoreBackup(
                          backup.path,
                          sessionLease: sessionLease,
                          accountLogin: accountLogin,
                        );
                        if (context.mounted) {
                          router.go('/login');
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('恢复成功，数据库读写已验证，请重新登录'),
                              backgroundColor: Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('恢复失败: $e'),
                              backgroundColor: AppTheme.error,
                            ),
                          );
                        }
                      }
                    },
                  );
                },
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<BackupRestoreLogin?> _confirmRestoreLogin(
    BuildContext context,
    String currentUsername,
    int generation,
  ) {
    var username = currentUsername;
    var password = '';
    final changes = SessionNotificationAction.generationChanges;
    return showDialog<BackupRestoreLogin>(
      context: context,
      builder: (ctx) => ValueListenableBuilder<int>(
        valueListenable: changes,
        builder: (ctx, value, _) {
          if (value != generation) {
            password = '';
            return AlertDialog(
              content: const Text('会话已失效，请重新发起恢复。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('关闭'),
                ),
              ],
            );
          }
          return StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              title: const Text('验证备份账号'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('请验证一个备份中已有的账号。恢复后需用该账号登录。'),
                    TextFormField(
                      initialValue: currentUsername,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: '备份中的用户名'),
                      onChanged: (value) =>
                          update(() => username = value.trim()),
                    ),
                    TextField(
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(labelText: '备份中的账号密码'),
                      onChanged: (value) => update(() => password = value),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: username.isEmpty || password.isEmpty
                      ? null
                      : () {
                          if (changes.value != generation) return;
                          Navigator.pop(ctx, (
                            username: username,
                            password: password,
                          ));
                        },
                  child: const Text('验证并恢复'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showBackupListDialog(
    BuildContext context,
    List<BackupManagementEntry> backups,
    BackupService backupService,
    CommitAdmissionLease sessionLease,
  ) {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('备份列表'),
          content: SizedBox(
            width: double.maxFinite,
            child: backups.isEmpty
                ? const Text('暂无备份')
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: backups.length,
                    itemBuilder: (ctx2, i) {
                      final backup = backups[i];
                      final name = backup.file.uri.pathSegments.last;
                      return ListTile(
                        title: Text(name, style: const TextStyle(fontSize: 13)),
                        subtitle: backup.restorable
                            ? null
                            : const Text('未通过恢复校验'),
                        trailing: IconButton(
                          tooltip: '删除 $name',
                          icon: const Icon(Icons.delete, size: 18),
                          onPressed: () async {
                            final confirmed = await showDialog<bool>(
                              context: ctx,
                              builder: (confirmContext) => AlertDialog(
                                title: const Text('删除备份'),
                                content: Text('永久删除 $name？'),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(confirmContext, false),
                                    child: const Text('取消'),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(confirmContext, true),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed != true || !ctx.mounted) return;
                            try {
                              await backupService.deleteBackup(
                                backup.file.path,
                                sessionLease: sessionLease,
                              );
                              if (mounted) ref.invalidate(backupStatusProvider);
                              final fresh = await backupService
                                  .getBackupManagementEntries();
                              if (ctx.mounted) setD(() => backups = fresh);
                            } catch (error) {
                              if (context.mounted) {
                                _showTransferError('删除备份失败：$error');
                              }
                            }
                          },
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showBackupDirDialog(BuildContext context) async {
    final service = ref.read(backupServiceProvider);
    try {
      final path = await service.getBackupDirPath();
      if (!context.mounted) return;
      var draft = path;
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('备份位置'),
          content: TextFormField(
            initialValue: path,
            onChanged: (v) => draft = v,
            decoration: const InputDecoration(labelText: '本机备份目录（绝对路径）'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, ''),
              child: const Text('恢复默认'),
            ),
            TextButton(
              onPressed: () async {
                try {
                  final dir = await getDirectoryPath();
                  if (ctx.mounted && dir != null) Navigator.pop(ctx, dir);
                } catch (_) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(
                      ctx,
                    ).showSnackBar(const SnackBar(content: Text('无法打开文件夹选择器')));
                  }
                }
              },
              child: const Text('选择文件夹…'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                if (draft.trim().isNotEmpty) Navigator.pop(ctx, draft.trim());
              },
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (result == null ||
          !mounted ||
          service != ref.read(backupServiceProvider)) {
        return;
      }
      await service.setBackupDirOverride(result.isEmpty ? null : result);
      if (!mounted) return;
      ref.invalidate(backupStatusProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('备份位置已更新')));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法更新备份位置，请检查目录权限')));
      }
    }
  }

  // ===== 9. 数据管理 =====
  void _showImportDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入数据'),
        content: const Text(
          '权益迁移文件包含条目、标签、流水和已删除历史，不含登录凭据。文件明文包含卡号、手机、邮箱和备注。\n'
          '导入到当前账号，不恢复账号密码或本机密钥。\n'
          'CSV 只用于查看与分享，不提供导回——摘要缺条目、流水和批次，导回会丢数据。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _importTransferFile();
            },
            child: const Text('导入权益迁移文件'),
          ),
        ],
      ),
    );
  }

  Future<void> _importTransferFile() async {
    final adapter = ref.read(settingsTransferAdapterProvider);
    try {
      final result = await adapter.importFromUserFile();
      if (result == null) return; // 用户取消
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.alreadyImported
                  ? '此文件已导入过（${result.assetCount} 条权益），未重复写入'
                  : '已导入 ${result.assetCount} 条权益',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } on AssetFileTransferNeedsCheck catch (e) {
      _showImportNeedsCheck(e);
    } on AssetImportTargetNotEmpty {
      _showTransferError('当前账号已有数据，请导入到空账号，现有数据已保留');
    } on ExpiredBusinessIntent {
      _showTransferError('会话已变更，请重新操作');
    } on StateError {
      _showTransferError('会话已变更，请重新操作');
    } on FileSystemException {
      _showTransferError('无法读取所选文件');
    } on FormatException {
      _showTransferError('迁移文件无效或超过上限');
    } catch (_) {
      _showTransferError('操作失败，请重试');
    }
  }

  void _showImportNeedsCheck(AssetFileTransferNeedsCheck e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('迁移提交状态待核对，请勿重复导入'),
        backgroundColor: AppTheme.error,
        action: SnackBarAction(
          label: '核对',
          onPressed: () => _checkImportStatus(e.operationId),
        ),
      ),
    );
  }

  Future<void> _checkImportStatus(String operationId) async {
    try {
      final assetService = ref.read(assetServiceProvider);
      final check = await assetService.checkFileTransfer(operationId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              check == AssetFileTransferCheck.committed
                  ? '导入已提交'
                  : '未找到提交记录，请勿重复导入',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (_) {
      _showTransferError('核对失败，请重试');
    }
  }

  Future<void> _showClearDataDialog(BuildContext context) async {
    final session = ref.read(sessionManagerProvider);
    // P1（2026-10-28 验收 F1）：在首次异步身份读取**之前**捕获会话租约。
    // 账户信任代次不覆盖普通登录 / 重登 / 退出；这里改用会话代次，
    // 并由数据库在最终 COMMIT 前再次校验。
    final sessionLease = SessionNotificationAction.captureBusinessLease();
    final assets = ref.read(assetServiceProvider);
    final capturedUserId = await session.getCurrentUserId();
    if (capturedUserId == null || !mounted) return;
    final retry = SessionNotificationAction(
      userId: capturedUserId,
      operation: () => NotificationService.syncFor(assets),
    );

    if (!context.mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空数据'),
        content: const Text(
          '确定清空当前账户的权益、历史流水、登录凭据、自定义商户、分类和标签吗？此操作不可恢复，请先核对备份与迁移内容。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                final synced = await session.authService.clearUserDataIfCurrent(
                  userId: capturedUserId,
                  sessionLease: sessionLease,
                );
                if (context.mounted) {
                  ref.invalidate(reminderStatusProvider);
                  showNotificationFeedback(
                    ScaffoldMessenger.of(context),
                    savedMessage: '数据已清空',
                    synced: synced,
                    action: retry,
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('清空失败: $e'),
                      backgroundColor: AppTheme.error,
                    ),
                  );
                }
              }
            },
            child: const Text('确认清空', style: TextStyle(color: AppTheme.error)),
          ),
        ],
      ),
    );
  }

  // ===== 10. 帮助与反馈 =====

  /// The replacement becomes active only after the user has saved it.
  Future<void> _showRecoveryCodeDialog() async {
    final generation = SessionNotificationAction.generationChanges.value;
    bool current() =>
        mounted &&
        SessionNotificationAction.generationChanges.value == generation;

    final user = await ref.read(sessionManagerProvider).getCurrentUser();
    if (user == null || !current()) return;
    final hasCode = await RecoveryCodeService.hasCode(user.username);
    if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }

    String? draft;
    var saving = false;
    await showVaultSessionDialog<void>(
      context,
      generation: generation,
      onExpired: () => draft = null,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          bool active() =>
              current() && ctx.mounted && ModalRoute.of(ctx)?.isCurrent == true;

          final code = draft;
          return PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: const Text('恢复码'),
              content: code == null
                  ? Text(
                      '${hasCode ? '已设置恢复码。确认保存新码后，旧码才会失效。' : '尚未设置恢复码，可以生成并保存一个。'}\n'
                      '已启用恢复码账户重置密码需提供；无码 legacy 本机信息匹配较弱，不证明邮箱所有权。',
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('请先把新恢复码保存到安全的位置，再确认启用。'),
                        const SizedBox(height: 12),
                        Text(
                          code,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 3,
                          ),
                        ),
                      ],
                    ),
              actions: [
                TextButton(
                  onPressed: saving
                      ? null
                      : () {
                          if (active() && !saving) Navigator.pop(ctx);
                        },
                  child: const Text('取消'),
                ),
                if (code == null)
                  TextButton(
                    onPressed: () {
                      if (active() && draft == null) {
                        setDialogState(
                          () => draft = RecoveryCodeService.generate(),
                        );
                      }
                    },
                    child: Text(hasCode ? '重新生成' : '生成恢复码'),
                  )
                else ...[
                  TextButton(
                    onPressed: saving
                        ? null
                        : () async {
                            if (!active() || saving) return;
                            await Clipboard.setData(ClipboardData(text: code));
                            if (ctx.mounted && active()) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(content: Text('恢复码已复制')),
                              );
                            }
                          },
                    child: const Text('复制'),
                  ),
                  FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            if (!active() || saving || draft != code) return;
                            setDialogState(() => saving = true);
                            try {
                              await RecoveryCodeService.save(
                                user.username,
                                code,
                              );
                              if (!await RecoveryCodeService.verify(
                                user.username,
                                code,
                              )) {
                                throw StateError('恢复码保存失败');
                              }
                              if (!mounted || !ctx.mounted || !current()) {
                                return;
                              }
                              final messenger = ScaffoldMessenger.of(context);
                              final route = ModalRoute.of(ctx);
                              if (route?.isActive == true) {
                                Navigator.of(ctx).removeRoute(route!);
                              }
                              messenger.showSnackBar(
                                const SnackBar(content: Text('新恢复码已启用')),
                              );
                            } catch (_) {
                              if (!active()) return;
                              setDialogState(() => saving = false);
                              _showTransferError('恢复码启用未能确认，请保留新码并重试');
                            }
                          },
                    child: Text(saving ? '正在启用…' : '我已保存，启用新码'),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

part of 'asset_detail_page.dart';

extension _AssetDetailPoints on _AssetDetailPageState {
  Widget _buildBatchSection(AssetBaseData asset) {
    return FutureBuilder<List<PointsBatchData>>(
      future: ref.read(assetServiceProvider).getPointsBatchesForAsset(asset.id),
      builder: (context, snapshot) {
        final batches = snapshot.data ?? [];
        final now = DateTime.now();
        final active = batches
            .where((b) => b.status == 'active' && !_batchExpired(b, now))
            .toList()
          ..sort((a, b) {
            final ae = a.expiresAt;
            final be = b.expiresAt;
            if (ae == null && be == null) return 0;
            if (ae == null) return 1;
            if (be == null) return -1;
            return ae.compareTo(be);
          });
        final expired = batches.where((b) => _batchExpired(b, now)).toList();
        final activeTotal =
            active.fold<double>(0, (sum, b) => sum + b.remainingAmount);
        final expiredTotal =
            expired.fold<double>(0, (sum, b) => sum + b.remainingAmount);
        final mismatch = (activeTotal - asset.remainingValue).abs() > 0.001;
        return _buildInfoCard('积分批次（先过期先扣）', [
          if (active.isEmpty && expired.isEmpty) _infoRow('暂无', '暂无批次记录'),
          if (active.isNotEmpty) ...[
            const Text('可用批次',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            for (final batch in active) _batchRow(batch, now),
          ],
          if (expired.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('已过期批次（不可再用）',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.red)),
            for (final batch in expired) _batchRow(batch, now),
            _infoRow(
              '过期损失',
              '${_formatAmount(expiredTotal)} ${asset.valueUnit}',
              valueColor: Colors.red,
            ),
          ],
          if (mismatch)
            _infoRow(
              '提示',
              '可用批次合计 ${_formatAmount(activeTotal)} 与当前余额 ${_formatAmount(asset.remainingValue)} 不一致（历史数据差异）',
              valueColor: Colors.orange,
            ),
        ]);
      },
    );
  }

  Widget _batchRow(PointsBatchData batch, DateTime now) {
    final expired = _batchExpired(batch, now);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${batch.source ?? '未知来源'} · 剩 ${_formatAmount(batch.remainingAmount)}/共 ${_formatAmount(batch.originalAmount)}',
              style: TextStyle(
                fontSize: 13,
                color: expired ? AppTheme.textTertiary : null,
              ),
            ),
          ),
          Text(
            batch.expiresAt == null
                ? '永久'
                : DateFormat('yyyy-MM-dd').format(batch.expiresAt!),
            style: TextStyle(
              fontSize: 12,
              color: expired ? Colors.red : AppTheme.textSecondary,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 52,
            child: Text(
              _batchStatusText(batch, now),
              style: TextStyle(fontSize: 12, color: expired ? Colors.red : null),
            ),
          ),
          if (batch.status == 'active' && !expired)
            SizedBox(
              width: 32,
              child: IconButton(
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.timer_off_outlined, size: 18),
                tooltip: '标记为过期',
                onPressed: () => _confirmMarkExpired(batch),
              ),
            ),
        ],
      ),
    );
  }

  /// 手动将批次标记为过期（用户主动作废），与自然过期同口径。
  Future<void> _confirmMarkExpired(PointsBatchData batch) async {
    final service = ref.read(assetServiceProvider);
    // Bind the confirmation dialog to the session that opened it.
    final lease = SessionNotificationAction.captureBusinessLease();
    final notificationAction = await NotificationService.captureActionFor(service);
    if (!mounted || !context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('标记批次为过期'),
        content: Text(
          '将「${batch.source ?? '该批次'}」剩余 ${_formatAmount(batch.remainingAmount)} 标记为过期？\n\n'
          '过期后不可再用，金额会计入过期损失。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('标记过期', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final loss = await service.markBatchExpired(
        widget.assetId,
        batch.id,
        admissionLease: lease,
      );
      final synced = await attemptNotificationSync(notificationAction.run);
      if (!mounted) return;
      refresh(() {});
      showNotificationFeedback(ScaffoldMessenger.of(context),
        savedMessage: '已标记过期，计入损失 ${_formatAmount(loss)}', synced: synced,
        successColor: AppTheme.warning,
        action: notificationAction,
      );
    } on ExpiredBusinessIntent {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('会话已变更，此作废操作已失效；请重新打开并确认'),
          backgroundColor: AppTheme.error,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('操作失败: $e'), backgroundColor: AppTheme.error),
      );
    }
  }

  bool _batchExpired(PointsBatchData batch, DateTime now) =>
      batch.status == 'expired' ||
      (batch.status == 'active' &&
          batch.expiresAt != null &&
          AppDateUtils.isExpiredAtDayEnd(batch.expiresAt!, now));

  String _batchStatusText(PointsBatchData batch, DateTime now) {
    if (batch.status == 'consumed') return '已用完';
    if (_batchExpired(batch, now)) return '已过期';
    return '使用中';
  }

  String _formatAmount(double value) => formatAmount(value);

  // ===== 信息卡片 =====
}

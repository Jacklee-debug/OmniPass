import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/storage/saf_file_saver.dart';

import '../../services/asset_service.dart';
import '../../services/session_notification_action.dart';

/// 临时文件清理失败：artifact 已交付，但 stage 明文残留未能删除。
/// UI 层按类型提示路径，不静默。
final class TransferArtifactCleanupFailure implements Exception {
  const TransferArtifactCleanupFailure(this.path);
  final String path;
  @override
  String toString() => '临时文件清理失败: $path';
}

/// 文件迁移交付 adapter：把 DATA10 C 已验收的 v2 导出/导入接到 UI。
///
/// 注入点（`saveLocation`/`openImportFile`/`stagingRoot`）用简单类型，测试可
/// 直接注入路径字符串，无需构造 FileSaveLocation/XFile 或 mock 平台通道。
/// 生产默认实现接 file_selector 与 path_provider。
class SettingsTransferAdapter {
  SettingsTransferAdapter({
    required this.assetService,
    Future<String?> Function(String suggestedName)? saveLocation,
    Future<String?> Function()? openImportFile,
    Future<Directory> Function()? stagingRoot,
    Future<String?> Function(String name)? chooseMobileDestination,
    Future<void> Function(String destination, String source)? writeMobileFile,
    Future<void> Function(String destination)? finishMobileDestination,
    Future<void> Function(String destination)? discardMobileDestination,
    Future<String?> Function()? chooseMobileImport,
    Stream<List<int>> Function(String source)? readMobileImport,
    Future<void> Function(String source)? closeMobileImport,
  }) : _saveLocation = saveLocation ?? _defaultSaveLocation,
       _openImportFile = openImportFile ?? _defaultOpenImportFile,
       _stagingRoot = stagingRoot ?? _defaultStagingRoot,
       _chooseMobileDestination =
           chooseMobileDestination ?? const SafFileSaver().chooseDestination,
       _writeMobileFile = writeMobileFile ?? const SafFileSaver().writeFile,
       _finishMobileDestination =
           finishMobileDestination ??
           (chooseMobileDestination == null
               ? const SafFileSaver().finishDestination
               : _noDestinationAction),
       _discardMobileDestination =
           discardMobileDestination ??
           (chooseMobileDestination == null
               ? const SafFileSaver().discardDestination
               : _noDestinationAction),
       _chooseMobileImport =
           chooseMobileImport ??
           (Platform.isAndroid && openImportFile == null
               ? const SafFileSaver().chooseImport
               : null),
       _readMobileImport = readMobileImport ?? const SafFileSaver().readImport,
       _closeMobileImport =
           closeMobileImport ?? const SafFileSaver().closeImport;

  final AssetService assetService;
  final Future<String?> Function(String) _saveLocation;
  final Future<String?> Function() _openImportFile;
  final Future<Directory> Function() _stagingRoot;
  final Future<String?> Function(String name) _chooseMobileDestination;
  final Future<void> Function(String destination, String source)
  _writeMobileFile;
  final Future<void> Function(String destination) _finishMobileDestination;
  final Future<void> Function(String destination) _discardMobileDestination;
  final Future<String?> Function()? _chooseMobileImport;
  final Stream<List<int>> Function(String source) _readMobileImport;
  final Future<void> Function(String source) _closeMobileImport;

  static Future<void> _noDestinationAction(String _) async {}

  /// 导出完整迁移到用户选的位置。返回 null 表示用户取消；失败抛类型化异常
  /// （ExpiredBusinessIntent / FormatException / FileSystemException /
  /// TransferArtifactCleanupFailure 等）。
  Future<AssetExportArtifact?> exportToUserFile(
    String suggestedName, {
    AssetTransferLease? transferLease,
    bool cleanLegacy = false,
  }) async {
    final lease = transferLease ?? await assetService.captureTransferLease();
    await assetService.validateTransferLease(lease);
    final destPath = await _saveLocation(suggestedName);
    if (destPath == null) return null; // 用户取消，零副作用（stage 未创建）
    await assetService.validateTransferLease(lease);

    final stagingRoot = await _stagingRoot();
    await stagingRoot.create(recursive: true);
    await assetService.validateTransferLease(lease);
    final AssetExportArtifact artifact;
    try {
      artifact = await assetService.exportToFile(
        stagingRoot: stagingRoot,
        transferLease: lease,
        cleanLegacy: cleanLegacy,
      );
    } on AssetExportCleanupFailure catch (e) {
      throw TransferArtifactCleanupFailure(e.path);
    }

    // File.copy 非原子：先 copy 到临时文件再 rename，失败清理半成品。
    // P2（2026-10-27 审计）：不能用固定的 '$destPath.part'。
    // 目标目录里若已有用户自己的 chosen.json.part，copy 会覆盖它，
    // 成功 rename 会把它移走，失败清理也会删掉它。
    // 改为同目录下一次性唯一临时名，只操作本次创建的对象。
    final destFile = File(destPath);
    final partPath =
        '${destFile.parent.path}/.omnipass-export-'
        '${DateTime.now().microsecondsSinceEpoch}-'
        '${Random().nextInt(0x7fffffff)}.tmp';
    try {
      await assetService.validateTransferLease(lease);
      assetService.assertTransferLeaseCurrent(lease);
      await File(artifact.path).copy(partPath);
      await assetService.validateTransferLease(lease);
      assetService.assertTransferLeaseCurrent(lease);
      await File(partPath).rename(destPath);
    } catch (_) {
      // 清理失败是独立失败模式，不静默：残留明文比「保存失败」更严重。
      String? residue;
      try {
        if (await File(partPath).exists()) await File(partPath).delete();
      } catch (_) {
        residue = partPath;
      }
      try {
        await _deleteArtifactDir(artifact.path);
      } catch (e) {
        residue = e is TransferArtifactCleanupFailure ? e.path : artifact.path;
      }
      if (residue != null) {
        throw TransferArtifactCleanupFailure(residue);
      }
      rethrow; // FileSystemException 等，UI 层提示「无法读写文件」
    }

    // 交付成功，删 artifactDir。删失败显式抛清理失败（不静默明文残留）。
    await _deleteArtifactDir(artifact.path);
    await assetService.validateTransferLease(lease);
    assetService.assertTransferLeaseCurrent(lease);
    // 返回交付路径（用户选的保存位置），staging 临时路径已删除。
    return artifact.deliveredTo(destPath);
  }

  /// 导出 CSV 摘要到用户选的位置：桌面走系统「存储」面板，安卓走 SAF。
  /// 返回实际保存位置或 null（用户取消）。不提供任何默认目录。
  Future<String?> exportCsvToUserFile(
    String suggestedName, {
    AssetTransferLease? transferLease,
  }) async {
    final lease = transferLease ?? await assetService.captureTransferLease();
    await assetService.validateTransferLease(lease);
    final csv = await assetService.exportToCsv();
    await assetService.validateTransferLease(lease);

    if (Platform.isAndroid || Platform.isIOS) {
      return _runMobileExport(suggestedName, lease, (
        destination,
        deliver,
      ) async {
        final staging = await _stagingRoot();
        await staging.create(recursive: true);
        final dir = await staging.createTemp('csv-');
        final file = File('${dir.path}/summary.csv');
        try {
          await file.writeAsString(csv, flush: true);
          await deliver(file.path);
          return destination;
        } finally {
          await _deleteArtifactDir(file.path);
        }
      });
    }

    final destPath = await _saveLocation(suggestedName);
    if (destPath == null) return null; // 用户取消，零副作用
    await assetService.validateTransferLease(lease);
    final part =
        '${File(destPath).parent.path}/.omnipass-export-'
        '${DateTime.now().microsecondsSinceEpoch}-'
        '${Random().nextInt(0x7fffffff)}.tmp';
    try {
      await File(part).writeAsString(csv, flush: true);
      await assetService.validateTransferLease(lease);
      assetService.assertTransferLeaseCurrent(lease);
      await File(part).rename(destPath);
    } catch (_) {
      try {
        final residue = File(part);
        if (await residue.exists()) await residue.delete();
      } catch (_) {
        throw TransferArtifactCleanupFailure(part);
      }
      rethrow;
    }
    return destPath;
  }

  /// 移动端先选择位置，再检查会话并生成和交付临时文件。
  /// 返回 null 表示用户取消；失败抛类型化异常（与 exportToUserFile 一致）。
  Future<AssetExportArtifact?> exportToMobileFile(
    String suggestedName, {
    AssetTransferLease? transferLease,
    bool cleanLegacy = false,
  }) async {
    final lease = transferLease ?? await assetService.captureTransferLease();
    await assetService.validateTransferLease(lease);

    return _runMobileExport(suggestedName, lease, (destination, deliver) async {
      final stagingRoot = await _stagingRoot();
      await stagingRoot.create(recursive: true);
      final AssetExportArtifact artifact;
      try {
        artifact = await assetService.exportToFile(
          stagingRoot: stagingRoot,
          transferLease: lease,
          cleanLegacy: cleanLegacy,
        );
      } on AssetExportCleanupFailure catch (e) {
        throw TransferArtifactCleanupFailure(e.path);
      }
      try {
        await deliver(artifact.path);
        return artifact.deliveredTo(destination);
      } finally {
        await _deleteArtifactDir(artifact.path);
      }
    });
  }

  Future<T?> _runMobileExport<T>(
    String name,
    AssetTransferLease lease,
    Future<T> Function(
      String destination,
      Future<void> Function(String source) deliver,
    )
    export,
  ) async {
    final destination = await _chooseMobileDestination(name);
    if (destination == null) return null;
    var committed = false;
    var discardFailed = false;
    Future<void>? discardTask;
    Future<void> discard() => discardTask ??= () async {
      try {
        await _discardMobileDestination(destination);
      } catch (_) {
        discardFailed = true;
      }
    }();
    final changes = SessionNotificationAction.generationChanges;
    void revoke() => unawaited(discard());
    changes.addListener(revoke);
    try {
      await assetService.validateTransferLease(lease);
      return await export(destination, (source) async {
        await assetService.validateTransferLease(lease);
        assetService.assertTransferLeaseCurrent(lease);
        try {
          await _writeMobileFile(destination, source);
        } catch (_) {
          // A revoked native copy can report a platform error before its reply.
          assetService.assertTransferLeaseCurrent(lease);
          rethrow;
        }
        await assetService.validateTransferLease(lease);
        assetService.assertTransferLeaseCurrent(lease);
        // Dispatch is the commit boundary. Native retains rollback ownership
        // until this call and cannot race with another destination.
        changes.removeListener(revoke);
        await _finishMobileDestination(destination);
        committed = true;
      });
    } catch (_) {
      if (!committed) {
        await discard();
        if (discardFailed) throw TransferArtifactCleanupFailure(destination);
      }
      rethrow;
    } finally {
      changes.removeListener(revoke);
    }
  }

  /// 从用户选的文件导入完整迁移。返回 null 表示用户取消；失败抛类型化异常
  /// （ExpiredBusinessIntent / FormatException / AssetFileTransferNeedsCheck /
  /// FileSystemException 等）。
  Future<AssetFileTransferResult?> importFromUserFile() async {
    final lease = await assetService.captureTransferLease();
    final chooseMobileImport = _chooseMobileImport;
    if (chooseMobileImport != null) {
      final source = await chooseMobileImport();
      if (source == null) return null;
      try {
        await assetService.validateTransferLease(lease);
        final stagingRoot = await _stagingRoot();
        await stagingRoot.create(recursive: true);
        await assetService.validateTransferLease(lease);
        return await assetService.importFromJsonStream(
          _readMobileImport(source),
          stagingRoot: stagingRoot,
          transferLease: lease,
        );
      } finally {
        await _closeMobileImport(source);
      }
    }
    final filePath = await _openImportFile();
    if (filePath == null) return null; // 用户取消，零副作用
    await assetService.validateTransferLease(lease);

    final stagingRoot = await _stagingRoot();
    await stagingRoot.create(recursive: true);
    await assetService.validateTransferLease(lease);
    return assetService.importFromJsonStream(
      File(filePath).openRead(),
      stagingRoot: stagingRoot,
      transferLease: lease,
    );
  }

  Future<void> _deleteArtifactDir(String artifactPath) async {
    final dir = File(artifactPath).parent;
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      throw TransferArtifactCleanupFailure(dir.path);
    }
  }

  static Future<String?> _defaultSaveLocation(String name) async =>
      (await getSaveLocation(suggestedName: name))?.path;

  static Future<String?> _defaultOpenImportFile() async => (await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'JSON',
        extensions: ['json'],
        // file_selector_ios 要求 uniformTypeIdentifiers 非空，否则
        // extensions-only 的 XTypeGroup 抛 ArgumentError。
        uniformTypeIdentifiers: ['public.json'],
      ),
    ],
  ))?.path;

  static Future<Directory> _defaultStagingRoot() async {
    final tmp = await getTemporaryDirectory();
    return Directory('${tmp.path}/omnipass_transfer_stage');
  }

  /// 启动时清扫崩溃/强杀遗留的明文 artifact 残留（staging 根下所有临时目录）。
  /// 失败不阻断启动（残留留待下次启动重试），但记录到 stderr 以便排查。
  static Future<void> cleanupStaleArtifacts() async {
    try {
      final tmp = await getTemporaryDirectory();
      final stageRoot = Directory('${tmp.path}/omnipass_transfer_stage');
      if (await stageRoot.exists()) {
        await stageRoot.delete(recursive: true);
      }
    } catch (e) {
      stderr.writeln('FLUTTER ERROR: failed to clean stale transfer stage: $e');
    }
  }
}

import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:io';
import 'app/app.dart';
import 'core/native_licenses.dart';
import 'core/security/capture_guard.dart';
import 'core/settings/display_prefs.dart';
import 'features/settings/transfer_file_adapter.dart';
import 'services/notification_service.dart';

export 'app/providers.dart';
import 'services/equity_catalog_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(nativeLicenses);
  // 旧品种名搬迁（幂等，v11 数据迁移的 prefs 部分）。启动时尚未装配
  // provider，直接构造 legacy 实例作用于旧裸 key。
  await EquityCatalogService().migrateLegacyVarietiesInPrefs();
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.init();
  // 按用户设置应用截屏保护（默认关闭）；失败不阻断启动。
  await CaptureGuard.applyOnStartup();
  // 清扫崩溃/强杀遗留的明文迁移 artifact 残留（不阻断启动）。
  await SettingsTransferAdapter.cleanupStaleArtifacts();

  // Global error handler
  FlutterError.onError = (FlutterErrorDetails details) {
    stderr.writeln('FLUTTER ERROR: ${details.exception}');
    stderr.writeln(details.stack);
    FlutterError.presentError(details);
  };

  // 字号与外观在重启后要保持用户上一次的选择。
  final savedTextScale = await DisplayPrefs.loadTextScale();
  final savedThemeMode = await DisplayPrefs.loadThemeMode();
  runApp(
    ProviderScope(
      overrides: [
        textScaleProvider.overrideWith((ref) => savedTextScale),
        themeModeProvider.overrideWith((ref) => savedThemeMode),
      ],
      child: const OmniPassApp(),
    ),
  );
}

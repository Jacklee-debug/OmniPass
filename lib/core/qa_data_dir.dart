import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// QA 专用的数据目录覆盖。
///
/// 只在**非 release** 构建里生效（`--dart-define=OMNIPASS_DATA_DIR=/tmp/...`），
/// 用来在一台机器的真实环境下验证 UI，而不打开 `~/Documents/omnipass.db`。
/// release 包里这个开关恒为 null：不能用于绕过生产路径。
String? qaDataDirOverride() {
  if (kReleaseMode) return null;
  // 运行时环境变量优先（便于从终端启动验证），其次才是编译期常量。
  final fromEnv = Platform.environment['OMNIPASS_QA_DATA_DIR'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  const raw = String.fromEnvironment('OMNIPASS_DATA_DIR');
  return raw.isEmpty ? null : raw;
}

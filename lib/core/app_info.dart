/// App 版本号唯一出口（关于页、反馈正文共用）。
library;

/// 与 pubspec.yaml 的 version 前缀保持一致。
const String kAppVersion = '1.0.1-beta.1';

/// 非标准构建由打包脚本传入实际 build number，默认与 pubspec 一致。
const String kAppBuildNumber = String.fromEnvironment(
  'OMNIPASS_BUILD_NUMBER',
  defaultValue: '96',
);
const String kAppVersionWithBuild = '$kAppVersion+$kAppBuildNumber';

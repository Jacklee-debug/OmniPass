# OmniPass Build Guide

## 当前状态与环境

当前交付基线为 [build 95](../../CHANGELOG.md)（`1.0.0+95`，schema v23）。版本变动以 [pubspec.yaml](../../pubspec.yaml) 与 [AppDatabase](../../lib/database/app_database.dart) 为准。积分对账及历史迁移按对应源码的验收报告逐项核对。设备互信继续暂停，PIN、应用锁、生物识别及自动锁定已移除。历史发布记录保留，构建验收以当前源码和产物签名为准。

- 维护工具链基线：Flutter **3.44.6 stable** 及其自带 Dart；Dart 约束为 `pubspec.yaml` 的 `^3.8.0`。Python 3.12 用于门禁回归和测试报告校验。
- Android 构建需要 Java 17、Android SDK/Gradle；NDK 与 `flutter.ndkVersion` 一致，当前基线为 `28.2.13676358`。
- iOS/macOS 构建需要 macOS、Xcode 和相应工具链。iOS 仅有历史探索性编译；Windows 本轮延期。

## 安装、代码生成与门禁（必须按顺序）

```bash
# 首次检出时补齐两个空资源目录，避免占位文件进入安装包
mkdir -p assets/icons assets/images
flutter pub get --enforce-lockfile
dart run build_runner build --build-filter=lib/database/app_database.g.dart
python3 tool/verify_test.py
./tool/verify.sh
```

使用受版本管理的 `pubspec.lock`；不要以升级依赖替代复现。Drift 生成物可能未包含于干净检出，必须在测试/分析/构建前生成；schema 变化应同时提供迁移与回归测试。当前 build_runner 不使用旧的冲突删除参数。

`tool/verify_test.py` 用隔离样本验证门禁工具。[统一门禁](../../tool/verify.sh)执行静态分析、串行业务测试（排除 `golden` 标签）及敏感信息扫描。需要单独验证文档契约或视觉基准时，可分别运行以下命令。

```bash
flutter test --no-pub --concurrency=1 test/remediation_platform_docs_test.dart
flutter test --no-pub --concurrency=1 test/visual_acceptance_test.dart
```

导入导出测试要求临时目录创建时的权限为 `0700`。统一门禁在启动子进程前设置 `umask 077`，只影响本次验证中新建的文件和目录。单独复现时可执行 `(umask 077 && flutter test --no-pub --concurrency=1 test/data10_encrypted_stage_preflight_test.dart test/data10_stage_ownership_test.dart)`。若目录权限仍不符合要求，应检查临时文件系统，不可放宽应用的权限校验。

记录命令退出码、结构化测试报告和对应源码。远端 CI、视觉比较、平台运行及通知送达各自需要证据。

## GitHub 验证范围

[CI](../../.github/workflows/ci.yml)对主分支推送和面向主分支的拉取请求执行验证，也可以手动触发。[共享检查](../../.github/workflows/verify.yml)分两步执行。

1. Ubuntu 校验 Gradle Wrapper 与发行包摘要，扫描当前检出树并运行固定摘要的 Gitleaks。随后运行 `python3 tool/verify_test.py`、`dart analyze tool` 和统一验证脚本。
2. Ubuntu 检查通过后，macOS 运行 `python3 tool/package_release_test.py`。发布工具使用系统自带的 `/usr/bin/ditto` 解压并核对应用包，本地复现这组测试也需要 macOS。

两步均通过后，CI 分别编译 Android Debug 和 macOS Release。CI 不上传调试包、DMG 或其他构建产物。

SDK 与依赖准备集中在[本地组合操作](../../.github/actions/prepare-flutter/action.yml)。界面基准图需要匹配字体和渲染环境，真机覆盖安装与通知送达仍需单独验证。

## 加密 SQLite

`pubspec.yaml` 的 sqlite3 native-assets hook 固定 `source: sqlite3mc`。不得设置 `SQLITE3_USE_SYSTEM_LIBRARY=1` 或改用系统明文 SQLite 绕过下载/加密失败。加密能力缺失应拒绝打开数据库；下载故障应保存完整错误并检查官方资产及其校验。

Android 安全存储显式设置 `AndroidOptions(resetOnError: false)`，保持原 namespace/算法默认值。配置/序列化及 mock 错误测试不等于 Android Keystore 故障实测；不应删除 namespace 或替换整库密钥来“恢复”无法解密的旧数据库。

## Native 构建示例（不是本轮验收结果）

仅在另获授权并具备隔离环境时执行，不直接启动正式应用或接触真实数据库、Keychain/Keystore、通知权限。debug 不依赖 release 签名配置：

```bash
FLUTTER_SWIFT_PACKAGE_MANAGER=0 flutter build macos --debug --no-pub
flutter build apk --debug --no-pub
```

Android release **禁止使用 debug 签名**。[构建脚本](../../tool/build-release.sh)通过 Gradle 项目属性提供本机受控的签名配置，[Gradle](../../android/app/build.gradle.kts)校验 release 任务需要的参数。配置缺失时 Gradle 会报 `Release signing is not configured`，构建脚本也可能提前拒绝。不要提交签名文件或口令。

获得发布及凭据使用授权后才可执行：

```bash
./tool/build-release.sh --no-pub
FLUTTER_SWIFT_PACKAGE_MANAGER=0 flutter build macos --release --no-pub
# iOS 还需独立签名/设备许可，不代表新增正式支持
flutter build ios --release --no-pub
```

内测 Android 按 ABI 分包，build 95 的 ARMv7、ARM64 版本码分别为 1095、2095。升级时核对同一 ABI 的版本码、应用标识及签名。分包、校验与安装详见[部署指南](DEPLOY.md)。

常见输出为 `build/app/outputs/flutter-apk/`、`build/app/outputs/bundle/release/`、`build/macos/Build/Products/` 和 `build/ios/iphoneos/`。验收必须核对实际退出码、对应源码、产物时间/哈希和正式签名身份；旧文件可能在失败后残留。

## 发布前检查（均须真实证据，未勾选不等于通过）

- [ ] 锁定依赖、codegen、门禁自测、项目门禁依次成功，逐项审计阻断关闭。
- [ ] 对每个拟发布平台独立构建和隔离运行；其他平台构建或 Dart/mock 测试不能证明该 target 的 SQLite hook、Keychain/Keystore 可用。
- [ ] 分别验证记住本机后恢复、要求密码、退出后重新认证。备份仅同机原钥可恢复，验证恢复失败后的回滚或锁定。
- [ ] 验证正式签名、分发元数据、权限及隐私声明。系统重启、断电、通知送达及跨 store crash 未验不能写通过。
- [ ] PIN/应用锁已移除，不按历史步骤启用；设备互信继续暂停，不扫描真实二维码。

## 故障处理

依赖或 Gradle 超时：保存完整 stdout/stderr 与实际 child exit；先检查本机 SDK/网络和锁定官方依赖，不提交临时 mirror 或任意 pin。不要将超时或残留产物认作构建成功。

Drift 生成冲突：检查手写 schema 与生成物归属，在隔离副本使用 `dart run build_runner build --build-filter=lib/database/app_database.g.dart`，不要覆盖他人的并行改动。

iOS CocoaPods：获得相应授权后在 `ios` 目录运行 `pod install`；不要把 CocoaPods/编译通过推定为设备签名、Keychain 或分发通过。

## 干净检出与公开构建

- 本工程使用 CocoaPods 集成 macOS 原生插件，项目配置关闭 Swift Package Manager 自动切换。保留 `macos/Podfile.lock` 与 Xcode 工程的 Embed Pods Frameworks 阶段。首次构建后用 `git diff --exit-code -- macos/Podfile.lock macos/Runner.xcodeproj/project.pbxproj` 检查是否发生漂移。不要把 Pods、临时缓存或本机 SDK 地址提交入库。
- Android 使用 JDK 17 和 Gradle 9.1.0。Flutter 有时选择 Android Studio 的运行时，可将 `GRADLE_OPTS` 设为 `-Dorg.gradle.java.home=$JAVA_HOME` 并核对实际 Gradle JVM。Wrapper 校验发行包 SHA-256。修改版本时一并核对 JAR、发行包和 CI 中的摘要。
- 没有 Git 的解压目录可运行相同的验证命令。Git 工作区的扫描范围含当前文件、暂存内容和未忽略的新文件。对外候选先执行 `python3 tool/source_guard.py --public`，将文档中的联系信息和本机路径也纳入检查。完整扫描使用 `gitleaks dir --redact=100 --no-banner --no-color .`，应在干净的源码副本执行，避免扫描本机签名目录。CI 校验扫描器版本与下载摘要，失败即停止。扫描仅覆盖该副本，不能证明其他仓库的历史安全。

### 三种构建用途

1. 本机开发使用上面的 Debug 命令，无需正式密钥。调试产物仅用于自测。Mac 请使用独立的系统账户，避免接触已安装应用的偏好、通知及钥匙串。
2. 独立发行的衍生项目请设置自己的应用标识、签名和构建编号，并独立保存密钥。Android 的 Gradle 项目属性为 `omnipassStorePassword`、`omnipassKeyPassword` 与 `omnipassKeyAlias`，文件位置见 [Gradle 配置](../../android/app/build.gradle.kts)。不要借用官方签名或误覆盖已安装的官方版本。
3. 官方打包工具只接收官方证书。其内置 SHA-256 是公开证书指纹。修改工程后需使用新的未占用构建号。build 95 保持冻结。

### 项目联系邮箱

源码和 CI 默认均不注入邮箱。需要显示联系入口时，将维护者核准的公开项目邮箱作为 JSON 字段 `OMNIPASS_CONTACT_EMAIL` 写入本机根目录的 `.omnipass-contact.json`，权限设为仅本人读写。在对应的 Flutter 构建命令中显式附加 `--dart-define-from-file=.omnipass-contact.json`。该文件受 Git 忽略，只应保存允许进入二进制的公开地址。不要写入口令或令牌。

### 隔离构建与交付检查

在独立构建账户的中性临时目录解压源码。将 `PUB_CACHE` 指向该目录下的全新缓存，再执行依赖恢复与代码生成。避免把真实用户名、私人文稿目录、凭据或个人路径带入编译。插件和 Dart 生成代码可能保留中性构建路径。

编译后使用 `python3 tool/artifact_guard.py <安装包路径>` 检查 APK、macOS 应用目录或 ZIP。工具拒绝常见个人目录、私钥和数据库痕迹，不修改已签名文件。官方打包脚本还会检查交付说明，失败时应更换中性环境重新构建。不得直接修改已签名产物。自动扫描无法替代对素材、第三方许可和真实分发范围的人工核对。

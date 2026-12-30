# OmniPass 交付与覆盖安装

[开发导航](../README.md) · [构建指南](BUILD_GUIDE.md) · [版本变化](../../CHANGELOG.md)

OmniPass 是本地 Flutter 应用。**build 95（1.0.0+95，schema v23）** 已生成两个 Android APK 和 macOS 通用 ZIP。Mac 和 Android ARM64 已覆盖安装。Mac 启动观察结束后曾出现进程更替，原因待查。iOS 仅有历史探索性编译记录，Windows 延期。

## 构建前

从项目根目录执行以下步骤，具体工具链及专项检查见[构建指南](BUILD_GUIDE.md)。

```bash
# 首次检出时补齐两个空资源目录，避免占位文件进入安装包
mkdir -p assets/icons assets/images
flutter pub get --enforce-lockfile
dart run build_runner build --build-filter=lib/database/app_database.g.dart
python3 tool/verify_test.py
./tool/verify.sh
```

记录源码提交、工作区状态、构建号和测试结果。远端 CI 需要独立的运行证据。

## 内测包

1. Android 使用 `./tool/build-release.sh --no-pub` 分 ABI 构建。发布签名与已有安装保持一致，缺失时不得用 debug 签名替代。macOS 使用 `FLUTTER_SWIFT_PACKAGE_MANAGER=0 flutter build macos --release --no-pub`。build 95 使用 ad-hoc 内测签名，未做 Developer ID 公证。
2. 将 ARMv7、ARM64、macOS ZIP 和说明文件放入独立暂存目录，按[发布工具](../../tool/package-release.py)要求命名。工具读取 `pubspec.yaml` 的版本及构建号，参数为 `--aapt` 指定的 Android SDK 工具路径与暂存目录。工具核对包名、架构、版本、签名及文件哈希。
3. 发布目录为 `releases/v<版本>-build<构建号>/`，含 `BUILD-INFO.txt`、`SHA256SUMS` 和内测说明。`releases/.published-builds/` 保存构建号与产物的绑定记录。交付内容发生变化时使用新构建号。
4. 覆盖安装前核对当前版本和数据备份，保留旧程序及恢复依据。安装后核对实际应用版本、签名、进程及主窗口，区分进程查询错误、正常退出和崩溃。各设备分别记录安装结果，未连接的设备保持待验。

## 数据与认证

- [加密数据库备份](../架构/DATABASE.md)只支持持有原密钥的本机恢复。恢复过程协调连接、验证和会话清理。原钥丢失后，登录密码和恢复码无法解密快照。
- 换机用当前账户的版本化 **JSON 文件**。文件含权益、条目、流水及已删除记录，排除账户凭证、权益凭据表和密钥。**CSV 文件及剪贴板**提供有损摘要，设置页不提供 CSV 导回。两种格式都可能包含明文个人信息。
- 冷启动要分别检查本机免密恢复、每次打开要求密码、退出后失效及凭据变更。已配置恢复码的账户需要验码，无码老账户保留本地兼容路径。PIN/应用锁已移除，设备互信继续暂停。
- 通知送达、原生密钥库故障、断电和低磁盘按实际验证结果记录。自动化回归、安装包签名与真机运行覆盖不同问题。

## 历史版本说明

早期部署文档中的 schema v15 基线和 schema v17 未集成候选都属于旧阶段。A10 已按审计阻断整改，相关范围见[历史积分对账](../审计/A10积分显式对账.md)。

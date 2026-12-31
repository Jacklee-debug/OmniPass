<p align="center">
  <img src="assets/brand/approved-2026-10-26/omnipass-app-icon-256.png" alt="OmniPass 图标" width="84">
</p>

# OmniPass 权益簿

在手机和电脑上管理会员、储值卡、次卡、积分和订阅。打开一条权益，就能看到**还剩多少、何时到期、实际花了多少钱**。

[版本变化](CHANGELOG.md) · [构建指南](docs/开发/BUILD_GUIDE.md) · [贡献指南](CONTRIBUTING.md) · [隐私说明](PRIVACY.md) · [安全反馈](SECURITY.md)

**[v1.0.0](https://github.com/Jacklee-debug/OmniPass/releases/tag/v1.0.0) 已发布纯源码，数据库 schema v23。** 本次发布不附安装包。源码包含内测交付后的隐私和工程调整。朋友内测版 1.0.0+95 继续冻结，安装包由邀请人私下提供。

## 可以记录什么

| 场景 | 在权益簿中如何记录 |
|---|---|
| 健身课买了 12 次，还剩 8 次 | 分别记录总次数和剩余次数，每次使用后更新余量 |
| 为 API 账户预存 100 元，还剩 60 元 | 在储值预存卡中记录余额，充值、消费与实付分开核对 |
| 年费约定 199 元，活动实付 179 元 | 保留约定价，在本次支付事件上记录实付。未知金额留空 |
| 同一家商户持有多张卡 | 每张卡独立保存条目和期限，商户模板用于新建时预填 |

<p align="center">
  <img src="test/goldens/merchant_list_phone.png" width="29%" alt="商户管理与新增入口">
  <img src="test/goldens/deepseek_detail_phone.png" width="29%" alt="储值预存卡的可用余额和条目">
  <img src="test/goldens/quota_change_phone.png" width="29%" alt="加购额度前后数量与本次实付">
</p>

以上为[界面测试](test/visual_acceptance_test.dart)中的模拟数据，依次展示商户管理、余额详情和额度变动。

## 试用与数据保护

| 平台 | build 95 验证范围 |
|---|---|
| Android | ARM64 在 OPPO PJG110 上验证了覆盖安装、启动及新增表单。ARMv7 仅校验构建产物 |
| macOS | Apple Silicon 验证了覆盖安装、启动及新增表单。Intel 仅校验构建产物。内测签名未公证 |
| iOS、Windows | 保留工程文件，本次不提供安装包或真机验收结论 |

Mac 在启动观察结束后的窗口切换期间出现过进程更替，原因待查。反馈时请附发生时间和当时的操作。

- 升级前先备份，保留旧应用并覆盖安装。初次试用建议使用虚构资料，妥善保存恢复码。
- 数据按本地账户隔离，设备互信暂停，手机和电脑不会自动同步。到期提醒取决于系统通知权限。
- 整库快照依赖本机原密钥，恢复影响本机全部账户。换机请使用当前账户的 JSON 迁移文件。CSV 仅供查看。
- JSON 和 CSV 都可能包含明文个人数据。公开反馈请勿附带真实账目、凭据、日志或备份。

## 从源码开始

在项目根目录执行以下命令。使用 Flutter 3.44.6 stable、自带的 Dart、Python 3 和 Bash。Android 编译需要 JDK 17 和 Android SDK，macOS 编译需要 Xcode 和相应原生工具链。

```bash
mkdir -p assets/icons assets/images
flutter pub get --enforce-lockfile
dart run build_runner build --build-filter=lib/database/app_database.g.dart
python3 tool/verify_test.py
./tool/verify.sh
```

验证脚本先检查源码中的敏感信息，再运行静态分析和串行业务测试。界面基准图另行比较，具体命令见[构建与验证](docs/开发/BUILD_GUIDE.md)。远端 CI 的配置见 [GitHub Actions](.github/workflows/ci.yml)，本地验证结果仅适用于对应环境。

按目标平台选择调试构建命令。调试包可能含本机路径，仅供本人验证。CI 只做检查和编译，不上传安装包。独立签名、项目联系渠道和交付隐私检查见[构建指南](docs/开发/BUILD_GUIDE.md)。

```bash
flutter build apk --debug --no-pub
FLUTTER_SWIFT_PACKAGE_MANAGER=0 flutter build macos --debug --no-pub
```

数据库使用 `sqlite3mc`。请保留 `pubspec.lock` 和原生加密配置，在隔离环境使用合成数据验证调试包。

## 代码与文档

| 入口 | 负责内容 |
|---|---|
| [lib/app](lib/app) · [lib/features](lib/features) | 路由、页面、表单与交互 |
| [lib/core](lib/core) · [lib/services](lib/services) | 计量与状态规则、业务写入、提醒、备份和迁移 |
| [lib/database](lib/database) | Drift 数据表、迁移与事务。参阅[数据字典](docs/架构/DATABASE.md)和[本地存储与账户恢复](docs/架构/本地存储与账户恢复.md) |
| [test](test) · [tool](tool) | 回归测试、界面基准、验证与打包工具 |
| [文档导航](docs/README.md) | 架构、开发、测试及版本记录 |

## 参与协作

项目由 Codex 主导开发，维护者决定合并和发布。GitHub Copilot 仅作备用，未经维护者本人针对当前任务明确授权不得调用，包括只读审查。

请先阅读[项目协作规则](AGENTS.md)、[任务认领与交接流程](CONTRIBUTING.md)和 [AI 协作规范](docs/开发/AI协作规范.md)。

请遵守[社区行为准则](CODE_OF_CONDUCT.md)。当前优先处理可复现的问题，暂不扩充功能。涉及账户隔离、数据丢失或隐私泄露时，请按[安全反馈说明](SECURITY.md)私下联系维护者。

项目代码采用 [MIT License](LICENSE)。依赖及素材范围见[第三方声明](THIRD_PARTY_NOTICES.md)。

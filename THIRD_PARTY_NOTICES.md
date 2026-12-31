# 第三方依赖与素材核对

本清单适用于 OmniPass 1.0.0+95 的源码。OmniPass 自有代码采用 [MIT](LICENSE)。第三方代码和素材保留各自的许可及版权声明。

## Flutter 工程模板和图片

| 来源 | 仓库中的使用范围 | 随源码附带的上游许可 |
|---|---|---|
| [Flutter SDK 3.44.6 工程模板](https://github.com/flutter/flutter/tree/3.44.6/packages/flutter_tools/templates/app) | `android/`、`ios/`、`macos/` 和 `windows/` 下由 Flutter 生成的工程配置、平台入口和原生窗口代码，包括在模板基础上修改的部分 | [Flutter SDK 许可原文](licenses/Flutter-SDK.txt) |
| [flutter_template_images 5.0.0](https://pub.dev/packages/flutter_template_images/versions/5.0.0) | [iOS 启动图目录](ios/Runner/Assets.xcassets/LaunchImage.imageset) 中的 `LaunchImage.png`、`LaunchImage@2x.png` 和 `LaunchImage@3x.png` 透明占位图 | [模板图片许可原文](licenses/flutter_template_images.txt) |

`flutter_template_images` 是 Flutter 工具使用的模板资源包。下方的应用依赖清单按应用锁文件统计，未单列这个工具依赖。更新 Flutter 或重新生成平台工程时，请一并核对两组模板的来源及许可。

## Dart 和 Flutter

[依赖清单](docs/发布/依赖许可证清单-build95.tsv)按锁文件列出 137 个包（不含应用本身），记录包名、版本、依赖图范围、许可文本特征、来源和文件 SHA-256。运行依赖图可达 94 个包，另有 43 个开发依赖。图上的可达性不能说明特定平台最终链接了哪些代码。

- 使用干净检出的 `pubspec.lock`、`.dart_tool/package_graph.json` 和 `package_config.json` 确定版本与目录。135 个包提供本地许可文件，另两个 SDK 包 `flutter_test` 和 `flutter_web_plugins` 引用 Flutter SDK 的 LICENSE。
- 许可文本分类仅供查找。特别保留 `sky_engine` 的组合声明、`file_selector_android` 的多段许可及 `dbus` 的 MPL 2.0 文本。对应原文取自各包的 LICENSE，升级依赖后需重新核对。
- 两个 Android 发行 APK 和 macOS 交付 ZIP 内的 Flutter `NOTICES.Z` 都可以解压。三份解压内容一致，SHA-256 为 `9af75166bcb82e8f2b528b1dde7ecdfc89733c28c59c1752c4347fb4c102b92f`。请另外核对原生组件，勿从 Flutter 汇总文本推断所有原生声明都已覆盖。

## 原生依赖和构建工具

- 本轮复核的 `sqlite3` 版本为 3.5.2，使用 SQLite3 Multiple Ciphers 2.5.0。保留[随包 MIT 许可](assets/licenses/SQLite3MultipleCiphers-LICENSE.txt)，对应[上游 2.5.0](https://github.com/utelle/SQLite3MultipleCiphers/blob/v2.5.0/LICENSE)。在应用开源许可页通过 `LicenseRegistry` 独立加载。Flutter 生成的 NOTICES.Z 不自动包含这份单独声明。
- Gradle 9.1.0 Wrapper JAR 含 META-INF/LICENSE，启动脚本保留上游声明。版本和摘要见[官方校验表](https://gradle.org/release-checksums/)。构建环境使用 [Gradle Apache 2.0 许可](https://github.com/gradle/gradle/blob/v9.1.0/LICENSE)。
- Android 的 desugar_jdk_libs、macOS 的 Flutter 插件、SQLite 的传递依赖及各平台系统框架适用各自的条款。分发新二进制前应按实际链接清单核对组件和声明。旧版交付包不随本次源码改动重写。

## 品牌与界面素材

项目维护者允许 [OmniPass 应用图标](assets/brand/approved-2026-10-26/omnipass-app-icon-256.png)及本仓库中的平台尺寸变体随源码公开，允许保留在构建出的应用中。[Windows 应用图标](windows/runner/resources/app_icon.ico)使用同一套 OmniPass 品牌图像。品牌名称用于识别项目。衍生项目请明确标注来源，勿暗示得到官方背书。该说明不转让商标权。

界面测试图由项目自动化测试使用合成数据生成，随源码保留以供文档和回归验证。示例中第三方商户名称及标识归各自权利人所有。Material 图标见[上游许可](https://github.com/google/material-design-icons/blob/master/LICENSE)。内部图标设计稿不随源码分发。

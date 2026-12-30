# 工程约定与隔离验证

[参与协作与报告问题](../../CONTRIBUTING.md) · [构建与验证](BUILD_GUIDE.md) · [安全反馈](../../SECURITY.md)

## 开发环境

```bash
# 首次检出时补齐两个空资源目录，避免占位文件进入安装包
mkdir -p assets/icons assets/images
flutter pub get --enforce-lockfile   # 必须用锁文件，不要顺手升级依赖
dart run build_runner build --build-filter=lib/database/app_database.g.dart          # Drift 代码生成（测试/分析/构建前必需）
```

- Flutter 3.44.6 stable（SDK 自带 Dart），Dart 约束见 `pubspec.yaml`。
- Android 构建需要 Java 17；macOS 构建需要 Xcode。

## 在真实机器上验证 UI（不碰真实数据）

[数据库路径解析](../../lib/core/storage/app_paths.dart)优先选择系统应用支持目录，旧文稿库按迁移和恢复条件处理。调试时可在非 release 构建中指定独立数据库目录。

```bash
flutter build macos --debug
OMNIPASS_QA_DATA_DIR=/tmp/omnipass-qa \
  ./build/macos/Build/Products/Debug/omnipass.app/Contents/MacOS/omnipass
```

- 也可以编译期传 `--dart-define=OMNIPASS_DATA_DIR=/tmp/omnipass-qa`；
- **release 包里这个开关恒为 null**（见 `lib/core/qa_data_dir.dart`），不能借此绕过生产路径；
- 该开关只改变数据库路径。偏好、安全存储与系统通知需单独隔离，使用合成数据验证。

## 验证入口

按[构建指南](BUILD_GUIDE.md)准备依赖、生成 Drift 代码并执行工具自测、统一门禁。门禁已包含 `dart analyze lib test`、串行业务测试（`--concurrency=1`）与敏感扫描，目标是静态分析无问题、测试全部通过。视觉基准单独比较，记录实际验证范围。

## 代码约定

| 主题 | 规则 |
|---|---|
| 分层 | `features/` 只放 UI 与交互；业务规则进 `services/`；纯派生逻辑进 `core/` |
| 数据库 | 改表必须走 `AppDatabase` 迁移（见[数据字典](../架构/DATABASE.md)），禁止在 UI 层拼 SQL |
| 金额 | 新实付和约定价使用整数分（`*_cents`）。条目数量与实付金额分开，保留历史列的兼容语义 |
| 时间 | 到期判定统一用 `AppDateUtils.isExpiredAtDayEnd`（日末口径），不要写 `isBefore(now)` |
| 状态 | 资产状态是**派生**的（`deriveAssetLifecycle`），不要在页面里另写一套判断 |
| 写入 | 会产生业务事实的写操作走 `AssetService` + 可选的 `operationId`（幂等），不要绕过服务层直接写表 |
| 文案 | 用户可见文案用中文短句；不写「扣款」这类银行术语，写「到期前提醒」 |

## 新增一个写入命令时

1. 在 `AssetService` 里加方法，构造 `payload`（只放决定结果的业务字段，不放时间戳/租约）；
2. 用 `_receipts.runOrWrite` 包裹业务写入，`commandType` 用 `域.动作` 命名；
3. 同 ID 同 payload 必须返回原结果，同 ID 异 payload 必须抛 `CommandConflictException`；
4. 补测试：重放、异 payload 拒绝、不传 `operationId` 行为不变。

## 数据库改动

- 只允许**加法**迁移（新列可空、新表、新索引）；破坏性改动必须单独设计。
- 迁移必须在单事务内，失败整体回滚且可重试（`test/a15_crash_and_lowdisk_test.dart` 是这条的验收）。
- 新增 `asset_type` / `item_type` 枚举值时，同步更新导入白名单，否则导出的文件会被自己拒收。

## 契约与测试

请结合[当前架构约束](../架构冻结.md)核对测试。记录规则变化并补充可复现的用例。

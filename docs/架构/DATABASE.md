# OmniPass 数据字典与迁移

[架构约束](../架构冻结.md) · [开发导航](../README.md) · [本地存储与账户恢复](本地存储与账户恢复.md)

build 95 沿用 **schema v23**。表和迁移由 [AppDatabase](../../lib/database/app_database.dart) 及 [trust.drift](../../lib/database/trust.drift) 定义，Drift 生成文件由构建工具维护。应用版本、数据库 schema 和 JSON 格式版本独立演进。

## 一、数据归属

| 数据 | 表或存储 | 归属及用途 |
|---|---|---|
| 本地账户 | `users` | 文本用户 ID，登录密码保存哈希。账户 ID 用于数据归属，当前会话决定是否允许访问 |
| 行业、行业与场景关联、商户 | `platform_category`、`platform_category_asset_type`、`merchants` | `user_id IS NULL` 表示系统预置，非空表示账户自建。商户与所属行业要一起核对可见范围 |
| 权益与条目 | `asset_base`、`asset_items` | 权益有用户 ID，条目同时有用户 ID 和权益 ID。`platform_id` 指向商户。一个权益可有零条或多条条目 |
| 权益扩展 | `asset_points`、`points_batch`、`asset_stored_value`、`asset_subscription` | 经权益限定账户。服务期、订阅约定和历史模型有独立含义 |
| 变动与支付 | `transaction_ledger` | 必须归属权益，可选关联条目。历史流水可能没有条目 ID，按权益筛选账户 |
| 标签 | `tag`、`asset_tag` | 标签属于账户，关联前同时核对标签和权益 |
| 权益凭据 | `asset_credential` | 按账户和权益限定。密码、API Key 通过[凭据服务](../../lib/services/asset_credential_service.dart)使用保险库。权益主表的绑定电话、邮箱、卡号与凭据表分开 |
| 命令、对账、导入 | `command_receipt`、`points_reconciliation_operations`、`asset_transfer_receipts` | 分别处理命令重放、历史对账证据和导入回执。前两者以用户和操作 ID 联合唯一，导入回执以操作 ID 为主键并记录用户 |
| 设备记录 | `device_links`、`trust_*` | 保留历史及安全模型。设备互信继续暂停 |
| 商户模板、常用名、提醒设置 | [目录服务](../../lib/services/equity_catalog_service.dart)、[提醒偏好](../../lib/services/reminder_service.dart) | 偏好键通过 [DatabaseContext](../../lib/services/database_context.dart) 区分数据库空间。偏好文件与 SQLite 各自提交，不具备跨存储原子性 |

## 二、读写字段时的判断

- **分类与名称。** `sub_category` 表示权益类型，`category_id` 表示使用场景，`asset_type` 是内部模型。场景别名由[场景常量](../../lib/core/constants/asset_categories.dart)归一化，例如 `shopping → daily`、`service → tools`。这里的 `service` 是历史场景键，与条目类型的同名键含义不同。
- **数量。** `asset_items.baseline` 是可空的基准，`current` 是非空的当前值，两列均为 REAL。业务含义由条目类型决定，详见下表。已有条目的当前值清空要拦截，显式输入 0 才能清零。服务无需录入数量，存储中的数值占位不参与汇总。
- **来源。** 只有无条目且 `items_authoritative = false` 才可回读旧父值。新增或移入条目会在同一事务中标记父记录，删除最后一条不会清除此标记。`asset_points.legacy_source` 用于辨认历史积分来源，不能用条目是否为空代替。
- **期限。** 跟随权益的条目保存 `term_inherited` 和实际到期日。`expires_at`、`current_period_end`、`next_renew_date` 分别表示条目到期、订阅当期结束和下次续费。独立日期不随普通资料编辑被覆盖。
- **现金。** `tx_type / tx_direction / tx_amount / tx_unit` 表达权益事件。现金性质单看 `cash_direction`，取 `out / in / none / NULL`。实付整数分存入 `paid_amount_cents`，币种存入 `paid_currency`。已知支出按币种统计，`out` 且金额为空计入未知金额笔数，空方向单列待确认。人民币折算使用 `paid_base_cents`，汇率记录在 `fx_rate_micros`。
- **价格。** `agreed_price_cents / agreed_currency` 表示订阅约定。历史 `actual_price`、资产参考成本、余额或到账数量都不能替代实付流水。

## 三、条目类型与字段语义

下表整理[类型清单](../../lib/core/constants/item_types.dart)和[产品字段说明](../../lib/features/settings/presentation/equity_catalog_manage.dart)，用于解释数据。当前字段行为请核对[六界面回归](../../test/equity_six_screens_test.dart)。

| 类型 | 标识 | 基准 | 当前 | 计量单位或特有属性 |
|---|---|---|---|---|
| 余额 | `balance` | 初始储值 | 当前余额 | 元 |
| 次数 | `times` | 总次数 | 剩余次数 | 次 |
| 时长 | `duration` | 总时长 | 剩余时长 | 小时 |
| 张数 | `ticket` | 总张数 | 剩余张数 | 张 |
| 积分 | `points` | 初始积分，可未知 | 当前积分 | 分 |
| 里程 | `mileage` | 初始里程，可未知 | 当前里程 | 里程 |
| 服务权益 | `service` | 不计量 | 不计量 | 存储单位为期，业务看期限、续费周期和自动续费 |
| 信用额度 | `credit` | 授信额度 | 可用额度 | 元，可记录账单日、还款日 |
| 欠款 | `debt` | 初始欠款 | 当前欠款 | 元，可记录还款日 |
| 使用额度 | `usage_quota` | 初始额度，可未知 | 当前可用量，必填 | `Credits` 或 `Token`，各自独立计量 |

使用额度按[非负整数](../../lib/core/constants/item_fields.dart)记录。初始额度未知时留空，当前可用量为零表示已用完。创建后不能切换单位或改成其他类型。API 预存款按余额记录，使用额度不计入金额合计。

历史 `membership`、`miles`、`credits` 在部分读取路径分别兼容服务、里程、信用额度。`credits` 是历史类型标识，`Credits` 是使用额度的计量单位。不要据此改写原条目或假定所有输入入口都能处理旧键。数值边界见[数量规则](../../lib/core/constants/asset_quantity.dart)，余额和欠款的当前值允许带符号。

## 四、物理存储与交换边界

1. [路径解析](../../lib/core/storage/app_paths.dart)优先使用应用支持目录下的 `OmniPass/omnipass.db`。文稿目录下的旧库可能因 WAL、日志或恢复标记继续原位使用。以选库逻辑为准，不能按文件名清理。
2. [整库加密](../../lib/core/security/database_encryption_service.dart)使用 sqlite3mc 和安全存储中的独立密钥。登录密码、恢复码和保险库主密码都不能替代整库密钥。[加密备份](../../lib/services/backup_service.dart)不携钥，恢复使用本机原钥，并协调关闭、验证、重开和清会话。候选验证、回滚和收尾失败有不同的保留路径。
3. [业务 JSON](../../lib/services/asset_service_io.dart)按当前账户和表白名单迁移，包含已删除权益历史、条目、流水、标签、所需字典及对账证据。排除用户、权益凭据表、设备、密钥及内部命令和导入回执。主表绑定信息仍可能包含隐私。文件导出使用[版本 2](../../lib/services/asset_transfer_export.dart)，导入代码识别格式 1、2 和来源 schema 12 至 23，仍须通过结构与关联校验。
4. [设置页](../../lib/features/settings/presentation/settings_page_dialogs.dart)提供 CSV 文件及剪贴板摘要，用户界面仅提供 JSON 迁移导入。服务层仍保留 CSV 解析代码。两种导出均为明文。

## 五、迁移检查点

| 版本 | 相关变化 |
|---|---|
| v9–v13 | 引入条目与基准、当前双值，之后补偿旧品种和部分积分迁移。v13 持久化条目来源标记，不猜测历史零值的成因 |
| v14–v17 | 独立对账记录、互信安全表、导入回执、字典归属 |
| v18–v20 | 现金事实、订阅约定价、命令回执、商户联系字段、权益凭据和人民币折算 |
| v21–v23 | 期限继承、商户地域、订阅约定币种与积分历史来源。旧约定币种保持未知，旧积分来源保留历史核对资格 |

涉及结构变化时，同时核对[迁移前备份](../../lib/core/security/pre_migration_backup.dart)、[候选库验证](../../lib/database/database_verification.dart)、[加密暂存](../../lib/services/asset_transfer_stage.dart)、旧版 JSON 缺列补值和嵌套对账快照。相关回归入口包括[升级](../../test/audit_migration_regression_test.dart)、[导入导出往返](../../test/data10_v2_export_roundtrip_test.dart)和[恢复协调](../../test/backup_restore_coordination_test.dart)。

# LiveStore 最终架构决策一致性复核报告

> 审计基线：`d51302b71817049cfed6849dce3c5a6cd822ce99`（2026-12-08，Phase 3 Wave L 的 L3 设计提交；L3 实现 agent 并行工作中，HEAD 可能继续前进）
> 审计日期：2026-12-08
> 审计性质：只读复核，不改业务代码、不删实现、不动构建配置。本报告是唯一产出文件。
>
> 准绳（最终产品决策，不得修改或重新讨论）：
>
> 1. **网络架构：通用本地回环**——不绑定 Loon、LocalDevVPN 或任何特定 VPN/代理软件；用户可用任意能提供所需本地回环连接的网络工具；用户只需在 LiveStore 中配置对应的本地回环 IP；不得将 10.7.0.1 等具体地址写死；应提供地址配置、连通性检测、连接状态反馈和错误处理；不得擅自改为仅支持某个 VPN 的专属接口；不得擅自将 Native Network 作为替代架构或强制依赖。
> 2. **数据策略：全新安装，不迁移**——不迁移旧 SideStore 和 LiveContainer 的数据库；不迁移旧 App 的配置、账户、证书或其他用户数据；新 LiveStore 按全新安装处理，用户重新登录、重新配置；新 App 自身必须具备完整的数据持久化能力；不得因为不迁移旧数据而省略新 App 的数据库、配置存储或必要的数据初始化。

## 状态定义

- **Implemented**：代码已实际实现（执行代码存在，不只是接口或注释）。
- **Partial**：部分实现（部分执行代码存在，关键链路缺失或未接线）。
- **Missing**：尚未实现（只有接口/类型/注释，或完全没有）。
- **Verified**：有实际测试证据验证（CI 绿 run 或通过的单元测试；只写“编译通过”不算）。

判断依据是可执行代码本身，不是注释和文档的说法；注释、文档与代码不一致时，以代码为准并记为文档问题。接口定义、空实现、Mock 或仅通过静态检查的代码，一律不认定为功能已完成。

---

## 1. 检查范围及检查方法

### 1.1 检查范围

| 领域 | 文件/目录 |
|---|---|
| 网络层 | `Network/`（4 文件）、`Services/DeviceService.swift`、`Services/InstallationServiceImpl.swift`（设备步）、`Features/NetworkCenter/NetworkCenterStore.swift`、`Services/RefreshService.swift`（`directLoopback` 枚举值）、`App/LiveStoreAutomationService.swift`（`queryNetworkStatus`、深链） |
| 配置模型 | `Core/Configuration.swift`（全部键与默认值）、`Resources/Info.plist`、`Resources/LiveStore.entitlements`、`xcconfigs/` |
| 路由逻辑 | `App/Navigation/AppRouter.swift`（URL scheme 分发） |
| 启动流程 | `App/main.swift`、`App/LiveStoreApp.swift`、`App/AppDelegate.swift`、`App/SceneLifecycle.swift`、`App/DependencyContainer.swift`、`App/ContentRootView.swift`、`Features/RuntimeManager/RuntimeManagerStoreImpl.swift`（`handleLaunchEntry`） |
| 数据层 | `Core/Database/DatabaseStack.swift`、`Core/Database/MigrationRunner.swift`、`Core/Database/LiveStore.xcdatamodeld/`（v1/v2 模型）、`Core/Configuration.swift`、`Core/PersistentTaskManager.swift`、`Signing/KeychainCertificateStore.swift`、`Runtime/KeychainGroupRegistry.swift`、`Runtime/RuntimePaths.swift`、`Runtime/ContainerServiceImpl.swift` |
| 文档 | `README.md`、`docs/ARCHITECTURE.md`、`docs/FEATURE_MAPPING.md`、`docs/PHASE2_PLAN.md`、`docs/PHASE3_PLAN.md`、`docs/UI_SKELETON.md`、`refactor/phase0/DATA_MIGRATION_PLAN.md`（goal 工作区） |
| 测试证据 | `Tests/` 全仓（`LiveStoreTests.swift`、`SigningTests.swift`、`InstallationTests.swift`、`RuntimeTests.swift`、`RuntimeManagerStoreTests.swift`、`SecureInstallTests.swift`）、`scripts/validate.py`（83 项，实测全过） |

### 1.2 检查方法

1. 全仓 grep：`10.7.0.1`、Loon/LocalDevVPN（不分大小写）、Native 网络相关词、`LegacyStoreReader`/`LegacyAltStore`/`MigrationSteps`/`MigrationTests`、`com.kdt.livecontainer`、旧 App Group/钥匙串组、`SideStore.sqlite`/`AltStore.sqlite`、`suiteName`、`minimuxer`、`runIfNeeded`/`migrationRunner` 调用点、`ensureAppGroupPaths` 调用点、`NetworkProvider`/`LoopbackProvider`/`HealthCheckService` 的遵循者。
2. 逐文件读：上述范围内的全部网络接口文件、配置模型、数据库栈、迁移执行器、启动入口、DI 容器、深链处理、模型文件。
3. 对照已记录的决定：`refactor/DECISIONS.md`（D-01、D-02、D-10、D-12）与 `refactor/PROGRESS.md`（各阶段提交与状态）。
4. 测试证据核对：`Tests/` 目录清单 + 相关测试方法名 + `scripts/validate.py` 实测运行（83 通过，0 失败）。
5. L3 实现 agent 并行工作中：审计期间未发现其改动影响本报告结论（基线 HEAD 已锁定在上方）。

### 1.3 结论总览

| 决策 | 总体结论 |
|---|---|
| 网络：通用本地回环 | **接口层合规，执行层缺失**。通用回环接口设计正确、无工具绑定、无 Native 残留；但 Phase 4 尚未开始，网络层没有任何真实实现：回环 IP 无配置入口、无连通性检测、无状态反馈。10.7.0.1 只以“可改默认值”形式存在于配置层，连接路径里没有写死（因为尚无连接路径）。 |
| 数据：全新安装，不迁移 | **基本合规，有两处接线缺口**。旧数据读取路径已删干净，新库/新配置/新 Keychain 完整；但 `MigrationRunner.runIfNeeded()` 在生产代码中从未被调用，`RuntimePaths.ensureAppGroupPaths()` 在生产代码中从未被调用，启动数据初始化序列不完整；另有版本账本不一致（见 §3.3）。 |
| 文档一致性 | **不合格**。`README.md` 与 `docs/ARCHITECTURE.md` §9 仍有与 D-12 直接冲突的迁移描述；多处 Phase 1 时期的过时表述未更新。必须修复的问题见 §6。 |

---

## 2. 网络架构实际实现情况

### 2.1 总表

| 要求 | 状态 | 证据 |
|---|---|---|
| 通用回环接口，不绑定具体回环工具 | Implemented（接口层） | `Network/NetworkProvider.swift`、`Network/LoopbackProvider.swift`、`Network/LoopbackProviderManager.swift`；全文 grep 仅 1 处 Loon 提及，且只在注释中（见 §2.2） |
| 回环 IP 可配置（配置层） | Implemented（存储层）/ Missing（界面层） | `Core/Configuration.swift:123-137` 读写访问器存在；但全仓无任何 UI 引用这些键，设置页无连接配置页（见 §2.4） |
| 10.7.0.1 不写死 | Implemented（见 §2.3 的区分） | 仅作配置层默认值；连接路径中无该地址（尚无连接路径） |
| 连通性检测（`isLoopbackReady`） | Missing | 只有协议方法，无实现、无调用、无测试 |
| 连接状态反馈（`healthCheck` / NetworkCenter 快照） | Missing | 只有协议与快照值类型，无实现；`UI/Views/HealthView.swift` 为占位 pending 行 |
| 错误处理 | Partial | `NetworkError` 枚举存在；缺失依赖时显式报错（见 §2.5）；但无真实连接路径的错误处理 |
| 不建 Native Network / 无替代路径 | Implemented | 全仓无 Native 网络 Provider；`native` 一词只出现在 `LCMultitaskMode` 窗口模式语境（见 §2.6） |
| minimuxer 接入 | Missing | 来源未定（Phase 4 前置开放问题）；只有配置键，无实现 |

### 2.2 接口层：通用设计正确，无工具绑定

- `Network/NetworkProvider.swift:83`：`NetworkProvider` 协议（`identifier` / `connect` / `disconnect` / `healthCheck` / `execute`），注释明文“网络只走回环（通用回环接口）；不建 Native Provider”。
- `Network/LoopbackProvider.swift:60`：`LoopbackProvider` 协议（`loopbackEndpoint` 可读写、`overridePeerIP`、`excludedPeerIPs`、`isLoopbackReady(timeout:)`、`updateEndpoint(_:)`）。
- `Network/LoopbackProviderManager.swift`：`LoopbackProviderManager` 协议（注册描述符、切换保留任务状态、不在任务执行中切断连接、切换失败保持旧 Provider）。
- `Network/HealthCheck.swift`：`HealthCheckService` 协议（`runHealthCheck` / `checkItem` / `evaluateOverallHealth`），检查项 net / vpn / ipsec / ping / pairing 为核心，ddi / jit 只展示。
- **Loon 提及**：全仓 grep（除 vendored `litehook` 子模块与 `refactor/phase0/` 归档文档外）只有 1 处：`Network/LoopbackProvider.swift:59` 注释“（Loon 为当前实现，Phase 4 接入）只在注释里提及，不进入接口与实现约定”。无任何 Loon 专属逻辑进入接口或实现。LocalDevVPN 在代码中 0 处提及。
- **观察（P3，见 §4.6）**：同一文件的注释称“Loon 为当前实现”——按 D-01，Loon 只是当前设备上使用的工具、可替换；在通用接口文件里把它写成“当前实现”措辞不当，建议改写。

### 2.3 10.7.0.1：只作可改默认值，未写死进连接路径

全仓 grep `10.7.0.1`（除 `litehook` 子模块外）命中如下，逐项定性：

| 位置 | 内容 | 定性 |
|---|---|---|
| `Network/LoopbackProvider.swift:26` | `LoopbackEndpoint.default = LoopbackEndpoint(host: "10.7.0.1", port: 49152)` | 配置层默认值，可改 |
| `Network/LoopbackProvider.swift:29` | `init(host: String = "10.7.0.1", port: Int = 49152)` | 配置层默认值，可改 |
| `Core/Configuration.swift:137` | `remoteServerIp` 默认 `"10.7.0.1"` | 配置层默认值，可改（见下） |
| `Core/Configuration.swift:123` | `tunnelOverridePeerIp` 注释“用户现设为 `10.7.0.1`”；默认值为空串 `""` | 注释提及用户现值；默认值为空，不写死 |
| `Tests/LiveStoreTests/LiveStoreTests.swift:104-111, 137` | 测试写入/断言 `10.7.0.1` | 测试冻结默认值（见下） |
| `docs/ARCHITECTURE.md:239`、`docs/FEATURE_MAPPING.md:222` | 文档提及默认地址 | 文档，与 §4 的文档问题合并 |

**结论**：没有一处把 10.7.0.1 写进连接逻辑——因为目前根本不存在连接逻辑（§2.7）。两个需要注意的点：

1. `Configuration.remoteServerIp` 的 `10.7.0.1` 默认值被测试冻结（`testConfigurationDefaults`，`Tests/LiveStoreTests/LiveStoreTests.swift:137` 断言 `remoteServerIp == "10.7.0.1"`）。默认值本身可改（有 setter），符合“可改的默认值”；但 Phase 4 实现连接路径时必须从 `Configuration` 读取端点，不得在代码里另写字面量回退；且该默认值的存在应在 Phase 4 评审时再确认一次（base 里 `RemoteServerIp` 是无 override 时的回退地址）。
2. `LoopbackEndpoint.default` 同样被 `NetworkCenterSnapshot` 的初始化默认值引用（`Features/NetworkCenter/NetworkCenterStore.swift:48`），只是值类型的默认快照，无连接行为。

### 2.4 回环 IP 配置入口：存储层有，界面层无（Missing）

- 存储层：`Core/Configuration.swift` 提供 `tunnelOverridePeerIp`（默认 `""`）、`remoteServerIp`（默认 `10.7.0.1`）、`excludedPeerIPs`（默认 `[]`）、`wireGuardServerHost`/`wireGuardServerPort`、`useLocalVPN`、`minimuxerGatewayBackend` 的读写访问器。**Implemented（存储）**。
- 界面层：全仓 grep，`UI/` 与 `Features/` 中没有任何文件引用 `tunnelOverridePeerIp` / `remoteServerIp` / `excludedPeerIPs` / `loopbackEndpoint`。`UI/Views/SettingsView.swift` 只有容器设置 / 签名设置两个大分类；`UI/Views/CategoryDetailView.swift` 的 14 种子分类（cert / renew / multi / jit / appearance / silent / storage / dev / account / autorefresh / tech / beta / advanced / diag）中没有任何一个是连接配置页，其全文 grep（Tunnel / RemoteServer / endpoint / Peer / WireGuard / VPN / 回环 / loopback / minimuxer）0 命中。
- 功能映射表自认：`docs/FEATURE_MAPPING.md:72`“连接配置页（对端 IP / 远端服务器 / WireGuard / 是否用本地 VPN）”状态为 **Pending**。
- **结论**：最终决策要求的“用户只需在 LiveStore 中配置对应的本地回环 IP”目前无法做到——配置无处可改。**Missing**（Phase 7 真实界面范围，但必须列入修复计划，见 §6 P1-4）。

### 2.5 错误处理：缺失依赖时显式报错，无静默成功（Partial）

- `Network/NetworkProvider.swift:69-78`：`NetworkError` 枚举（`connectionFailed` / `loopbackUnreachable` / `requestTimedOut` / `invalidResponse` / `notConnected`）存在。
- `Services/InstallationServiceImpl.swift:560`：无 Provider 时抛 `AppError.network(reason: "设备安装需要 Phase 4 设备层：当前没有可用的设备连接（NetworkProvider），无法把已签名 IPA 安装到设备。请连接设备后重试；本次安装未记录为成功。")`；`:598` 验证步同款显式报错。**Implemented（缺失依赖的显式失败路径）**。
- `App/LiveStoreAutomationService.swift:538-545`：`queryNetworkStatus()` 在 `networkProvider == nil` 时抛“网络服务尚未接线，无法查询网络状态。”**Implemented（同款）**。
- 但真实连接路径上的错误处理（连接失败、探针失败、超时、重试）**Missing**——没有连接路径可供处理。
- 深链 `enable-jit`：`App/LiveStoreAutomationService.swift:407` 明确拒绝（记日志“深链暂不支持（对应服务尚未落地）”，返回 false），与 D-10 衍生决定一致，不属于网络问题。

### 2.6 Native Network：无残留、无替代路径（Implemented）

- 全仓 grep `Native.*[Nn]etwork` / `NativeNetwork`：除 `Network/NetworkProvider.swift:5` 注释“不建 Native Provider”（禁令本身）外 0 命中。
- `native` 一词在代码中的其他出现均为 `LCMultitaskMode` 多任务窗口模式（`Runtime/MultitaskService.swift` 注释已写明与网络无关；`docs/FEATURE_MAPPING.md:283` 同款说明），与已取消的网络 Native 无关。
- `docs/PHASE3_PLAN.md:291` 明确 Phase 4 为“loopback-only network; D-02, no Native”。

### 2.7 网络层总体：接口已立，实现全缺（Missing）

- 全仓 grep：**没有任何类型遵循 `NetworkProvider` / `LoopbackProvider` / `HealthCheckService`**（生产代码中 0 个实现）。`DependencyContainer.makeDefault()` 两处传 `networkProvider: nil`（`App/DependencyContainer.swift:126` 安装服务、` :161` 自动化服务），注释诚实说明“设备网络 Provider 尚无 Phase 2 实现（Phase 4 接线）”。
- `Services/DeviceService.swift`、`Features/NetworkCenter/NetworkCenterStore.swift` 均为 Phase 1 协议文件，无实现。
- `Tests/` 中无任何网络测试文件（见 §5.2）。
- **结论**：网络架构在“设计合规”上成立，在“功能实现”上整体为 **Missing**。这是计划内的缺口（Phase 4 尚未开始），不是违规；但报告必须如实标 Missing，不得因接口写得好就标 Implemented。Phase 4 的前置开放问题仍是 minimuxer 来源未定（`refactor/PROGRESS.md` Phase 4 一节：replycore/minimuxer fork、内嵌包迁移、还是上游依赖；不得丢失缓存对端、NWConnection 探针、去 Wi-Fi 门等 fork 改动）。

### 2.8 潜在耦合观察：WireGuard 专属配置键（P2）

`Core/Configuration.swift:141-158` 保留 base `ConnectionConfig` 的 WireGuard 专属键：`wireGuardServerHost`（默认 `127.0.0.1`）、`wireGuardServerPort`（默认 51820）、`useLocalVPN`（默认 true）、`enableEMPforWireguard`。除测试外全仓无任何代码读取它们（grep 0 命中，不含 `Configuration.swift` 本身与测试）。

- 目前不构成绑定（无代码路径使用），不记为违规。
- 但 Phase 4 若照抄 base 的连接配置页，会把 WireGuard 当成回环机制的一部分，与“不绑定任何特定 VPN/代理软件”的最终决策冲突。Phase 4 必须先定：这些键要么泛化为通用后端描述，要么明确标注为“可选后端之一、非回环机制本身”，不得默认启用。

---

## 3. 数据初始化及持久化实际实现情况

### 3.1 总表

| 要求 | 状态 | 证据 |
|---|---|---|
| 不读旧库、不搬旧格式、不导入旧数据 | Verified（grep + 代码核查） | 旧迁移代码已删；无旧库/旧 suite/旧钥匙串组引用（见 §3.2） |
| 新库持久化（Core Data） | Implemented | `Core/Database/DatabaseStack.swift`；新库 `Database/LiveStore.sqlite`，新 App Group |
| 配置存储 | Implemented | `Core/Configuration.swift`；只用新 suite |
| 证书只走统一 Keychain | Implemented | `Signing/KeychainCertificateStore.swift`；无明文证书访问器 |
| 任务持久化 | Implemented | `Core/PersistentTaskManager.swift`（App Group `Tasks/`） |
| 启动数据初始化序列 | Partial | DB 初始化在 DI 中发生；但 `MigrationRunner.runIfNeeded()` 与 `RuntimePaths.ensureAppGroupPaths()` 在生产代码中均无调用（见 §3.3） |
| 模型版本账本 | Partial | `currentVersion = 2` 与默认步骤只到版本 1 不一致（见 §3.3） |
| 数据库不可用时显性提示 | Implemented | `App/ContentRootView.swift:17-18, 35-38` 数据库不可用横幅 |

### 3.2 旧数据读取路径：已删干净（Verified）

逐项核查（grep + 代码阅读）：

1. **旧迁移代码**：`LegacyStoreReader`、`LegacyAltStore.xcdatamodeld`、`MigrationSteps`、`LegacyDataMigrator`、`MigrationTests` 在新仓库中 0 命中。`MigrationRunner` 的默认步骤只剩 1→1 空步骤（`Core/Database/MigrationRunner.swift:119-121`）。与 `refactor/PROGRESS.md` Phase 2 记录（提交 `0e5d696` 删除）一致。
2. **旧库文件**：`SideStore.sqlite` / `AltStore.sqlite` 全仓只出现在 `Core/Database/DatabaseStack.swift:10` 的注释中（说明新库与 base 的旧库同目录、不同文件名），无任何代码打开、读取、复制旧库文件。
3. **旧 App Group / 旧 Keychain 组**：全仓 grep `com.kdt` / `group.com.livecontainer` / 旧钥匙串组 0 命中（生产代码与配置）。`Resources/LiveStore.entitlements` 的 129 个钥匙串组全部是新标识（`com.nicsrvdev.livestore.shared[.0–.127]` + `com.livestore.app`）；App Group 只有 `group.com.nicsrvdev.livestore`（`Resources/Info.plist:9`、`xcconfigs/Global.xcconfig`）。
4. **UserDefaults suite**：除测试外，全仓 `UserDefaults(suiteName:)` 只出现在 `Core/Configuration.swift:115`（新 App Group）。vendored 代码中的 `_initWithSuiteName:` 是私有头声明，无调用点传入旧 suite。
5. **启动流程**：`App/main.swift`（访客启动检查 → `LiveStoreApp.main()`）、`App/LiveStoreApp.swift`（DI 容器 + 保活安装 + `handleLaunchEntry`）、`App/AppDelegate.swift`（生命周期转发 + URL 分发）、`App/SceneLifecycle.swift`（事件转发，后台 fetch 明确报 `.noData`）——均无旧数据读取；`Features/RuntimeManager/RuntimeManagerStoreImpl.swift:90` 的 `handleLaunchEntry` 只读本 App 的 `selected` 入口记录与 `error` 键。
6. **`refactor/phase0/DATA_MIGRATION_PLAN.md`**：顶部已有作废头（D-12，2026-12-08），正文 §7 open item 3（Native 定义）已划掉注明（行 313）。留档不删，符合 D-12 的处置。

**结论**：D-12 在代码层已落实，无意外读取或导入旧 App 数据的路径。**Verified**——依据是全仓 grep 0 命中 + 逐文件核查 + `0e5d696` 删除提交记录（`refactor/PROGRESS.md`）。

### 3.3 启动数据初始化：两处接线缺口（Partial）

**缺口 A：`MigrationRunner.runIfNeeded()` 从未在生产代码中被调用。**

- `MigrationRunner` 在 `App/DependencyContainer.swift:103` 创建（`databaseStack.map { MigrationRunner(stack: $0) }`），并作为属性持有（`:30, :184, :209, :231`）。
- 全仓 grep `runIfNeeded`：唯一调用点是测试 `Tests/LiveStoreTests/LiveStoreTests.swift:168, 172`（`testMigrationRunnerAppliesIdentityStepOnce`）。生产代码 0 调用。
- 后果：全新安装首次启动时，`MigrationRecord` 永远不写入，版本账本为空；1→1 空步骤的“执行 → 记录 → 跳过已应用”闭环只在测试里跑过，生产启动序列里不存在。现阶段无功能损害（空步骤本身不搬运任何数据），但“数据初始化”在启动流程里没有显性步骤，与 `docs/ARCHITECTURE.md` §5 的 DI 表设计（`migrationRunner` 应参与启动）不符。

**缺口 B：版本账本与模型版本不一致。**

- `Core/Database/MigrationRunner.swift:54`：`currentVersion = 2`。
- `Core/Database/MigrationRunner.swift:119-121`：`defaultSteps()` 只含 `IdentityMigrationStep()`（1→1）。
- `Core/Database/LiveStore.xcdatamodeld/.xccurrentversion`：当前模型为 `LiveStore 2.xcdatamodel`（8 个实体：MigrationRecord、InstalledApp、InstalledExtension、Source、StoreApp、RefreshAttempt、Team、AppID）。
- 全新安装首次运行若调用 `runIfNeeded()`，应用版本为 `[1]`（测试 `testMigrationRunnerAppliesIdentityStepOnce` 正是这样冻结的），而模型已是 v2。`currentVersion` 与“已应用版本”脱节：账本声称当前版本 2，记录却只到 1。Core Data 轻量迁移（`DatabaseStack.swift` 的 `shouldMigrateStoreAutomatically` / `shouldInferMappingModelAutomatically`）会自行处理 schema 升级，所以今天不坏事；但未来加 2→3 步骤时，账本的起点是错的，且测试把 `[1]` 冻结为正确行为，会掩盖这个不一致。

**缺口 C：`RuntimePaths.ensureAppGroupPaths()` 从未在生产代码中被调用。**

- `Runtime/RuntimePaths.swift:85` 定义了创建 App Group 运行时目录（`LiveContainer/Applications`、`Data/Application`、`Tweaks`）的方法；全仓 grep 唯一调用点是测试 `Tests/RuntimeTests.swift:129`。
- 缓解：`Runtime/ContainerServiceImpl.swift:43` 在创建容器时按需建目录（`dataPath/<uuid>`），容器级目录不依赖该方法。但客人包目录（`lcGroupBundlePath`）与 Tweak 目录的首次创建没有显性的启动保障；首次安装客人前的目录状态依赖各调用点的按需创建，未经统一核查。

**缺口 D：无首次启动初始化步骤（无 seeding、无 registerDefaults）。**

- 全仓 grep `seed` / `firstLaunch` / `isFirstLaunch` / `registerDefaults`（生产代码）：0 命中（仅 `Core/Configuration.swift:9` 注释提及 `registerDefaults` 作为默认值来源说明）。
- 按 D-12，源、账户、证书由用户重新配置，不 seeding 是正确的；但“必要的数据初始化”目前只有 `DatabaseStack` 初始化（DI 中）与 `PersistentTaskManager` 初始化，没有一个显性的启动初始化序列把“建库 → 跑版本步骤 → 建运行时目录”串起来。缺口 A/C 是同一问题的两面。

### 3.4 新 App 自身持久化能力：完整（Implemented）

- **数据库**：`Core/Database/DatabaseStack.swift`——新库 `Database/LiveStore.sqlite`（`storeFileName`），位于新 App Group 容器内 `Database/` 目录；无 App Group 时抛错、不回落沙盒私库（与 base `missingAppGroup` 行为一致）；`recordInstallation` 幂等 upsert（按 bundleIdentifier）。v2 模型 8 个实体齐全。
- **配置**：`Core/Configuration.swift`——键名冻结（与 base 逐字一致，含 `betaUdpatesTrack` 拼写错误）；两套 suite 分工明确（标准 suite = SS 侧键，App Group suite = LC 侧键）；明文证书键故意不提供访问器（S2，`Configuration.swift:18-21` 注释）。
- **任务**：`Core/PersistentTaskManager.swift`——App Group 容器内 `Tasks/` 目录持久化；App Group 不可用时回落内存实现并记日志（`App/DependencyContainer.swift` 的任务管理器组装段），不伪装成功。
- **证书**：`Signing/KeychainCertificateStore.swift`——新 service 名（`com.livestore.certificates` / `com.livestore.certificate-passwords`），默认不设访问组（落入宿主专属组）；`Runtime/KeychainGroupRegistry.swift`（S5）——HMAC-SHA256 签名的 `KeychainGroups.json` 注册表；L2 的 `LCSharedUtils.certificatePassword` 查询显式加访问组（`refactor/PROGRESS.md` L2 条目）。
- **容器数据**：`Runtime/RuntimePaths.swift`——全部路径在新 App Group 或新 App 的 Documents 下（`lcGroupDocPath` = 新 group 容器内 `LiveContainer/`）；`Runtime/ContainerServiceImpl.swift`——容器 CRUD 与数据隔离，`KeychainGroupRegistry` 为组绑定权威来源。
- **数据库不可用**：`App/ContentRootView.swift:17-18` 数据库为 nil 时显示不可用横幅，安装服务为 nil 时门控空态（`App/DependencyContainer.swift` 注释）。

### 3.5 残留旧标识（无数据访问，仅标识层，P3）

以下字符串仍使用旧 App 的标识，但经核查均不读取旧数据：

| 位置 | 内容 | 性质 |
|---|---|---|
| `Resources/Info.plist:68` | `CFBundleURLName` = `com.kdt.livecontainer.urlscheme`（scheme 本身为 `livecontainer`） | 旧 bundle 风格的 URL 类型名；scheme 功能上用于访客启动深链，与旧 App 无数据往来 |
| `Runtime/LaunchCore/LivePlugInSupport/LivePlugInServer.m:88, 154` | GCD 队列名 `com.kdt.livecontainer.LivePlugIn.*` | vendored L1 代码的诊断标签，仅用于日志/调试标识 |
| `Runtime/DownloadHelper.swift:165` | 后台会话标识 `com.livecontainer.download` | 功能性标识符，沿用 base；新 App 的后台会话与旧 App 的不共享 |
| `App/Navigation/AppRouter.swift:60-65`、`Resources/Info.plist` | 仍注册并接受 `sidestore://` scheme | 兼容旧深链形态；`enable-jit` host 已在 `LiveStoreAutomationService.swift:407` 明确拒绝（D-10），其余 host（install / refresh / source / apps / settings）按新语义复现 |

另：`Core/Configuration.swift` 的 `lcAppGroupID` 访问器（缓存的 App Group ID）在生产代码中 0 处读取——死访问器，见 §4.7。

### 3.6 外来 feed 清理 footgun：新代码中不存在

Phase 0 记录的 footgun（DB 清理把现役 nightly feed 当外来 feed 清掉）在新仓库中不存在：全仓 grep `foreign` / feed 清理逻辑 0 命中；`Features/SourceManager/SourceManagerStore.swift` 只有 `removeSource(sourceID:)` 协议方法，无实现、无清理逻辑。风险尚未产生；但 SourceManager 落地（Phase 7）时清理逻辑必须把 LiveStore 自身的 nightly feed 列入白名单（见 §6 P2-9）。

---

## 4. 发现的代码、配置和文档问题

### 4.1 必须修复（P0）——与最终决策直接冲突

| # | 问题 | 位置 |
|---|---|---|
| P0-1 | `README.md` 仍写“旧数据原地迁移（情形 A，见 `docs/ARCHITECTURE.md` 与 Phase 0 的 `DATA_MIGRATION_PLAN.md`）”，与 D-12（不迁移、全新安装）直接冲突 | `README.md:4-5` |
| P0-2 | `README.md`“证书明文……迁移时一次性转入宿主专属 Keychain 并删除明文副本（S2）”——D-12 下不存在“迁移时转入”这个动作，证书由用户重新导入 | `README.md:52-56`（关键决策一节） |
| P0-3 | `docs/ARCHITECTURE.md` §9“Phase 2 入口”第 2 条：“`MigrationRunner` 增加旧库（`SideStore.sqlite`）→ 新库的数据搬运步骤；`currentVersion` 同步递增”——D-12 已取消该步骤 | `docs/ARCHITECTURE.md:231-232` |
| P0-4 | `docs/ARCHITECTURE.md` §9 第 5 条：“迁移验证：按 `DATA_MIGRATION_PLAN.md` §4–§5 的清单逐项核对……验证完成前不删旧数据”——D-12 下无迁移验证、无“不删旧数据”的前提 | `docs/ARCHITECTURE.md:238-239` |

### 4.2 必须修复（P1）——功能缺口，阻塞 Phase 4 / 启动完整性

| # | 问题 | 位置 |
|---|---|---|
| P1-1 | 网络层整体无实现：`NetworkProvider` / `LoopbackProvider` / `HealthCheckService` 0 个生产实现；DI 两处传 nil | `Network/` 全目录；`App/DependencyContainer.swift:126, 161`；`Services/InstallationServiceImpl.swift:546-598`（显式报错分支） |
| P1-2 | 回环 IP 配置入口缺失：无任何 UI 可改回环 IP；设置页 14 个子分类中无连接配置页 | `UI/Views/SettingsView.swift`；`UI/Views/CategoryDetailView.swift`（全文无网络内容）；`docs/FEATURE_MAPPING.md:72`（Pending） |
| P1-3 | `MigrationRunner.runIfNeeded()` 生产代码 0 调用；版本账本不一致（`currentVersion = 2`，默认步骤只到 1） | `Core/Database/MigrationRunner.swift:54, 119-121`；调用点仅 `Tests/LiveStoreTests/LiveStoreTests.swift:168, 172` |
| P1-4 | `RuntimePaths.ensureAppGroupPaths()` 生产代码 0 调用；启动时无运行时目录创建保障 | `Runtime/RuntimePaths.swift:85`；调用点仅 `Tests/RuntimeTests.swift:129` |
| P1-5 | minimuxer 来源未定（Phase 4 前置决策） | `refactor/PROGRESS.md` Phase 4 一节；`Core/Configuration.swift:161-164` 只有配置键 |

### 4.3 建议修复（P2）——文档过时与 latent 耦合

| # | 问题 | 位置 |
|---|---|---|
| P2-1 | `docs/ARCHITECTURE.md` §6 选型理由仍以“迁移成本最低”“已有迁移机制可复用”为首要论据（第 184 行虽已补 D-12 声明，但论据本身是迁移时代的）；同节“与 `DatabaseManager` 的现有行为（跨形态记录归位、外来 feed 清理）难以一一对应”引用 base 行为作论据，与新架构无关 | `docs/ARCHITECTURE.md:168-184` |
| P2-2 | `docs/ARCHITECTURE.md` §10 过时数据：validate.py“78 项”（现 83 项）；“AppIcon 为空占位”（Phase 2 已补真实图标）；“.xccurrentversion 指向 `LiveStore.xcdatamodel`”（现为 v2 模型） | `docs/ARCHITECTURE.md:243-275` |
| P2-3 | `docs/FEATURE_MAPPING.md` 多处 Phase 1 时期过时表述：“Core 尚未落盘，无法编译验证”（Core 已落地并多次 CI 全绿）；“未做：未 commit、未设 remote、未 push”（仓库已建、已多次推送）；阻塞问题 1 已过时 | `docs/FEATURE_MAPPING.md:285, 294-295` 及“阻塞问题”第 1 条 |
| P2-4 | WireGuard 专属配置键 latent 耦合（见 §2.8） | `Core/Configuration.swift:141-158` |
| P2-5 | `recordInstallation` 测试覆盖缺口（测试随 `MigrationTests.swift` 一并删除，`refactor/PROGRESS.md` Phase 7 待办已记） | `Core/Database/DatabaseStack.swift:recordInstallation`；`refactor/PROGRESS.md` Phase 7 一节 |
| P2-6 | `Core/Configuration.swift:123` 注释“用户现设为 `10.7.0.1`”与 `lcAutoRefreshLastSuccess` 注释“迁移时必须保留，否则新架构首次打开会立即误触发一次”（`Configuration.swift:355-357` 附近）——迁移时代注释，与 D-12 冲突（全新安装无上次成功时间，首次打开的行为应按全新安装定义，不靠迁移保留） | `Core/Configuration.swift` |
| P2-7 | `Configuration` 的 App Group 不可用时静默回落标准 suite（fail-open，base 行为）——代码注释已声明风险（`Configuration.swift:112-114`），但敏感读取不得依赖该回落这一点只在注释里，未见调用点层面的防护核查 | `Core/Configuration.swift:112-117` |
| P2-8 | `Core/Database/DatabaseStack.swift:7` 注释“沿用它迁移成本最低”——选型论据措辞仍是迁移时代的 | `Core/Database/DatabaseStack.swift:7` |
| P2-9 | SourceManager 落地时外来 feed 清理必须白名单 LiveStore 自身 nightly feed（footgun 预防，见 §3.6） | 待 Phase 7；`Features/SourceManager/SourceManagerStore.swift` |

### 4.4 建议修复（P3）——措辞与残留标识

| # | 问题 | 位置 |
|---|---|---|
| P3-1 | `Network/LoopbackProvider.swift:59` 注释“Loon 为当前实现”——接口文件里把特定工具写成“当前实现”，与 D-01 的措辞（Loon 只是当前工具、可替换）不符 | `Network/LoopbackProvider.swift:59` |
| P3-2 | 残留旧标识（见 §3.5 表）：`com.kdt.livecontainer.urlscheme`、`com.kdt.livecontainer.*` 队列名、`com.livecontainer.download` 会话标识、`sidestore://` scheme 注册 | `Resources/Info.plist:68`；`Runtime/LaunchCore/LivePlugInSupport/LivePlugInServer.m:88, 154`；`Runtime/DownloadHelper.swift:165`；`App/Navigation/AppRouter.swift:60-65` |
| P3-3 | `HealthCheckService.countsTowardVerdict` 对 `ipsec` 无条件返回 true，注释却说“仅在适用时计入”——适用性应由 `isApplicable` 表达，但该属性不看它；Phase 4 实现者容易误读 | `Network/HealthCheck.swift:36-44` |
| P3-4 | `docs/FEATURE_MAPPING.md:224` 称 `HealthVerdict`，实际类型名为 `HealthBannerVerdict` | `docs/FEATURE_MAPPING.md:224`；`Network/HealthCheck.swift` |
| P3-5 | `Core/Configuration.swift` 的 `lcAppGroupID` 访问器在生产代码中 0 处读取（死访问器） | `Core/Configuration.swift`（`lcAppGroupID` 定义处） |
| P3-6 | `Runtime/ContainerService.swift:39` 的 `ContainerMigrationHook`——协议注释已明确“保留给未来的模型版本迁移”（D-12 合规），但名称含 Migration、且生产代码中 0 处注册钩子；建议在 Phase 4 前确认保留或删除，避免后人误当成旧数据迁移入口 | `Runtime/ContainerService.swift:39-56`；`Runtime/ContainerServiceImpl.swift:27, 165` |

### 4.5 未发现问题（明确记录，避免重复审计）

- 旧迁移代码残留：无（§3.2）。
- 旧库文件读取：无（§3.2）。
- 旧 App Group / 旧钥匙串组：无（§3.2）。
- Loon / LocalDevVPN 专属绑定：无（§2.2）。
- Native Network 残留或替代路径：无（§2.6）。
- `10.7.0.1` 写死进连接路径：无（尚无连接路径；仅配置层默认值，§2.3）。
- 明文证书访问器：无（§3.4）。
- `DATA_MIGRATION_PLAN.md` 作废头：已正确标注（§3.2 第 6 项）。
- `sidestore://enable-jit` 深链：已明确拒绝（§2.5）。
- JIT `.SideStore` 方式：已取消，配置值为 4 时抛明确错误（`Runtime/JITServiceImpl.swift:110, 136`）。

---

## 5. 结论证据索引（文件路径、代码位置、测试证据）

### 5.1 网络

| 结论 | 文件与位置 | 测试证据 |
|---|---|---|
| 通用回环接口已定义、无工具绑定 | `Network/NetworkProvider.swift:1-83`；`Network/LoopbackProvider.swift:1-80`；`Network/LoopbackProviderManager.swift`；`Network/HealthCheck.swift` | 无（接口无测试；CI 只验证编译） |
| Loon 仅注释提及 1 处 | `Network/LoopbackProvider.swift:59` | — |
| 10.7.0.1 仅配置层默认值 | `Network/LoopbackProvider.swift:26, 29`；`Core/Configuration.swift:137`；`Tests/LiveStoreTests/LiveStoreTests.swift:137`（冻结默认值） | `testConfigurationDefaults` 通过（CI run 48009980812 全绿） |
| 无 NetworkProvider 实现；DI 传 nil | `App/DependencyContainer.swift:126, 161` | 无网络测试文件（`Tests/` 目录清单） |
| 缺失依赖显式报错 | `Services/InstallationServiceImpl.swift:560, 598`；`App/LiveStoreAutomationService.swift:538-545` | `InstallationTests.swift`（安装管线测试；设备步因无 Provider 走报错分支） |
| 连接配置页 Pending、无 UI | `docs/FEATURE_MAPPING.md:72`；`UI/Views/SettingsView.swift`；`UI/Views/CategoryDetailView.swift` | — |
| 无 Native 网络 Provider | `Network/NetworkProvider.swift:5`（禁令注释）；`docs/FEATURE_MAPPING.md:283` | — |
| minimuxer 来源未定 | `refactor/PROGRESS.md` Phase 4 一节 | — |

### 5.2 数据

| 结论 | 文件与位置 | 测试证据 |
|---|---|---|
| 旧迁移代码已删 | `Core/Database/MigrationRunner.swift:119-121`（仅 1→1 空步骤）；全仓 grep `LegacyStoreReader` 等 0 命中 | `testMigrationRunnerAppliesIdentityStepOnce`（`Tests/LiveStoreTests/LiveStoreTests.swift:164-175`） |
| 新库、新 Group、新 Keychain | `Core/Database/DatabaseStack.swift:14-18, 44-60`；`Resources/LiveStore.entitlements`（129 组新标识）；`Signing/KeychainCertificateStore.swift:19-33` | `SecureInstallTests.swift`（KeychainGroupRegistry round-trip / 篡改拒绝 / 非法 ID 拒绝）；`SigningTests.swift` 15 个测试（Phase 2 CI run 47916485893 全绿） |
| `runIfNeeded()` 生产 0 调用 | grep `runIfNeeded`：仅 `Tests/LiveStoreTests/LiveStoreTests.swift:168, 172` | 同上（仅测试调用） |
| 版本账本不一致 | `Core/Database/MigrationRunner.swift:54`（currentVersion=2）vs `:119-121`（步骤只到 1）；`.xccurrentversion` → v2 模型 | `testMigrationRunnerAppliesIdentityStepOnce` 冻结首次运行应用 `[1]` |
| `ensureAppGroupPaths()` 生产 0 调用 | `Runtime/RuntimePaths.swift:85`；调用点仅 `Tests/RuntimeTests.swift:129` | `RuntimeTests.swift`（路径创建测试） |
| 配置只用新 suite | `Core/Configuration.swift:20, 115`；`Resources/Info.plist:9` | `testConfigurationRoundTripsKeys`、`testConfigurationDefaults`（CI 全绿） |
| DB 不可用显性提示 | `App/ContentRootView.swift:17-18, 35-38` | —（UI 占位，Phase 7 真实界面待验收） |

### 5.3 文档

| 结论 | 文件与位置 |
|---|---|
| README 与 D-12 直接冲突 | `README.md:4-5`（原地迁移）、`README.md:52-56`（迁移时转入证书） |
| ARCHITECTURE §9 与 D-12 直接冲突 | `docs/ARCHITECTURE.md:231-232`（旧库搬运步骤）、`:238-239`（迁移验证、不删旧数据） |
| ARCHITECTURE §6 论据过时 | `docs/ARCHITECTURE.md:168-184` |
| FEATURE_MAPPING 过时表述 | `docs/FEATURE_MAPPING.md:285, 294-295`、“阻塞问题”第 1 条 |
| DATA_MIGRATION_PLAN 作废头正确 | `refactor/phase0/DATA_MIGRATION_PLAN.md:3`；§7 open item 3 已划掉（行 313） |
| ARCHITECTURE 头部决策声明正确 | `docs/ARCHITECTURE.md:6-7`（D-01/D-02/D-12 齐全） |

### 5.4 审计时运行的验证

- `scripts/validate.py`：**83 通过，0 失败**（审计基线 HEAD 上实测；本报告文件写入后需再跑一次确认，见 §7 备注）。
- CI 证据引用：L2 绿 run 48009980812（`d27fb59`）、Phase 2 绿 run 47916485893、Phase 3 Track A 绿 run 47940879707、Phase 1 绿 run 47871975333（均引自 `refactor/PROGRESS.md` 的已核实记录；本次审计未重新触发 CI）。

---

## 6. 必须修复的问题及优先级

优先级定义：P0 = 与最终决策直接冲突，必须先修，否则后续工作会按错误决策走；P1 = 功能缺口，阻塞 Phase 4 或启动完整性；P2 = 文档过时或 latent 耦合，应在相关 Phase 内修；P3 = 措辞与残留标识，顺手修。

### P0（4 项，全部是文档）

| # | 问题 | 位置 |
|---|---|---|
| P0-1 | README“旧数据原地迁移（情形 A）” | `README.md:4-5` |
| P0-2 | README“迁移时一次性转入宿主专属 Keychain” | `README.md:52-56` |
| P0-3 | ARCHITECTURE §9“MigrationRunner 增加旧库→新库搬运步骤” | `docs/ARCHITECTURE.md:231-232` |
| P0-4 | ARCHITECTURE §9“迁移验证……验证完成前不删旧数据” | `docs/ARCHITECTURE.md:238-239` |

### P1（5 项）

| # | 问题 | 位置 |
|---|---|---|
| P1-1 | 网络层无实现（Phase 4 工作本身） | `Network/`；`App/DependencyContainer.swift:126, 161` |
| P1-2 | 回环 IP 配置入口缺失（连接配置页） | 设置页（Phase 7 界面） |
| P1-3 | MigrationRunner 未接入启动 + 版本账本不一致 | `Core/Database/MigrationRunner.swift:54, 119-121` |
| P1-4 | ensureAppGroupPaths 未接入启动 | `Runtime/RuntimePaths.swift:85` |
| P1-5 | minimuxer 来源未定（Phase 4 前置） | 需用户定（fork / 内嵌包 / 上游） |

### P2（9 项）

P2-1 至 P2-9 见 §4.3。

### P3（6 项）

P3-1 至 P3-6 见 §4.4。

**合计：必须修复 24 项（P0 4 + P1 5 + P2 9 + P3 6）。其中阻塞性发现：P0 文档冲突 4 项（若不修，后续 agent 会按错误决策执行迁移）；P1-3/P1-4 启动接线缺口（不阻塞当前编译与 CI，但阻塞“完整的数据初始化”这一最终决策要求）。无代码层面的最终决策违规（无旧数据读取、无工具绑定、无 Native 残留、无地址写死）。**

---

## 7. 建议的修复顺序

> 本次只审计，以下顺序是建议，执行前等进一步指示。顺序原则：先堵住会误导后续工作的文档冲突，再补启动接线缺口，再做 Phase 4 网络实现，最后做措辞清理。

1. **P0 文档冲突（先修，纯文档改动，不碰代码与构建配置）**
   - `README.md`：删除“旧数据原地迁移（情形 A）”一句，改为全新安装、用户重新配置；删除“迁移时一次性转入”一句，改为证书由用户重新导入、只存宿主专属 Keychain；“迁移成本最低”改为“模型复用、与旧库同目录不同文件”。
   - `docs/ARCHITECTURE.md` §9：第 2 条删除旧库搬运步骤，改为“新模型版本 + `MigrationStep` 仅用于新 App 自身的模型演进”；第 5 条删除整条迁移验证，改为“全新安装验证：空库启动、配置默认、证书重导”。
   - 完成后跑 `scripts/validate.py` 确认文档检查仍通过；提交时注明仅文档改动。

2. **P1-3 + P1-4 启动接线（代码改动小，需补测试）**
   - 定一个方案（二选一，需主 agent 或用户确认）：
     - 方案 A（推荐）：启动序列显性化——在 `LiveStoreApp.init` 或 `SceneLifecycle` 的启动路径中调用 `migrationRunner.runIfNeeded()`（记录版本账本），并调用 `RuntimePaths.ensureAppGroupPaths()`（建运行时目录）；同时补一个 1→2 的空步骤（或把 `currentVersion` 的语义改为“模型版本”，与 `defaultSteps` 的账本分开），并更新冻结 `[1]` 的测试。
     - 方案 B：承认 MigrationRunner 与 ensureAppGroupPaths 不再需要启动接线——删除 dormant 的 runner 创建与 `ensureAppGroupPaths` 方法（或明确标注为“未来模型演进专用、当前不调用”），并修正 `currentVersion` 的含义说明。
   - 无论哪个方案，`ContainerServiceImpl` 的按需建目录行为保持不变；补启动初始化的单元测试（内存栈 + 临时目录注入已有先例）。

3. **P1-5 minimuxer 来源定夺（Phase 4 前置，用户决定）**
   - 三选一：replycore/minimuxer fork、内嵌包迁移、上游依赖；不得丢失缓存对端、NWConnection 探针、去 Wi-Fi 门等 fork 改动。定下来后 Phase 4 再开工。

4. **P1-1 + P1-2 Phase 4 网络实现（按 Phase 4 计划）**
   - 实现 `LoopbackProvider`（通用回环，端点从 `Configuration` 读取，禁止字面量回退）、`HealthCheckService`（真实探针）、`NetworkCenterStore`（真实快照与状态反馈）；`LoopbackProviderManager` 注册/切换语义按协议实现。
   - 连接配置页落地（Phase 7 界面，但配置入口是最终决策的硬要求，建议随 Phase 4 一并给最小可用入口：回环 IP 编辑 + 就绪探针结果显示 + 错误文案；完整设置页仍留 Phase 7）。
   - 补网络测试：`isLoopbackReady` 探针测试（本地回环 + 不可达端点）、端点更新校验测试、健康结论映射测试；`InstallationServiceImpl` 的设备步在有 Provider 后走真实路径（现有显式报错分支随之退役）。
   - 同步处理 P2-4（WireGuard 键的去留）与 P3-1（Loon 注释）、P3-3（ipsec 适用性）。

5. **P2 文档与注释清理（随相关 Phase 顺手做）**
   - `docs/ARCHITECTURE.md` §6、§10；`docs/FEATURE_MAPPING.md` 过时表述；`Core/Database/DatabaseStack.swift:7` 注释；`Core/Configuration.swift` 两处迁移时代注释；`recordInstallation` 测试补齐（Phase 7 待办已有）。

6. **P3 残留标识清理（最后，低风险）**
   - 旧标识改名（`com.kdt.livecontainer.urlscheme` → 新命名；队列名；`com.livecontainer.download`；`sidestore://` scheme 是否保留需与 Shortcuts 兼容性一起定）；`ContainerMigrationHook` 去留确认；`lcAppGroupID` 死访问器删除；`HealthVerdict` 命名漂移修正。
   - 注意：改 URL scheme 名与后台会话标识会影响已装用户与 Shortcuts，改前需确认无外部依赖（06:00 自动化、深链）。

---

## 附：本次审计未覆盖项（明确声明）

- L3 实现进行中（`docs/PHASE3_PLAN.md` §4 设计已定稿，实现未完成）：L3 的客人模型/签名/dock 接线不在本次复核范围内，其与本报告结论的交互（例如 `LCAppInfo` 是否读旧数据）待 L3 落地后复核。
- 真机验证：本报告全部结论基于代码与文档静态核查 + CI/测试记录；0 项功能 Verified（与 `refactor/PROGRESS.md` 一致），回环真实连通、健康 verdict 真实性、数据库真机行为均需真机验收。
- `litehook` 子模块内容：未纳入本次 grep 范围（第三方 vendored 代码，D-14 已批准接入）；其内部标识（如有旧 bundle 字面量）不在本次结论内。

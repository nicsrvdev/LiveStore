# LiveStore 架构（Phase 1：工程骨架）

> 基线：`~/workspace/LiveStore-rename`（HEAD `bba2709`，只读参考，未修改）。
> Phase 0 文档：`~/workspace/goals/sideone-merged-lc-ss-app/refactor/phase0/`。
> 决策：见 `../goals/sideone-merged-lc-ss-app/refactor/DECISIONS.md`——Bundle ID
> 保持 `com.livestore.app`（D-04，迁移情形 A）；回环通用接口，不硬编码 Loon
> （D-01）；网络不做 Native 模式（D-02）；最低 iOS 17.5；单 App、单 Bundle ID。

## 1. 目录结构

```
LiveStore-unified/
├── LiveStore.xcodeproj/          统一工程（见 §2）
│   ├── project.pbxproj           单一 App target LiveStore + 单元测试 target LiveStoreTests
│   ├── project.xcworkspace/
│   └── xcshareddata/xcschemes/LiveStore.xcscheme
├── xcconfigs/                    Global / Debug / Release
├── App/                          应用入口（SwiftUI App + AppDelegate 适配器 + DI + 路由）
│   ├── LiveStoreApp.swift        @main，只做组装与生命周期转发
│   ├── AppDelegate.swift         UIKit 适配器：生命周期 + URL 入口
│   ├── SceneLifecycle.swift      前后台 / terminate / background fetch 转发
│   ├── DependencyContainer.swift 协议 → 实现的唯一组装点
│   ├── ContentRootView.swift     根视图（Phase 1 占位首页）
│   └── Navigation/
│       ├── AppRouter.swift       NavigationStack 路由（10 个逻辑屏）
│       └── NoopAutomationService.swift 实现 `Automation/AutomationService` 协议的占位（Phase 2+ 替换为真实实现）
├── Core/                         基础层（只依赖 Foundation / SwiftUI / Combine / CoreData）
│   ├── AppState.swift            @MainActor 全局状态（只放字段与发布）
│   ├── EventBus.swift            actor，typed events，async stream
│   ├── TaskManager.swift         UnifiedTask / TaskManager 协议 / InMemoryTaskManager
│   ├── Configuration.swift       类型化配置（App Group + 标准 suite，键名与 base 一致）
│   ├── Logging.swift             UnifiedLogger（os.log，[子系统] [级别] 消息）
│   ├── ErrorHandling.swift       AppError 统一错误枚举
│   └── Database/
│       ├── DatabaseStack.swift   NSPersistentContainer，库落 App Group 内
│       ├── MigrationRunner.swift MigrationStep 协议 + 执行器（本阶段仅 1→1 空步骤）
│       └── LiveStore.xcdatamodeld  空模型 + 占位实体 MigrationRecord
├── Resources/
│   ├── Info.plist                与 base 逐字一致（见 §7）
│   ├── LiveStore.entitlements    与 base entitlements.xml 逐字一致
│   └── Assets.xcassets           AppIcon 空占位 + AccentColor #007AFF
├── Tests/LiveStoreTests/         单元测试（Core 层行为）
├── Features/ Services/ Network/ Runtime/ Signing/ Automation/ UI/
│                                 接口层 + Feature Stores + UI 骨架（Phase 1 已落地，见 docs/FEATURE_MAPPING.md 与 docs/UI_SKELETON.md）
├── README.md
└── docs/ARCHITECTURE.md          本文件
```

## 2. 工程结构

- **Targets**：`LiveStore`（`com.apple.product-type.application`）与
  `LiveStoreTests`（`com.apple.product-type.bundle.unit-test`，`TEST_HOST` 指向
  `LiveStore.app`，`BUNDLE_LOADER = $(TEST_HOST)`）。测试 target 依赖主 target。
- **文件系统同步组**（Xcode 16，`PBXFileSystemSynchronizedRootGroup`，`objectVersion = 73`）：
  `App`、`Core`、`Resources`、`Tests`、`xcconfigs`。往这些目录里加文件会自动
  同步进工程，不逐文件枚举，不改 `project.pbxproj`。各 build phase 的 `files`
  数组为空（与 base 工程的同步组写法一致），成员关系由 target 的
  `fileSystemSynchronizedGroups` 派生。
- **例外集**：`Resources` 同步组有 `PBXFileSystemSynchronizedBuildFileExceptionSet`，
  把 `Info.plist` 与 `LiveStore.entitlements` 排除在自动资源拷贝之外（否则会
  报 `Multiple commands produce Info.plist`）。其他模块加同步组时，凡是已由
  build setting 处理的文件（plist、entitlements）都要同样排除。
- **构建设置**（与 base `LiveContainer` target 的结构一致）：
  `PRODUCT_BUNDLE_IDENTIFIER = com.livestore.app`、
  `IPHONEOS_DEPLOYMENT_TARGET = 17.5`、Swift 5 语言模式、
  `DEVELOPMENT_TEAM = $(DEVELOPMENT_TEAM)`（占位 `AAAAA11111`，见 `xcconfigs/Global.xcconfig`）、
  `CODE_SIGN_ENTITLEMENTS = Resources/LiveStore.entitlements`、
  `INFOPLIST_FILE = Resources/Info.plist`、`GENERATE_INFOPLIST_FILE = NO`、
  `TARGETED_DEVICE_FAMILY = "1,2"`、`MARKETING_VERSION = 1.0`、`CURRENT_PROJECT_VERSION = 1`。
  target 配置以 `baseConfigurationReferenceAnchor` + `baseConfigurationReferenceRelativePath`
  引用 `xcconfigs/Debug.xcconfig` / `Release.xcconfig`（各 `#include Global.xcconfig`）。
- **Scheme**：`LiveStore.xcscheme`（xcshareddata）：Build（含两个 target）、
  Test（`LiveStoreTests`）、Launch / Profile / Analyze / Archive（Debug / Release
  按 base 的 `LiveContainer.xcscheme` 划分）。
- **与 base 的有意差异**：base 的 `Global.xcconfig` 给 Debug 的 bundle id / app group
  加了 `.AAAAA11111` 后缀（`DEVELOPMENT_TEAM_SUFFIX`）；新工程两配置一律用裸值
  `com.livestore.app` / `group.com.nicsrvdev.livestore`，避免 Debug 与 Release
  身份不一致导致 App Group / Keychain / 快捷指令在迁移验证时分裂。

## 3. 依赖方向

```
                    ┌──────────────────┐
                    │   App (入口层)    │
                    │ LiveStoreApp /   │
                    │ AppDelegate /    │
                    │ SceneLifecycle / │
                    │ DependencyContainer
                    │ AppRouter        │
                    └───────┬──────────┘
                            │ 只依赖 Core + 各模块协议
                            │ （经 DependencyContainer 解析）
        ┌───────────────────┼───────────────────┐
        ▼                   ▼                   ▼
  ┌───────────┐      ┌────────────┐      ┌────────────┐
  │   Core    │◄─────│ Features / │◄─────│ Services / │
  │ (基础层)   │      │   UI       │      │ Network /  │
  └───────────┘      └────────────┘      │ Runtime /  │
        ▲                                │ Signing /  │
        │                                │ Automation │
        └────────────────────────────────┴────────────┘
                 各模块只依赖 Core（+ 系统框架），
                 不得互相直接依赖实现类

  Core 的依赖：仅 Foundation / SwiftUI / Combine / CoreData。
  Core 不引用任何 Features / Services / Network / Runtime /
  Signing / Automation 类型（自查脚本做正则校验）。
```

依赖铁律：

1. **Core 不向下引用**：Core 是全应用的底座，只依赖系统框架。任何业务类型
   （guest、证书、回环、签名、快捷指令）都不得出现在 Core 里。
2. **App 只依赖协议**：视图与入口通过 `DependencyContainer` 拿到协议类型
   （如 `any TaskManager`、`any AutomationService`），不得直接 `init` 具体服务类。
3. **模块间经 Core 通信**：跨模块共享状态走 `AppState`（UI 状态）、`EventBus`
   （事件）、`TaskManager`（长耗时任务），不直接互相调用。
4. **新模块落地顺序**：先在模块内定义协议 → 在 `DependencyContainer` 注册实现
   → 视图只用协议。不得先写实现类再补协议。

## 4. 各模块职责

### App（入口层）

| 文件 | 职责 | 不做的事 |
|---|---|---|
| `LiveStoreApp.swift` | `@main`；组装容器、绑定 `AppDelegate`、挂环境对象 | 业务逻辑 |
| `AppDelegate.swift` | UIKit 适配器：生命周期回调、URL 入口、background fetch 入口 | 业务逻辑；绑定前收到的 URL 返回 `false` |
| `SceneLifecycle.swift` | 前后台 / terminate / background fetch 转发到 `EventBus` | 业务逻辑；后台 fetch 明确报告 `.noData` |
| `DependencyContainer.swift` | 协议 → 实现的唯一组装点（`makeDefault()`） | 业务调用 |
| `ContentRootView.swift` | 根 `NavigationStack`；路由占位视图（Phase 2 替换为真实视图） | 模拟业务数据 |
| `Navigation/AppRouter.swift` | 路由表（10 屏）+ URL scheme 分发（`livecontainer` / `livestore` / `sidestore` / `sidestore-<bundleID>`） | 视图实现；deep link 内部处理 |
| `Navigation/NoopAutomationService.swift` | `AutomationService` 占位实现：`handleDeepLink` 一律返回 `false`；`performShortcutAction` 抛 `AppError.unknown`（Not implemented — Phase 5） | 处理任何 URL；保留处理器 |

路由表（`AppRouter.Route`，与 `NAVIGATION_MAP.md` 的 10 个逻辑屏对应）：
`home` / `apps` / `settings` / `categoryDetail(String)` / `about` / `health` /
`sources` / `install` / `history` / `account`。

### Core（基础层）

| 文件 | 职责 |
|---|---|
| `AppState.swift` | `@MainActor ObservableObject` 全局状态：`healthVerdict`（初始 `.unknown`，不得默认为绿灯）、`certificateExpiryDate` / `certificateTeamID`、`downloadProgressByTask`、`refreshState`、`lastRefreshDate` / `lastRefreshErrorCode`。只放字段与发布，不放业务调用。 |
| `EventBus.swift` | actor；typed events（`AppEvent`）；`publish(_:)` / `stream()`；订阅者丢弃 stream 即取消订阅；不持久化、不重放。 |
| `TaskManager.swift` | `UnifiedTask`（id / type / createdAt / startedAt / stage / progress / status / errorCode / retryCount / result）、`TaskState`（pending / running / waiting / completed / failed / cancelled）、字符串 `TaskStage`（预置 preparing / downloading / signing / installing / finishing）、`TaskManager` 协议（submit / cancel / task / allTasks / setStatus / setProgress / setFailure / setSuccess / observe）与内存实现 `InMemoryTaskManager`（不落盘，进程退出即丢弃）。 |
| `Configuration.swift` | 类型化配置，读写 App Group suite（LC 键）与标准 suite（SS 键）。键名与 base 逐字一致，含 `betaUdpatesTrack` 的拼写错误。`LCCertificateData` / `LCCertificatePassword` 故意不提供访问器（S2，明文证书不得进入新架构）。 |
| `Logging.swift` | `UnifiedLogger`：`os.log` 包装，格式 `[子系统] [级别] 消息`；分类枚举 `LogCategory`（app / core / database / network / signing / runtime / automation / migration / ui）。禁止记录任何敏感凭据。 |
| `ErrorHandling.swift` | `AppError`：signing / network / runtime / migration / validation / storage / unknown；每 case 带用户可读 `message` 与稳定机器码 `code`。 |
| `Database/DatabaseStack.swift` | `NSPersistentContainer`（模型 `LiveStore`）；store 落 App Group 内 `Database/LiveStore.sqlite`；无 App Group 时抛 `AppError.storage`，不回落沙盒私库（与 base `missingAppGroup` 一致）。`inMemory: true` 仅供单元测试。 |
| `Database/MigrationRunner.swift` | `MigrationStep` 协议（fromVersion / toVersion / isReversible / migrate）+ `MigrationRunner`（按版本顺序执行未应用步骤，`MigrationRecord` 记录已应用版本，幂等，失败抛 `AppError.migration`）。本阶段只有 1→1 空步骤，不迁真实数据。 |

## 5. DI 注册表

`DependencyContainer.makeDefault()`（`App/DependencyContainer.swift`）是唯一的组装点：

| 注册项 | 协议 / 类型 | Phase 1 实现 | Phase 2 替换点 |
|---|---|---|---|
| `appState` | `AppState` | `AppState()` | 不替换（Core 类型） |
| `eventBus` | `EventBus` | `EventBus()` | 不替换（Core 类型） |
| `taskManager` | `any TaskManager` | `InMemoryTaskManager()` | `RefreshCenter` 接持久化实现 |
| `configuration` | `Configuration` | `Configuration()` | 不替换（Core 类型） |
| `logger` | `UnifiedLogger` | `UnifiedLogger.shared` | 不替换（Core 类型） |
| `router` | `AppRouter` | `AppRouter(automationService:)` | 不替换（App 类型） |
| `automationService` | `any AutomationService` | `NoopAutomationService()` | **Phase 2+ 替换为真实实现（`AutomationService` 协议已在 `Automation/` 落地，见 §9）** |
| `databaseStack` | `DatabaseStack?` | `try DatabaseStack()`，失败记日志并置 nil | Phase 2 必须在 UI 上显性提示数据库不可用，不得静默降级 |
| `migrationRunner` | `MigrationRunner?` | `databaseStack.map(MigrationRunner.init)` | Phase 2 增加真实步骤 |

## 6. 数据库选型理由：Core Data，而不是 SQLite 直调

- **迁移成本最低**：SS 已用 Core Data（`AltStore.xcdatamodeld`，当前版 `17_8`，
  19 个实体）；新架构沿用同一套模型演进路线，Phase 2 的迁移步骤只需做
  “旧库 → 新库”的实体搬运，不用重写查询层与关系语义。
- **已有迁移机制可复用**：base 的 `PersistentContainer` 已有渐进式迁移
  （显式 mapping model → 推断 mapping，降级拒绝）；新栈沿用
  `shouldMigrateStoreAutomatically` / `shouldInferMappingModelAutomatically`。
- **模型即文档**：实体与关系在 `.xcdatamodeld` 里可视化，`FEATURE_INVENTORY` 的
  实体扩展（InstalledApp / StoreApp / Source / RefreshAttempt 等）直接在模型
  文件里加版本，不用手写建表 SQL 与手动维护 schema 版本号。
- **SQLite 直调的代价**：要手写全部建表、索引、唯一约束、关系维护与版本迁移，
  与 base 的 19 个实体等价的工作量大，且与 `DatabaseManager` 的现有行为
  （跨形态记录归位、外来 feed 清理）难以一一对应，回归风险更高。
- **新库与旧库的关系**：新库是 `Database/LiveStore.sqlite`（与 base 的
  `Database/SideStore.sqlite` 同目录、不同文件名）。不直接复用旧库文件——
  Phase 2 的 `MigrationRunner` 步骤负责把旧库数据迁入新库；旧库文件在迁移
  验证完成前保留不动（回滚铁律：验证完成前不删旧数据）。

## 7. 资源与配置的来源说明

- `Resources/Info.plist`：与 base `LiveContainer/Info.plist` 解析后逐字一致
  （`CFBundleName` / `CFBundleDisplayName` = `LiveStore`，版本 1.0，4 组 URL schemes，
  9 种后台模式，ATS 全局关闭，`ALTAnisetteURL`、`ALTAppGroups`、
  `BGTaskSchedulerPermittedIdentifiers`、`NSBonjourServices` 等全部保留）。
  **计数修正**：base 实际含 **33** 条 `NS*UsageDescription` 相关键
  （32 条 `*UsageDescription` 字符串 + 1 条 `NSLocationTemporaryUsageDescriptionDictionary`），
  任务简述称 31 条与实测不符，以实测为准，33 条已原样保留，后续审计再精简（S7 待定）。
- `Resources/LiveStore.entitlements`：与 base `entitlements.xml` 解析后逐字一致
  （App Group `$(APP_GROUP_LIVESTORE)` + 129 个钥匙串组，
  `com.nicsrvdev.livestore.shared[.0–.127]` 与 `com.livestore.app`，Scenario A 保持不变）。
- `Resources/Assets.xcassets`：`AppIcon` 为空占位（无图片，Phase 2 补真实图标），
  `AccentColor` 为 `#007AFF`。
- `Info.plist` 里的 `UILaunchStoryboardName = LaunchScreen` 已落地：
  `Resources/Base.lproj/LaunchScreen.storyboard` 为中性空白启动屏（系统背景，
  不复用 base 那个带 tab bar 的 SideStore 启动屏）。过时的 `UILaunchImageFile` /
  `UILaunchImages` 键已删除（对应 LaunchImage 资源不存在）。
- `xcconfigs/Global.xcconfig`：`APP_GROUP = group.com.nicsrvdev.livestore`、
  `LIVESTORE_BUNDLE_IDENTIFIER = com.livestore.app`、
  `DEVELOPMENT_TEAM = AAAAA11111`（占位）。与 base 的差异见 §2 末尾
  （Debug 不再加 `.AAAAA11111` 后缀）。

## 8. 并发与质量规则

- 全部 Swift 代码按 Swift Concurrency 规范：`@MainActor` 隔离 UI 状态
  （`AppState`、`AppRouter`、`DependencyContainer`）、actor 隔离共享可变状态
  （`EventBus`、`InMemoryTaskManager`）、`async` / `await` 传递；
  全仓无 `DispatchQueue.main.async` 散落调用（自查脚本校验）。
- 不写模拟业务数据：`ContentRootView` 的路由占位只显示 `Pending (Phase 2)`，
  不编造应用列表、证书、健康数据。
- 不留无作用的空函数：占位实现必须明确表态——`NoopAutomationService` 返回
  `false`（未处理）、后台 fetch 报告 `.noData`、`MigrationRunner` 的空步骤
  有文档说明其验证闭环的作用；禁止静默成功。
- 敏感数据禁令：`Configuration` 不暴露明文证书键；`UnifiedLogger` 禁止记录凭据；
  迁移时 `LCCertificateData` / `LCCertificatePassword` 必须转入宿主专属 Keychain
  并删除明文副本（S2），不得原样迁入新架构。

## 9. Phase 2 入口

按顺序接（Phase 1 收尾时已完成的部分不再列入）：

1. **自动化真实实现**：按 `Automation/AutomationService.swift` 协议实现
   `AutomationService`（`livestore://` 分发、9 个 `ShortcutAction` 入口、
   `URLSchemeHandler` 注册表），替换 `DependencyContainer` 里的
   `NoopAutomationService`；AppIntents 实体留到 Phase 5。
2. **数据库扩展**：在 `LiveStore.xcdatamodeld` 里按 `FEATURE_INVENTORY` 增加实体
   （新模型版本 + `MigrationStep`），`MigrationRunner` 增加旧库
   （`SideStore.sqlite`）→ 新库的数据搬运步骤；`currentVersion` 同步递增。
3. **视图落地**：10 个路由的真实视图由各 Features 模块提供，
   `ContentRootView.navigationDestination` 的占位分支逐个替换。
4. **服务替换**：`taskManager` 接持久化实现；`databaseStack == nil` 时在 UI 上
   显性提示；补真实 AppIcon。
5. **迁移验证**：按 `DATA_MIGRATION_PLAN.md` §4–§5 的清单逐项核对
   （Guest 数量、证书、配对、覆盖 IP `10.7.0.1`、刷新历史、06:00 自动化等），
   验证完成前不删旧数据。

## 10. 本地验证

验证脚本：`scripts/validate.py`（入库存档，随 CI 一起跑，见 `.github/workflows/build.yml`）。
2026-12-07 运行：**78 项全部通过**（结构、plist/entitlements/模型/Assets 解析、
Swift 括号平衡、模块依赖方向、pbxproj 完整性、接口↔功能清单对应、禁用内容、
字符串覆盖）。以下为结果摘要。

| 检查项 | 结果 |
|---|---|
| `Resources/Info.plist` 可解析；`CFBundleName=LiveStore`；版本 1.0 | 通过 |
| URL schemes 4 组（`livecontainer` / `livestore` / `sidestore` / `sidestore-$(PRODUCT_BUNDLE_IDENTIFIER)`） | 通过 |
| 后台模式 9 种，与 base 一致 | 通过 |
| `NS*UsageDescription` 33 条原样保留（任务简述称 31 条，实测 33 条，见 §7） | 通过 |
| ATS（`NSAllowsArbitraryLoads` + `NSAllowsLocalNetworking`）与 base 一致 | 通过 |
| `Resources/LiveStore.entitlements` 可解析；与 base 解析后逐字一致；钥匙串组 129 个；App Group `$(APP_GROUP_LIVESTORE)` | 通过 |
| `Info.plist` 与 base 解析后逐字一致 | 通过 |
| `.xccurrentversion` 指向 `LiveStore.xcdatamodel`；模型 XML 合法；`MigrationRecord` 含 `version:String` + `appliedAt:Date` | 通过 |
| Assets 三个 `Contents.json` 合法；`AccentColor` 为 #007AFF | 通过 |
| `Global.xcconfig` 含 `APP_GROUP` / Bundle ID / team 占位；Debug / Release `#include Global.xcconfig` | 通过 |
| 全仓 91 个 Swift 文件（App / Core / Features / Services / Network / Runtime / Signing / Automation / UI / Tests）大括号、圆括号全部平衡 | 通过 |
| 无 `DispatchQueue.main.async`；无 Mock / stub 业务数据；Core 不引用 Features / Services / Network / Runtime / Signing / Automation | 通过 |
| `project.pbxproj` 含 `PRODUCT_BUNDLE_IDENTIFIER`、`IPHONEOS_DEPLOYMENT_TARGET=17.5`、`INFOPLIST_FILE`、`CODE_SIGN_ENTITLEMENTS`、`SWIFT_VERSION=5.0`、同步组、`objectVersion = 73` | 通过 |
| 同步组覆盖 12 个目录（App / Automation / Core / Features / Network / Resources / Runtime / Services / Signing / Tests / UI / xcconfigs），均挂到 LiveStore target；`Info.plist` 与 entitlements 在同步例外集 | 通过 |
| `project.pbxproj` 对象 ID 定义唯一（37 个定义）、无悬空引用、大括号平衡 | 通过 |
| `LiveStore.xcscheme` 合法 XML，引用两个 target（`LiveStore.app` + `LiveStoreTests.xctest`）；workspace 合法 XML | 通过 |

**未做的验证（明确声明）：本机无 Xcode，未做真实编译。**
首个真实编译需远程仓库 + Actions（`xcodebuild -project LiveStore.xcodeproj
-scheme LiveStore build` 与 `xcodebuild test`），在有 Xcode 16 的机器或 CI 上跑。
首编译时重点确认两点：
1. `LiveStoreApp` 的 `@StateObject` 初始化与 `App` 协议的 `@MainActor` 隔离是否
   一致——若编译器报错，在 `LiveStoreApp.init` 上显式加 `@MainActor` 注解即可。
2. 同步组里的 `.xcdatamodeld` 是否被正确编译进 `LiveStore.momd`（单元测试
   `testMigrationRunnerAppliesIdentityStepOnce` 依赖它；测试 target 以
   `TEST_HOST` 挂在主 App 上，故 `NSPersistentContainer(name:)` 能找到模型）。

# LiveStore

统一应用重构（Phase 1：工程骨架）。

单 App、单 Bundle ID（`com.livestore.app`），最低 iOS 17.5。旧数据原地迁移
（情形 A，见 `docs/ARCHITECTURE.md` 与 Phase 0 的 `DATA_MIGRATION_PLAN.md`）。

## 打开方式

需要 macOS + Xcode 16：

```sh
open LiveStore.xcodeproj
```

或命令行（首个真实编译需在有 Xcode 的机器或 CI 上跑，本机无 Xcode）：

```sh
xcodebuild -project LiveStore.xcodeproj -scheme LiveStore -configuration Debug build
xcodebuild test -project LiveStore.xcodeproj -scheme LiveStore -destination 'platform=iOS Simulator,name=iPhone 16'
```

## 目录结构

| 目录 | 职责 |
|---|---|
| `LiveStore.xcodeproj/` | 统一工程：单一 App target `LiveStore` + 单元测试 target `LiveStoreTests` |
| `xcconfigs/` | `Global` / `Debug` / `Release` 构建配置 |
| `App/` | 入口：`@main`、AppDelegate 适配器、生命周期转发、DI 容器、导航路由 |
| `Core/` | 无业务依赖的基础层：全局状态、事件总线、任务管理、类型化配置、日志、统一错误、Core Data 栈与迁移执行器 |
| `Resources/` | `Info.plist`、entitlements、Assets（含 AppIcon 占位与 AccentColor） |
| `Features/`、`Services/`、`Network/`、`Runtime/`、`Signing/`、`Automation/`、`UI/` | 接口层与 UI 骨架（Phase 1 已落地，业务实现在 Phase 2–5） |
| `Tests/` | 单元测试 |

源码目录用 Xcode 16 文件系统同步组管理：往 `App/`、`Automation/`、`Core/`、
`Features/`、`Network/`、`Resources/`、`Runtime/`、`Services/`、`Signing/`、
`Tests/`、`UI/` 里加文件会自动同步进工程，不用改 `project.pbxproj`。

## 依赖方向

```
App → Core + 各模块协议（经 DependencyContainer 解析）
Features / Services / Network / Runtime / Signing / Automation → Core
Core → 只依赖 Foundation / SwiftUI / Combine / CoreData
```

Core 不引用任何 Features / Services / Network / Runtime / Signing / Automation。

## 关键决策

- Bundle ID 保持 `com.livestore.app`（D-04）；App Group `group.com.nicsrvdev.livestore`。
- 回环走通用接口，不硬编码 Loon（D-01）；网络不做 Native 模式（D-02）。
- 数据库用 Core Data（SS 已用，迁移成本最低），新库 `Database/LiveStore.sqlite`，
  位于 App Group 内，与 base 的 `Database/SideStore.sqlite` 同目录。
- 证书明文（`LCCertificateData` / `LCCertificatePassword`）不得进入新架构：
  迁移时一次性转入宿主专属 Keychain 并删除明文副本（S2）。

详见 `docs/ARCHITECTURE.md`。

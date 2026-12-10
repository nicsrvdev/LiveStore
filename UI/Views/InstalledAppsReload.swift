import CoreData
import SwiftUI

// MARK: - InstalledAppsReload（P8-015：导入后列表立即刷新）
//
// 根因：首页 / 我的应用只在 `.task` 里加载一次，安装 sheet
// 关闭、从源页返回、深链 / 快捷指令在后台装完都不重载，
// 新应用要重启才出现。
//
// 覆盖全部安装完成路径的机制（批量核对 2026-12-09）：
// 所有入口——文件 / 链接（InstallView）、我的应用导入
// （MyAppsView）、源内安装（SourceManagerStoreImpl）、
// 深链直达与待选择（LiveStoreAutomationService /
// ContentRootView）、快捷指令 InstallIPAIntent——最终都经
// InstallationService.install → record 阶段 →
// DatabaseStack.recordInstallation 落盘 InstalledApp 行。
// 因此以 Core Data 保存通知为全覆盖触发：只要同进程内
// InstalledApp 有增 / 改 / 删，列表立即重载，不依赖每个
// 入口各自记得通知。RefreshAttempt 增 / 改 / 删同样触发
// （D3）：刷新失败 / 拦截 / 客人记录只写历史行、可能不
// 动 InstalledApp，此前历史头不重载、停在「无记录」假
// 阳性；历史头与列表同走这一触发（MyApps 回调里两者
// 都重载，首页多载一次列表无害、由 ReloadGate 合并）。
// 再叠加三层冗余：
// - 显式通知 `installedAppsDidChange`：本文件范围内的
//   安装入口成功后主动发出（记录已存在且未变化等边角）；
// - 页面出现（onAppear）：从安装页 / 源页返回、sheet
//   关闭后回到列表时重载；
// - 回前台（scenePhase → active）：快捷指令 / 深链在
//   后台装完、进程被挂起错过保存通知时补载。
// 重复触发由 `ReloadGate` 合并：加载中再来的请求只记
// 一次待重跑，绝不并发跑两份加载，也不会丢掉最后一次。

extension Notification.Name {
    /// 已安装应用集合可能已变化（安装完成等）。
    static let installedAppsDidChange = Notification.Name(
        "LiveStore.installedAppsDidChange"
    )
}

enum InstalledAppsReload {

    /// 安装成功后主动广播（与数据库保存通知互为冗余）。
    static func notifyChanged() {
        NotificationCenter.default.post(
            name: .installedAppsDidChange, object: nil
        )
    }

    /// 数据库保存是否涉及已安装应用行或刷新历史行。
    ///
    /// - Parameter changedEntityNames: 保存通知里增 / 改 /
    ///   删对象的实体名集合；nil 表示通知信息不可解析，
    ///   此时宁可多载一次（fail-open），不能漏掉新应用。
    /// - RefreshAttempt（D3）：失败 / 拦截 / 客人刷新只写
    ///   历史行，历史头必须随之重载，不能停在「无记录」。
    static func shouldReload(changedEntityNames: Set<String>?) -> Bool {
        guard let changedEntityNames, !changedEntityNames.isEmpty else {
            return true
        }
        return changedEntityNames.contains("InstalledApp")
            || changedEntityNames.contains("RefreshAttempt")
    }

    /// 从 Core Data 保存通知提取变更实体名；信息缺失时
    /// 返回 nil（交给 `shouldReload` 按 fail-open 处理）。
    static func changedEntityNames(from notification: Notification) -> Set<String>? {
        guard let userInfo = notification.userInfo else { return nil }
        var names: Set<String> = []
        var sawAnyKey = false
        for key in [
            NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
        ] {
            guard let objects = userInfo[key] as? Set<NSManagedObject> else {
                continue
            }
            sawAnyKey = true
            for object in objects {
                if let name = object.entity.name {
                    names.insert(name)
                }
            }
        }
        return sawAnyKey ? names : nil
    }
}

/// 列表加载合并门：同一时刻只跑一份加载；加载期间到达
/// 的重载请求合并为一次待重跑，加载结束后补跑一次。
///
/// 纯值逻辑，单测钉死；视图模型在 MainActor 上持有。
struct ReloadGate: Equatable {
    /// 是否正在加载。
    private(set) var isLoading = false
    /// 加载期间是否又有重载请求（待补跑一次）。
    private(set) var hasPendingReload = false

    /// 请求一次加载。
    /// - Returns: true 表示调用方应立即开始加载；
    ///   false 表示已有加载在跑，本次已记为待补跑。
    mutating func request() -> Bool {
        if isLoading {
            hasPendingReload = true
            return false
        }
        isLoading = true
        return true
    }

    /// 一份加载结束。
    /// - Returns: true 表示期间有合并的请求，应立即补跑
    ///   一份；false 表示彻底空闲。
    mutating func finish() -> Bool {
        if hasPendingReload {
            hasPendingReload = false
            return true
        }
        isLoading = false
        return false
    }
}

/// 列表重载触发修饰器：页面出现 / 回前台 / 安装完成
/// 通知 / InstalledApp 或 RefreshAttempt 数据库保存，
/// 任一发生即回调。
private struct InstalledAppsReloadModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { action() }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active { action() }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: .installedAppsDidChange
                )
            ) { _ in
                action()
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: .NSManagedObjectContextDidSave
                )
            ) { notification in
                let names = InstalledAppsReload.changedEntityNames(
                    from: notification
                )
                if InstalledAppsReload.shouldReload(
                    changedEntityNames: names
                ) {
                    action()
                }
            }
    }
}

extension View {
    /// 已安装应用可能已变化时回调（P8-015，见文件头）。
    /// 回调须自行合并并发（视图模型 `ReloadGate`）。
    func onInstalledAppsMayHaveChanged(
        _ action: @escaping () -> Void
    ) -> some View {
        modifier(InstalledAppsReloadModifier(action: action))
    }
}

import Foundation
import UIKit

/// 场景生命周期转发：只做转发，不放业务逻辑。
///
/// `AppDelegate` 把 UIKit 的生命周期回调交到这里，这里再以事件形式发到
/// `EventBus`，由各模块自行订阅处理。Phase 5 起回前台触发自动续签
/// 检查与数据关闭恢复，后台 fetch 触发一次后台刷新。
public final class SceneLifecycle: Sendable {

    /// 只持有容器引用（`@MainActor` 类的引用本身可跨隔离域传递）；
    /// 所有对容器成员的访问都在 `@MainActor` 的 Task 里完成。
    private let container: DependencyContainer

    public init(container: DependencyContainer) {
        self.container = container
    }

    public func appDidBecomeActive() {
        Task { @MainActor [container] in
            container.logger.info("应用进入前台", category: .app)
            await container.eventBus.publish(.appDidBecomeActive)
            // 数据关闭恢复优先于自动续签（上一轮可能死在关数据状态）。
            await container.cellularToggleManager.restoreDataIfLeftOff()
            await container.autoRenewService?.checkAndRunIfDue()
        }
    }

    public func appDidEnterBackground() {
        Task { @MainActor [container] in
            container.logger.info("应用进入后台", category: .app)
            await container.eventBus.publish(.appDidEnterBackground)
        }
    }

    public func appWillTerminate() {
        // 开发者「退出时保留所选 App」（base LCKeepSelectedWhenQuit）：
        // 关时退出清掉 selected 交接，下次冷启动回 UI 而不是重进
        // 上次客人；经典重启动走 SIGKILL 不经此回调，不误清。
        // 同步直读标准 suite（终止回调里异步 Task 不保证跑完；
        // 键与 Configuration.lcKeepSelectedWhenQuit 同源）。
        if !UserDefaults.standard.bool(forKey: Configuration.Keys.lcKeepSelectedWhenQuit) {
            GuestLaunchEntry().clear()
        }
        Task { @MainActor [container] in
            container.logger.info("应用即将终止", category: .app)
            await container.eventBus.publish(.appWillTerminate)
        }
    }

    public func performBackgroundFetch(completion: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { @MainActor [container] in
            guard container.configuration.isBackgroundRefreshEnabled,
                  let refreshService = container.refreshService else {
                await container.eventBus.publish(.backgroundFetchCompleted(false))
                completion(.noData)
                return
            }
            let summary = try? await refreshService.refreshAll(method: .background)
            let didWork = (summary?.results.isEmpty == false)
            await container.eventBus.publish(.backgroundFetchCompleted(didWork))
            completion(didWork ? .newData : .noData)
        }
    }
}

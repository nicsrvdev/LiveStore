import Intents
import UIKit

/// UIKit 适配器：SwiftUI App 生命周期之外的入口。
///
/// 只做两件事：把生命周期回调转给 `SceneLifecycle`，把外部 URL 转给
/// `AppRouter`。不放业务逻辑；`container` 由 `LiveStoreApp.init` 绑定，
/// 绑定前收到的回调一律按“未处理”返回，不静默成功。
public final class AppDelegate: NSObject, UIApplicationDelegate {

    nonisolated(unsafe) private static var container: DependencyContainer?

    private var lifecycle: SceneLifecycle?

    /// 由 `LiveStoreApp.init` 在启动时调用一次。
    public static func bind(container: DependencyContainer) {
        self.container = container
    }

    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if let container = Self.container {
            lifecycle = SceneLifecycle(container: container)
        }
        return true
    }

    /// Legacy intent 分发（Wave 5b）：RefreshAll / ViewApp handler
    /// 由容器持有同一实例；未绑定时返回 nil（系统按未处理）。
    public func application(
        _ application: UIApplication,
        handlerFor intent: INIntent
    ) -> Any? {
        Self.container?.legacyIntentHandlers.handler(for: intent)
    }

    public func applicationDidBecomeActive(_ application: UIApplication) {
        lifecycle?.appDidBecomeActive()
    }

    public func applicationDidEnterBackground(_ application: UIApplication) {
        lifecycle?.appDidEnterBackground()
    }

    public func applicationWillTerminate(_ application: UIApplication) {
        lifecycle?.appWillTerminate()
    }

    public func application(
        _ application: UIApplication,
        performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        if let lifecycle {
            lifecycle.performBackgroundFetch(completion: completionHandler)
        } else {
            completionHandler(.noData)
        }
    }

    public func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        guard let container = Self.container else { return false }
        // 深链处理是异步的；返回值只表示“已接管该 URL”，处理结果由路由记录。
        Task { @MainActor [container] in
            _ = await container.router.handleURL(url)
        }
        return true
    }
}

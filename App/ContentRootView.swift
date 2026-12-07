import SwiftUI

/// 根视图：Phase 1 骨架的占位首页。
///
/// 只有一个 `NavigationStack` + 路由表；10 个逻辑屏的真实视图由 Phase 2
/// 的各 Features 模块提供，这里按路由显示明确的“Pending — Phase 2”占位，
/// 不写任何模拟业务数据。
public struct ContentRootView: View {

    @EnvironmentObject private var router: AppRouter

    public init() {}

    public var body: some View {
        NavigationStack(path: $router.path) {
            VStack(spacing: 16) {
                Text("LiveStore")
                    .font(.largeTitle)
                Text("Phase 1 工程骨架")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .navigationDestination(for: AppRouter.Route.self) { route in
                pendingView(for: route)
            }
        }
    }

    private func pendingView(for route: AppRouter.Route) -> some View {
        Text("\(routeTitle(route)) — Pending (Phase 2)")
            .foregroundStyle(.secondary)
    }

    private func routeTitle(_ route: AppRouter.Route) -> String {
        switch route {
        case .home: return "Home"
        case .apps: return "Apps"
        case .settings: return "Settings"
        case .categoryDetail(let id): return "Category \(id)"
        case .about: return "About"
        case .health: return "Health"
        case .sources: return "Sources"
        case .install: return "Install"
        case .history: return "History"
        case .account: return "Account"
        }
    }
}

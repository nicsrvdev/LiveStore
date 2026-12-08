import SwiftUI

/// 根视图：真实首页 + 路由表。
///
/// 根为 `HomeView`（服务由 `DependencyContainer` 注入）；10 个逻辑屏的
/// 路由目标均为 Phase 2 落地的真实视图，不再有 Pending 占位。
/// 数据库不可用时顶部显性提示（不得静默降级，见 `docs/ARCHITECTURE.md` §5）。
public struct ContentRootView: View {

    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var router: AppRouter

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if container.databaseStack == nil {
                databaseUnavailableBanner
            }
            NavigationStack(path: $router.path) {
                HomeView(
                    certificateService: container.certificateService,
                    installationService: container.installationService,
                    refreshService: container.refreshService,
                    database: container.databaseStack
                )
                .navigationDestination(for: AppRouter.Route.self) { route in
                    destinationView(for: route)
                }
            }
            // 回环配置 ViewModel：供设置 · 回环连接页读取（Phase 4）。
            .environmentObject(container.loopbackConfigViewModel)
            // 刷新中心 ViewModel：健康页 / 历史页 / My Apps 步进卡
            // 与刷新头读取（Phase 7 Wave 2）。
            .environmentObject(container.refreshCenterViewModel)
        }
    }

    /// 数据库不可用时的显性横幅：应用列表与刷新记录无法加载。
    private var databaseUnavailableBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(LS("app.database.unavailable"))
                .font(.system(size: 13))
                .multilineTextAlignment(.leading)
            Spacer()
        }
        .foregroundStyle(.white)
        .padding(.init(top: 10, leading: 16, bottom: 10, trailing: 16))
        .background(AppColors.warning)
    }

    @ViewBuilder
    private func destinationView(for route: AppRouter.Route) -> some View {
        switch route {
        case .home:
            HomeView(
                certificateService: container.certificateService,
                installationService: container.installationService,
                refreshService: container.refreshService,
                database: container.databaseStack
            )
        case .apps:
            MyAppsView(
                database: container.databaseStack,
                refreshService: container.refreshService,
                installationService: container.installationService
            )
        case .settings:
            SettingsView(certificateService: container.certificateService, accountViewModel: container.accountViewModel)
        case .categoryDetail(let id):
            if let kind = CategoryDetailKind(rawValue: id) {
                CategoryDetailView(kind: kind, certificateService: container.certificateService, accountViewModel: container.accountViewModel)
            } else {
                AppEmptyState(title: LS("app.unknown.route"), detail: id)
            }
        case .about:
            AboutView()
        case .health:
            HealthView()
        case .sources:
            SourcesView()
        case .install:
            InstallView(
                installationService: container.installationService,
                certificateService: container.certificateService
            )
        case .history:
            HistoryView()
        case .account:
            CategoryDetailView(kind: .account, certificateService: container.certificateService, accountViewModel: container.accountViewModel)
        }
    }
}

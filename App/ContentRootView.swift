import SwiftUI

/// 根视图：真实首页 + 路由表。
///
/// 根为 `HomeView`（服务由 `DependencyContainer` 注入）；10 个逻辑屏的
/// 路由目标均为 Phase 2 落地的真实视图，不再有 Pending 占位。
/// 数据库不可用时顶部显性提示（不得静默降级）。
/// 深链安装（P8-050 固定分流）恒直达容器，不经本视图弹选择。
public struct ContentRootView: View {

    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    /// 首启权限引导 sheet 是否呈现（判定见
    /// PermissionDecision.shouldShowOnboarding）。
    @State private var showPermissionOnboarding = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if container.databaseStack == nil {
                databaseUnavailableBanner
            }
            NavigationStack(path: $router.path) {
                homeView
                .navigationDestination(for: AppRouter.Route.self) { route in
                    destinationView(for: route)
                }
            }
            // 回环配置 ViewModel：供高级 · 连接配置页读取（Phase 4）。
            .environmentObject(container.loopbackConfigViewModel)
            // 刷新中心 ViewModel：健康页 / 历史页 / My Apps 步进卡
            // 与刷新头读取（Phase 7 Wave 2）。
            .environmentObject(container.refreshCenterViewModel)
            // 源管理 ViewModel：源页 / 源详情 / My Apps 更新分区
            // 读取（Wave 4b）。
            .environmentObject(container.sourceManagerViewModel)
            // 自动回环协调器：My Apps 黄色状态入口包裹与
            // 确认 / 空名弹窗经环境读取。
            .environmentObject(container.autoLoopbackCoordinator)
            // 自动回环弹窗单点呈现（确认 / 空名 / 开回环失败）：
            // 入口页只触发协调器状态，不各自挂弹窗。
            .autoLoopbackPrompts(
                coordinator: container.autoLoopbackCoordinator
            )
            // 统一权限服务：设置「权限」区经环境读取。
            .environment(\.permissionCenter, container.permissionCenter)
            // 首次安装引导（判定见 evaluatePermissionOnboarding）：
            // 全屏多步，免责步不可跳过，无下滑关闭；走完汇总页
            // 才落完成标记。中途杀进程下次启动按原判定再呈现。
            .fullScreenCover(isPresented: $showPermissionOnboarding) {
                OnboardingView(
                    center: container.permissionCenter,
                    accountViewModel: container.accountViewModel
                ) {
                    showPermissionOnboarding = false
                    container.completePermissionOnboarding()
                }
            }
        }
        // P8-017 健康药丸自动检测：启动立即检一次并监听网络
        // 路径变化；回前台补检（后台错过的路径变化在此兜底）。
        .task {
            // 自重装补关：上次由本应用开启未关的回环在新进程
            // 启动时提示补关（确认才跳，不自动跳转）。
            container.autoLoopbackCoordinator
                .checkLeftoverLoopbackOnForeground()
            // 软件源更新：启动自动查一次（失败只记日志）；
            // 结果进共享 updates，源页与首页同源呈现。
            container.sourceManagerViewModel.startAutomaticUpdateChecks()
            await evaluatePermissionOnboarding()
            container.refreshCenterViewModel.startAutoHealthChecks()
            // 启动 / 登录态恢复后：已登录但无可用活动证书
            // 时自动获取（P8-027），不靠用户去设置手动获取。
            // 判定在会话恢复（Keychain 重读）完成后进行，
            // 已有可用证 / 未登录不触发，失败入日志与状态行。
            await container.accountViewModel
                .ensureCertificateIfNeeded(trigger: .appLaunch)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                container.sourceManagerViewModel.handleAppBackground()
            }
            if newPhase == .active {
                // 回前台补关检查（同进程只弹一次，见协调器）。
                container.autoLoopbackCoordinator
                    .checkLeftoverLoopbackOnForeground()
                container.refreshCenterViewModel.handleAppForeground()
                // 后台回前台：距上次源更新检查 ≥12 小时
                // 才再查（节流在 ViewModel 内判定）。
                container.sourceManagerViewModel.handleAppForeground()
            }
        }
        // 启动错误弹窗：深链启动隐藏 / 锁定应用验证失败、启动
        // 入口分支失败都写 AppState.lastLaunchError，在此可见
        // 呈现（此前只写不呈现）；关闭即清除。
        .appAlert(
            title: LS("home.action.failed.title"),
            isPresented: Binding(
                get: { appState.lastLaunchError != nil },
                set: { if !$0 { appState.lastLaunchError = nil } }
            ),
            message: appState.lastLaunchError
        )
    }

    /// 首启权限引导判定：未完成且通知未决定（真首次启动）
    /// 才呈现；存量用户通知已决定则静默落完成标记不补弹。
    @MainActor
    private func evaluatePermissionOnboarding() async {
        guard !PermissionRecordStore.shared.onboardingCompleted,
              !showPermissionOnboarding
        else { return }
        await container.permissionCenter.refresh()
        let shouldShow = PermissionDecision.shouldShowOnboarding(
            completed: false,
            notificationStatus: container.permissionCenter
                .status(for: .notifications)
        )
        guard shouldShow else {
            container.completePermissionOnboarding()
            return
        }
        showPermissionOnboarding = true
    }

    private var homeView: HomeView {
        HomeView(
            certificateService: container.certificateService,
            installationService: container.installationService,
            runtimeService: container.runtimeService,
            enableJITAction: { bundleID in
                try await container.runtimeManagerStore.enableJIT(bundleID: bundleID, tool: .unspecified)
            },
            database: container.databaseStack,
            configuration: container.configuration,
            accountViewModel: container.accountViewModel,
            settingsViewModel: container.settingsDetailViewModel,
            containerService: container.containerService,
            onAutoRenewConfirm: {
                Task { await container.autoRenewService?.confirmCellularRenewal() }
            },
            onAutoRenewCancel: {
                container.autoRenewService?.dismissCellularPrompt()
            }
        )
    }

    /// 数据库不可用时的显性横幅：应用列表与刷新记录无法加载。
    /// 第二行小字显示真实错误（域 / 码 / 解析到的 group 与容器
    /// 状态），截图即可定案，不必再猜失败点（P8-001）。
    private var databaseUnavailableBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(LS("app.database.unavailable"))
                    .font(.system(size: 13))
                    .multilineTextAlignment(.leading)
                if let databaseError = container.databaseError {
                    Text(LocalizedText.string(
                        "app.database.unavailable.detail", databaseError
                    ))
                    .font(.system(size: 11, design: .monospaced))
                    .multilineTextAlignment(.leading)
                }
            }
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
            homeView
        case .apps:
            MyAppsView(
                database: container.databaseStack,
                installationService: container.installationService,
                configuration: container.configuration,
                accountViewModel: container.accountViewModel,
                settingsViewModel: container.settingsDetailViewModel,
                enableJITAction: { bundleID in
                    try await container.runtimeManagerStore.enableJIT(bundleID: bundleID, tool: .unspecified)
                }
            )
        case .settings:
            SettingsView(
                certificateService: container.certificateService,
                accountViewModel: container.accountViewModel,
                configuration: container.configuration,
                settingsViewModel: container.settingsDetailViewModel
            )
        case .categoryDetail(let id):
            if let kind = CategoryDetailKind(routeID: id) {
                CategoryDetailView(
                    kind: kind,
                    certificateService: container.certificateService,
                    accountViewModel: container.accountViewModel,
                    configuration: container.configuration,
                    settingsViewModel: container.settingsDetailViewModel
                )
            } else {
                AppEmptyState(title: LS("app.unknown.route"), detail: id)
            }
        case .about:
            AboutView()
        case .health:
            HealthView(
                configuration: container.configuration,
                settingsViewModel: container.settingsDetailViewModel
            )
        case .sources:
            // 深链/自动化入口与首页 + 同口径：装容器、不判健康（P8-066）。
            SourcesView(installTarget: .guest)
        case .install:
            InstallView(
                installationService: container.installationService,
                certificateService: container.certificateService
            )
        case .history:
            HistoryView()
        case .account:
            CategoryDetailView(
                kind: .account,
                certificateService: container.certificateService,
                accountViewModel: container.accountViewModel,
                configuration: container.configuration,
                settingsViewModel: container.settingsDetailViewModel
            )
        }
    }
}

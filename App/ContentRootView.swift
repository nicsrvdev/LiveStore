import SwiftUI

/// 根视图：真实首页 + 路由表。
///
/// 根为 `HomeView`（服务由 `DependencyContainer` 注入）；10 个逻辑屏的
/// 路由目标均为 Phase 2 落地的真实视图，不再有 Pending 占位。
/// 数据库不可用时顶部显性提示（不得静默降级）。
/// 深链暂存的待安装请求（D-11）在此呈现目标选择 sheet：
/// 用户选定后经安装管线安装（出下载步进卡），取消即放弃。
public struct ContentRootView: View {

    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var pendingInstallCenter: PendingInstallCenter
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    /// 深链安装失败说明（弹窗）；nil 表示未失败。
    @State private var pendingInstallError: String? = nil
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
            // 统一权限服务：设置「权限」区经环境读取。
            .environment(\.permissionCenter, container.permissionCenter)
            // 首启权限引导（与深链安装 sheet 挂不同视图节点，
            // 且判定延后到无待安装请求时，避免双 sheet 冲突）。
            // 下滑关闭等同跳过：落完成标记不每次弹。
            .sheet(
                isPresented: $showPermissionOnboarding,
                onDismiss: {
                    if !PermissionRecordStore.shared.onboardingCompleted {
                        container.completePermissionOnboarding()
                    }
                }
            ) {
                PermissionOnboardingView(
                    center: container.permissionCenter
                ) {
                    showPermissionOnboarding = false
                    container.completePermissionOnboarding()
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        // P8-017 健康药丸自动检测：启动立即检一次并监听网络
        // 路径变化；回前台补检（后台错过的路径变化在此兜底）。
        .task {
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
                container.refreshCenterViewModel.handleAppForeground()
                // 后台回前台：距上次源更新检查 ≥12 小时
                // 才再查（节流在 ViewModel 内判定）。
                container.sourceManagerViewModel.handleAppForeground()
            }
        }
        // 深链安装 sheet 处理完后补判首启引导（此前因双
        // sheet 冲突延后）。
        .onChange(of: pendingInstallCenter.pending.count) { _, count in
            if count == 0 {
                Task { await evaluatePermissionOnboarding() }
            }
        }
        // D-11 深链待安装：队首请求呈现选择 sheet，选定 / 取消
        // 后出队，下一条自动呈现。sheet 不可下滑误关——误关等同
        // 取消（放弃安装），与显式取消同语义。
        .sheet(item: pendingPresentedBinding) { request in
            InstallTargetChoiceView(
                sourceDescription: request.sourceURL.isFileURL
                    ? request.sourceURL.lastPathComponent
                    : request.sourceURL.absoluteString,
                onChoose: { target in
                    pendingInstallCenter.resolve(id: request.id)
                    Task { await installPending(request, target: target) }
                },
                onCancel: {
                    pendingInstallCenter.cancel(id: request.id)
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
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
        .appAlert(
            title: LS("install.failed.title"),
            isPresented: Binding(
                get: { pendingInstallError != nil },
                set: { if !$0 { pendingInstallError = nil } }
            ),
            message: pendingInstallError
        )
        // 源内安装待选择目标（D-11 needsChoice）单点呈现：
        // 首页更新箭头 / 源页更新列表 / MyApps 更新分区
        // 任一发起都在此出选择 sheet，不再各页重复绑定
        // 同一共享状态（多页同在导航栈时防重复呈现）。
        .sheet(item: sourcePendingChoiceBinding) { pending in
            InstallTargetChoiceView(
                sourceDescription: "\(pending.appName) \(pending.version)",
                onChoose: {
                    container.sourceManagerViewModel
                        .resolveInstallChoice(target: $0)
                },
                onCancel: {
                    container.sourceManagerViewModel.cancelInstallChoice()
                }
            )
            .presentationDetents([.medium])
        }
    }

    /// 源内安装待选择绑定：下滑关闭即取消该安装。
    private var sourcePendingChoiceBinding: Binding<PendingSourceInstall?> {
        Binding(
            get: { container.sourceManagerViewModel.pendingInstallChoice },
            set: {
                if $0 == nil {
                    container.sourceManagerViewModel.cancelInstallChoice()
                }
            }
        )
    }

    /// 首启权限引导判定：未完成且通知未决定（真首次启动）
    /// 才呈现；存量用户通知已决定则静默落完成标记不补弹；
    /// 有待安装请求时延后（队列清空后 onChange 补判）。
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
        guard pendingInstallCenter.presented == nil else { return }
        showPermissionOnboarding = true
    }

    /// 待安装队首的 sheet 绑定：下滑关闭即取消该请求。
    private var pendingPresentedBinding: Binding<PendingInstallRequest?> {
        Binding(
            get: { pendingInstallCenter.presented },
            set: { newValue in
                if newValue == nil,
                   let presented = pendingInstallCenter.presented {
                    pendingInstallCenter.cancel(id: presented.id)
                }
            }
        )
    }

    /// 执行一条已选定目标的深链安装（下载步进卡 + 真管线；
    /// 用户经下载细线取消时静默，不弹窗）。
    @MainActor
    private func installPending(
        _ request: PendingInstallRequest,
        target: InstallationTarget
    ) async {
        guard let installationService = container.installationService else {
            let message = LS("install.failed.title")
            UnifiedLogger.shared.error(
                presentedMessage: message,
                context: "深链安装失败（安装服务未接线）",
                category: .core
            )
            pendingInstallError = message
            return
        }
        let refreshCenter = container.refreshCenterViewModel
        refreshCenter.beginDownloadCard()
        let didStartAccessing = request.sourceURL.isFileURL
            ? request.sourceURL.startAccessingSecurityScopedResource()
            : false
        defer {
            if didStartAccessing {
                request.sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        do {
            _ = try await installationService.install(
                InstallationRequest(sourceURL: request.sourceURL, target: target)
            )
            refreshCenter.finishDownloadCard(success: true)
        } catch is CancellationError {
            refreshCenter.finishDownloadCard(success: false)
        } catch {
            // 安装管线失败已在 InstallationServiceImpl 记
            // error 日志，此处只弹窗呈现（P8-023）。
            refreshCenter.finishDownloadCard(success: false)
            pendingInstallError = error.localizedDescription
        }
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
            SourcesView()
        case .install:
            InstallView(
                installationService: container.installationService,
                certificateService: container.certificateService,
                database: container.databaseStack,
                configuration: container.configuration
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

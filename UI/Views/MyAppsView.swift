import SwiftUI
import UniformTypeIdentifiers

// MARK: - MyAppsView（我的应用）
//
// 原型：SCREEN_INVENTORY Screen 2（apps）。
// 结构：顶部三段式导航（文字返回「‹ 应用」+ 居中标题「我的应用」+
// 右侧蓝色实心 pill「全部刷新」）、刷新头、步骤卡、
// 「ID 签名安装」分组、导入 pill + 门控说明、「更新」区空态。
// 导航（NAVIGATION_MAP #6–#8）：文字返回 → 首页（真实导航栈回退）；
// 刷新头整块 → 刷新记录；「全部刷新」触发刷新流程（屏内步骤卡内展示进度）。
//
// 真实接线：
// - ID 签名安装列表：数据库 InstalledApp 记录中 target == sideloaded 的行，
//   每行显示名称、版本与证书剩余天数，刷新按钮接单应用刷新。
// - 刷新头（Phase 7 Wave 2）：读刷新历史头（上次刷新 · 方式 ·
//   时间 · 成败），整块点按进刷新记录；无记录如实显示无记录。
// - 全部刷新 / 单刷：经刷新中心 ViewModel（出步进卡、管线阶段
//   推进、完成清卡并更新历史头），失败时弹窗显示真实错误说明；
//   刷新后重读列表（证书到期日可能变化）。
// - 导入：文件选择器选 .ipa，先经 D-11 判定（询问关或活动
//   侧载 ≥3 直达容器，开且 <3 弹目标选择），再经安装管线
//   安装；进行中出下载步进卡，失败弹窗显示真实错误说明。
// - 长按行菜单：刷新 / 停用·启用 / 删除记录（无设备卸载
//   命令，只删记录，确认文案如实说明）。
// - 更新区（Wave 4b）：源管理更新检测真数据（已装版本 vs 源
//   最新版，Beta 通道消费在此）；无更新时真实空态。
// 刷新中心 ViewModel 经 environmentObject 注入；安装服务经 init
// 注入（可选）。服务不可用时对应按钮禁用并配门控说明，
// 不做假刷新、不写假步骤。

final class MyAppsViewModel: ObservableObject {
    /// ID 签名安装的应用列表（数据库 InstalledApp 记录，target == sideloaded）。
    @Published var signedApps: [InstalledAppListItem] = []
    /// 列表加载失败时的真实错误说明；nil 表示未失败。
    @Published var appsLoadError: String? = nil
    /// 是否正在全部刷新。
    @Published var isRefreshing: Bool = false
    /// 正在刷新的单个应用 Bundle ID 集合（行内刷新按钮转态用）。
    @Published var refreshingBundleIDs: Set<String> = []
    /// 是否正在导入安装。
    @Published var isImporting: Bool = false
    /// 刷新失败时的真实错误说明（弹窗展示）；nil 表示未失败。
    @Published var refreshError: String? = nil
    /// 是否展示刷新失败弹窗。
    @Published var showRefreshError: Bool = false
    /// 导入失败时的真实错误说明（弹窗展示）；nil 表示未失败。
    @Published var importError: String? = nil
    /// 是否展示导入失败弹窗。
    @Published var showImportError: Bool = false
    /// 是否展示文件选择器（导入 .ipa）。
    @Published var showImporter: Bool = false
    /// 待用户选择安装目标的来源（D-11）；nil 表示无选择 sheet。
    @Published var pendingChoice: PendingTargetChoice? = nil
    /// 待确认删除记录的应用；nil 表示无确认框。
    @Published var pendingDeleteRecord: InstalledAppListItem? = nil
    /// 菜单动作（停用 / 删除记录）失败说明；nil 表示未失败。
    @Published var actionError: String? = nil
    /// 是否展示菜单动作失败弹窗。
    @Published var showActionError: Bool = false
    /// 刷新头点按 → 刷新记录（真实导航栈跳转）。
    @Published var showHistory: Bool = false

    /// 列表加载合并门（P8-015）：多路重载触发合并，
    /// 不并发、不丢最后一次。仅 MainActor 上访问。
    private var reloadGate = ReloadGate()

    /// 加载 ID 签名安装列表。数据库未注入时列表保持空态。
    /// P8-015：经 ReloadGate 合并重复触发。
    @MainActor
    func loadApps(database: DatabaseStack?) async {
        guard reloadGate.request() else { return }
        repeat {
            if let database {
                do {
                    signedApps = try await fetchInstalledApps(database: database, target: .sideloaded)
                    appsLoadError = nil
                } catch {
                    UnifiedLogger.shared.error(error, context: "应用列表加载失败", category: .database)
                    appsLoadError = error.localizedDescription
                }
            }
        } while reloadGate.finish()
    }

    /// 刷新全部应用（经刷新中心，出步进卡），完成后重读列表。
    @MainActor
    func refreshAll(
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?,
        appState: AppState
    ) async {
        guard refreshCenter.canRefresh, !isRefreshing else { return }
        isRefreshing = true
        refreshError = nil
        do {
            let result = try await refreshCenter.refreshAll()
            appState.refreshState = result.failureCount == 0 ? .completed : .failed
            appState.lastRefreshDate = result.finishedAt
            appState.lastRefreshErrorCode = result.failureCount == 0 ? nil : AppError.runtime(reason: "").code
            if let firstFailure = result.results.first(where: { !$0.isSuccess }) {
                refreshError = firstFailure.errorDescription ?? LS("myapps.refresh.partial.failed")
                showRefreshError = true
            }
            await loadApps(database: database)
        } catch {
            UnifiedLogger.shared.error(error, context: "刷新全部应用失败", category: .refresh)
            appState.refreshState = .failed
            appState.lastRefreshDate = Date()
            appState.lastRefreshErrorCode = (error as? AppError)?.code ?? AppError.unknown(reason: "").code
            refreshError = error.localizedDescription
            showRefreshError = true
        }
        isRefreshing = false
    }

    /// 刷新单个应用（经刷新中心，出步进卡），完成后重读列表。
    @MainActor
    func refreshApp(
        bundleID: String,
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?,
        appState: AppState
    ) async {
        guard refreshCenter.canRefresh, !refreshingBundleIDs.contains(bundleID) else { return }
        refreshingBundleIDs.insert(bundleID)
        do {
            let result = try await refreshCenter.refresh(bundleID: bundleID)
            appState.lastRefreshDate = result.finishedAt
            if !result.isSuccess {
                refreshError = result.errorDescription ?? LS("myapps.refresh.partial.failed")
                showRefreshError = true
            }
            await loadApps(database: database)
        } catch {
            UnifiedLogger.shared.error(error, context: "刷新应用失败（\(bundleID)）", category: .refresh)
            refreshError = error.localizedDescription
            showRefreshError = true
        }
        refreshingBundleIDs.remove(bundleID)
    }

    /// 导入入口汇合点：D-11 判定后直达安装或弹目标选择。
    @MainActor
    func requestImport(
        fileURL: URL,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?,
        resolver: InstallTargetResolver
    ) async {
        switch await resolver.decision() {
        case .direct(let target):
            await importIPA(
                fileURL: fileURL, target: target,
                installationService: installationService,
                refreshCenter: refreshCenter, database: database
            )
        case .needsChoice:
            pendingChoice = PendingTargetChoice(sourceURL: fileURL)
        }
    }

    /// 导入一个 .ipa 文件并按选定目标安装，完成后重读列表。
    /// 进行中出下载步进卡（管线阶段推进），结束清卡；用户
    /// 经下载圆圈取消时静默回到空闲，不弹窗报失败。
    @MainActor
    func importIPA(
        fileURL: URL,
        target: InstallationTarget,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?
    ) async {
        guard let installationService, !isImporting else { return }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        refreshCenter.beginDownloadCard()
        let didStartAccessing = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { fileURL.stopAccessingSecurityScopedResource() }
        }
        do {
            _ = try await installationService.install(
                InstallationRequest(sourceURL: fileURL, target: target)
            )
            refreshCenter.finishDownloadCard(success: true)
            // P8-015：广播安装完成，首页列表同步重载
            //（客人目标时本页列表不变、首页出现新应用）。
            InstalledAppsReload.notifyChanged()
            await loadApps(database: database)
        } catch is CancellationError {
            refreshCenter.finishDownloadCard(success: false)
        } catch {
            refreshCenter.finishDownloadCard(success: false)
            importError = error.localizedDescription
            showImportError = true
        }
    }

    /// 停用 / 启用一个侧载应用（影响刷新与 D-11 计数）。
    @MainActor
    func setActive(
        _ app: InstalledAppListItem,
        active: Bool,
        database: DatabaseStack?
    ) async {
        guard let database else { return }
        do {
            _ = try await database.setAppActive(bundleID: app.id, active: active)
            await loadApps(database: database)
        } catch {
            UnifiedLogger.shared.error(error, context: "应用操作失败（\(app.id)）", category: .database)
            actionError = error.localizedDescription
            showActionError = true
        }
    }

    /// 删除侧载应用记录（应用本体仍在设备上，无卸载命令）。
    @MainActor
    func deleteRecord(
        _ app: InstalledAppListItem,
        database: DatabaseStack?
    ) async {
        guard let database else { return }
        do {
            _ = try await database.deleteInstalledApp(bundleID: app.id)
            await loadApps(database: database)
        } catch {
            UnifiedLogger.shared.error(error, context: "应用操作失败（\(app.id)）", category: .database)
            actionError = error.localizedDescription
            showActionError = true
        }
    }
}

struct MyAppsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var refreshCenter: RefreshCenterViewModel
    @EnvironmentObject private var sourceManager: SourceManagerViewModel
    @StateObject private var viewModel = MyAppsViewModel()
    @Environment(\.dismiss) private var dismiss

    private let database: DatabaseStack?
    private let installationService: (any InstallationService)?
    private let configuration: Configuration

    /// 创建我的应用视图。刷新经刷新中心 ViewModel
    ///（environmentObject）；安装服务可选注入，未注入时对应按钮
    /// 禁用并配门控说明，不做假刷新。`configuration` 供
    /// D-11 判定（询问开关）。
    init(
        database: DatabaseStack? = nil,
        installationService: (any InstallationService)? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.database = database
        self.installationService = installationService
        self.configuration = configuration
    }

    private var targetResolver: InstallTargetResolver {
        InstallTargetResolver(configuration: configuration, database: database)
    }

    /// 刷新头文案：读刷新历史头（上次刷新 · 方式 · 时间 · 成败）。
    private var refreshHeaderText: (title: String, subtitle: String, status: AppRefreshHeader.Status) {
        RefreshHistoryText.header(entry: refreshCenter.historyHeader)
    }

    /// 源内安装 D-11 待选择（My Apps 发起更新且需选择时呈现）。
    private var sourcePendingChoiceBinding: Binding<PendingSourceInstall?> {
        Binding(
            get: { sourceManager.pendingInstallChoice },
            set: { if $0 == nil { sourceManager.cancelInstallChoice() } }
        )
    }

    /// 更新分区（Wave 4b）：真更新行 + 一键更新；无更新空态。
    @ViewBuilder
    private var updatesSection: some View {
        if sourceManager.updates.isEmpty {
            AppEmptyState(
                title: LS("myapps.updates.empty.title"),
                detail: LS("myapps.updates.empty.detail")
            )
        } else {
            AppGroupCard {
                ForEach(
                    Array(sourceManager.updates.enumerated()),
                    id: \.element.id
                ) { index, update in
                    AppListRow(
                        title: update.appName,
                        subtitle: String(
                            format: LS("sources.detail.version.update"),
                            update.installedVersion,
                            update.latestVersion
                        ),
                        trailing: .value(LS("sources.detail.update.action")),
                        showsDivider: index < sourceManager.updates.count - 1
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        sourceManager.installUpdate(update)
                    }
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                refreshHeader
                stepCardSection
                AppSectionTitle(LS("myapps.section.signed"), isFirst: false)
                signedAppsSection
                importSection
                AppSectionTitle(LS("myapps.section.updates"))
                updatesSection
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                AppTextBack(parentTitle: LS("nav.parent.apps")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                Text(LS("myapps.title"))
                    .font(AppFont.centeredNavTitle())
                    .foregroundStyle(AppColors.label)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                AppPillButton(
                    title: LS("myapps.refresh.all"),
                    isEnabled: refreshCenter.canRefresh,
                    gateNote: refreshCenter.canRefresh ? nil : LS("myapps.refresh.gate.note")
                ) {
                    Task {
                        await viewModel.refreshAll(
                            refreshCenter: refreshCenter,
                            database: database,
                            appState: appState
                        )
                    }
                }
            }
        }
        .sheet(item: sourcePendingChoiceBinding) { pending in
            InstallTargetChoiceView(
                sourceDescription: "\(pending.appName) \(pending.version)",
                onChoose: { sourceManager.resolveInstallChoice(target: $0) },
                onCancel: { sourceManager.cancelInstallChoice() }
            )
            .presentationDetents([.medium])
        }
        // P8-015：首次出现 / 返回本页 / 回前台 / 安装完成
        // 通知 / InstalledApp 落盘，任一触发即重载列表与
        // 刷新头（覆盖全部安装入口，见 InstalledAppsReload）。
        .onInstalledAppsMayHaveChanged {
            Task {
                await viewModel.loadApps(database: database)
                await refreshCenter.reloadHistory()
            }
        }
        .fileImporter(
            isPresented: $viewModel.showImporter,
            allowedContentTypes: [UTType(filenameExtension: "ipa")].compactMap { $0 },
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    await viewModel.requestImport(
                        fileURL: url,
                        installationService: installationService,
                        refreshCenter: refreshCenter,
                        database: database,
                        resolver: targetResolver
                    )
                }
            case .failure(let error):
                viewModel.importError = error.localizedDescription
                viewModel.showImportError = true
            }
        }
        .appAlert(
            title: LS("myapps.refresh.failed.title"),
            isPresented: $viewModel.showRefreshError,
            message: viewModel.refreshError
        )
        .sheet(item: $viewModel.pendingChoice) { choice in
            InstallTargetChoiceView(
                sourceDescription: choice.sourceDescription,
                onChoose: { target in
                    viewModel.pendingChoice = nil
                    Task {
                        await viewModel.importIPA(
                            fileURL: choice.sourceURL, target: target,
                            installationService: installationService,
                            refreshCenter: refreshCenter,
                            database: database
                        )
                    }
                },
                onCancel: { viewModel.pendingChoice = nil }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            LS("myapps.delete.record.confirm.title"),
            isPresented: Binding(
                get: { viewModel.pendingDeleteRecord != nil },
                set: { if !$0 { viewModel.pendingDeleteRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let app = viewModel.pendingDeleteRecord {
                Button(LS("myapps.menu.delete.record"), role: .destructive) {
                    viewModel.pendingDeleteRecord = nil
                    Task { await viewModel.deleteRecord(app, database: database) }
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                viewModel.pendingDeleteRecord = nil
            }
        } message: {
            if let app = viewModel.pendingDeleteRecord {
                Text(LS("myapps.delete.record.confirm.message")
                    .replacingOccurrences(of: "%@", with: app.name))
            }
        }
        .appAlert(
            title: LS("home.action.failed.title"),
            isPresented: $viewModel.showActionError,
            message: viewModel.actionError
        )
        .appAlert(
            title: LS("myapps.import.failed.title"),
            isPresented: $viewModel.showImportError,
            message: viewModel.importError
        )
    }

    // MARK: - 刷新头（整块可点 → 刷新记录）

    private var refreshHeader: some View {
        AppRefreshHeader(
            title: refreshHeaderText.title,
            subtitle: refreshHeaderText.subtitle,
            status: refreshHeaderText.status
        ) {
            viewModel.showHistory = true
        }
        .navigationDestination(isPresented: $viewModel.showHistory) {
            HistoryView()
        }
    }

    // MARK: - 步骤卡（单卡一任务；空闲隐藏，finish 后清卡）

    @ViewBuilder
    private var stepCardSection: some View {
        if let stepCard = refreshCenter.stepCard {
            AppStepCard(state: stepCard)
        }
    }

    // MARK: - ID 签名安装分组（业务数据区：真实已安装应用）

    @ViewBuilder
    private var signedAppsSection: some View {
        if let loadError = viewModel.appsLoadError {
            AppErrorView(title: LS("common.load.failed.title"), detail: loadError)
        } else if viewModel.signedApps.isEmpty {
            AppEmptyState(
                title: LS("myapps.signed.empty.title"),
                detail: LS("myapps.signed.empty.detail")
            )
        } else {
            AppGroupCard {
                ForEach(Array(viewModel.signedApps.enumerated()), id: \.element.id) { index, app in
                    MyAppRow(
                        name: app.name,
                        subtitle: signedAppSubtitle(for: app),
                        iconData: app.iconData,
                        isRefreshing: viewModel.refreshingBundleIDs.contains(app.id),
                        isRefreshDisabled: !refreshCenter.canRefresh || viewModel.isRefreshing
                    ) {
                        Task {
                            await viewModel.refreshApp(
                                bundleID: app.id,
                                refreshCenter: refreshCenter,
                                database: database,
                                appState: appState
                            )
                        }
                    }
                    .opacity(app.isActive ? 1 : 0.55)
                    .contextMenu {
                        ForEach(menuActions(for: app), id: \.self) { action in
                            menuButton(action, app: app)
                        }
                    }
                    if index < viewModel.signedApps.count - 1 {
                        Divider().padding(.leading, 53)
                    }
                }
            }
        }
    }

    /// 已安装应用行副标题：版本 + 证书剩余天数（真实值，无到期日时只显示版本）。
    private func signedAppSubtitle(for app: InstalledAppListItem) -> String {
        let base = app.subtitle
        guard let days = app.daysRemaining else { return base }
        let daysText = LS("myapps.app.days.remaining").replacingOccurrences(of: "%lld", with: "\(days)")
        return "\(base) · \(daysText)"
    }

    // MARK: - 长按菜单（只放真动作，判定见 AppMenuAvailability）

    private func menuActions(for app: InstalledAppListItem) -> [AppMenuAction] {
        AppMenuAvailability.actions(
            target: .sideloaded,
            isHidden: app.isHidden,
            isActive: app.isActive,
            canLaunch: false,
            canRefresh: refreshCenter.canRefresh && !viewModel.isRefreshing,
            canModify: database != nil
        )
    }

    @ViewBuilder
    private func menuButton(_ action: AppMenuAction, app: InstalledAppListItem) -> some View {
        switch action {
        case .refresh:
            Button(action: {
                Task {
                    await viewModel.refreshApp(
                        bundleID: app.id,
                        refreshCenter: refreshCenter,
                        database: database,
                        appState: appState
                    )
                }
            }) {
                Label(LS("home.menu.refresh"), systemImage: "arrow.clockwise")
            }
        case .deactivate, .activate:
            Button(action: {
                Task {
                    await viewModel.setActive(
                        app, active: action == .activate, database: database
                    )
                }
            }) {
                Label(
                    LS(action == .activate ? "myapps.menu.activate" : "myapps.menu.deactivate"),
                    systemImage: action == .activate ? "checkmark.circle" : "pause.circle"
                )
            }
        case .deleteRecord:
            Button(role: .destructive, action: {
                viewModel.pendingDeleteRecord = app
            }) {
                Label(LS("myapps.menu.delete.record"), systemImage: "trash")
            }
        case .launch, .containers, .openDataFolder, .copyLaunchURL, .hide, .unhide, .deleteGuest:
            // 客人动作不在侧载菜单出现（判定函数保证；
            // 侧载刷新保留，P8-019 只去客人刷新）。
            EmptyView()
        }
    }

    // MARK: - 导入 pill（服务不可用时禁用 + 门控说明）

    private var importSection: some View {
        AppPillButton(
            title: LS("myapps.import.title"),
            systemImage: "plus",
            isEnabled: installationService != nil,
            gateNote: installationService == nil ? LS("myapps.import.gate.note") : nil
        ) {
            viewModel.showImporter = true
        }
        .padding(.top, 4)
    }
}

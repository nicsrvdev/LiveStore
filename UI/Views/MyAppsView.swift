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
// 真实接线（Wave 6）：
// - ID 签名安装列表：数据库 InstalledApp 记录中 target == sideloaded 的行，
//   每行显示名称、版本与证书剩余天数，刷新按钮接单应用刷新。
// - 刷新头：`AppState.lastRefreshDate` / `lastRefreshErrorCode` 的真实记录；
//   无记录时保持原 Pending 文案。
// - 全部刷新：经 RefreshService.refreshAll()，进行中在屏内步骤卡展示，
//   失败时弹窗显示真实错误说明；刷新后重读列表（证书到期日可能变化）。
// - 导入：文件选择器选 .ipa，经安装管线以 ID 签名安装；进行中在屏内
//   步骤卡展示，失败时弹窗显示真实错误说明。
// - 更新区：应用更新检测服务尚未落地，保持真实空态，不编造更新。
// 服务经 init 注入（可选，默认为 nil）；Wave 7 在 ContentRootView
// 接线依赖注入容器的真实服务。服务未注入时对应按钮禁用并
// 配门控说明，不做假刷新、不写假步骤。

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
    /// 刷新头点按 → 刷新记录（真实导航栈跳转）。
    @Published var showHistory: Bool = false

    /// 进行中的步骤流程；nil = 无进行中任务（显示 Pending 空态）。
    var activeFlow: AppStepCard.Flow? {
        if isRefreshing { return .refresh }
        if isImporting { return .download }
        return nil
    }

    /// 步骤卡说明文字：进行中的真实状态。
    var stepNote: String {
        if isRefreshing { return LS("myapps.refresh.running") }
        if isImporting { return LS("myapps.import.running") }
        return LS("stepcard.note.pending")
    }

    /// 加载 ID 签名安装列表。数据库未注入时列表保持空态。
    @MainActor
    func loadApps(database: DatabaseStack?) async {
        guard let database else { return }
        do {
            signedApps = try await fetchInstalledApps(database: database, target: .sideloaded)
            appsLoadError = nil
        } catch {
            appsLoadError = error.localizedDescription
        }
    }

    /// 刷新全部应用（经刷新服务），完成后重读列表。
    @MainActor
    func refreshAll(
        refreshService: (any RefreshService)?,
        database: DatabaseStack?,
        appState: AppState
    ) async {
        guard let refreshService, !isRefreshing else { return }
        isRefreshing = true
        refreshError = nil
        do {
            let result = try await refreshService.refreshAll()
            appState.refreshState = result.failureCount == 0 ? .completed : .failed
            appState.lastRefreshDate = result.finishedAt
            appState.lastRefreshErrorCode = result.failureCount == 0 ? nil : AppError.runtime(reason: "").code
            if let firstFailure = result.results.first(where: { !$0.isSuccess }) {
                refreshError = firstFailure.errorDescription ?? LS("myapps.refresh.partial.failed")
                showRefreshError = true
            }
            await loadApps(database: database)
        } catch {
            appState.refreshState = .failed
            appState.lastRefreshDate = Date()
            appState.lastRefreshErrorCode = (error as? AppError)?.code ?? AppError.unknown(reason: "").code
            refreshError = error.localizedDescription
            showRefreshError = true
        }
        isRefreshing = false
    }

    /// 刷新单个应用（经刷新服务），完成后重读列表。
    @MainActor
    func refreshApp(
        bundleID: String,
        refreshService: (any RefreshService)?,
        database: DatabaseStack?,
        appState: AppState
    ) async {
        guard let refreshService, !refreshingBundleIDs.contains(bundleID) else { return }
        refreshingBundleIDs.insert(bundleID)
        do {
            let result = try await refreshService.refresh(bundleID: bundleID)
            appState.lastRefreshDate = result.finishedAt
            if !result.isSuccess {
                refreshError = result.errorDescription ?? LS("myapps.refresh.partial.failed")
                showRefreshError = true
            }
            await loadApps(database: database)
        } catch {
            refreshError = error.localizedDescription
            showRefreshError = true
        }
        refreshingBundleIDs.remove(bundleID)
    }

    /// 导入一个 .ipa 文件并以 ID 签名安装，完成后重读列表。
    @MainActor
    func importIPA(
        fileURL: URL,
        installationService: (any InstallationService)?,
        database: DatabaseStack?
    ) async {
        guard let installationService, !isImporting else { return }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        let didStartAccessing = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { fileURL.stopAccessingSecurityScopedResource() }
        }
        do {
            _ = try await installationService.install(
                InstallationRequest(sourceURL: fileURL, target: .sideloaded)
            )
            await loadApps(database: database)
        } catch {
            importError = error.localizedDescription
            showImportError = true
        }
    }
}

struct MyAppsView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel = MyAppsViewModel()
    @Environment(\.dismiss) private var dismiss

    private let database: DatabaseStack?
    private let refreshService: (any RefreshService)?
    private let installationService: (any InstallationService)?

    /// 创建我的应用视图。服务均为可选注入（Wave 7 接线真实服务）；
    /// 未注入时对应按钮禁用并配门控说明，不做假刷新。
    init(
        database: DatabaseStack? = nil,
        refreshService: (any RefreshService)? = nil,
        installationService: (any InstallationService)? = nil
    ) {
        self.database = database
        self.refreshService = refreshService
        self.installationService = installationService
    }

    /// 刷新头标题：有真实刷新记录时带上次刷新时间，否则为 Pending 文案。
    private var refreshHeaderTitle: String {
        guard let lastRefreshDate = appState.lastRefreshDate else {
            return LS("myapps.refresh.header.title")
        }
        let dateText = lastRefreshDate.formatted(date: .abbreviated, time: .shortened)
        return LS("myapps.refresh.last.title").replacingOccurrences(of: "%@", with: dateText)
    }

    /// 刷新头副标题与状态：按上次刷新的真实成败。
    private var refreshHeaderSubtitle: (text: String, status: AppRefreshHeader.Status) {
        guard appState.lastRefreshDate != nil else {
            return (LS("myapps.refresh.header.subtitle"), .unknown)
        }
        if appState.lastRefreshErrorCode == nil {
            return (LS("myapps.refresh.last.success"), .success)
        }
        return (LS("myapps.refresh.last.failed"), .failure)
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
                AppEmptyState(
                    title: LS("myapps.updates.empty.title"),
                    detail: LS("myapps.updates.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §6 · 应用更新检测 / 更新页（自动检查更新）"
                )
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
                    isEnabled: refreshService != nil,
                    gateNote: refreshService == nil ? LS("myapps.refresh.gate.note") : nil
                ) {
                    Task {
                        await viewModel.refreshAll(
                            refreshService: refreshService,
                            database: database,
                            appState: appState
                        )
                    }
                }
            }
        }
        .task {
            await viewModel.loadApps(database: database)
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
                    await viewModel.importIPA(
                        fileURL: url,
                        installationService: installationService,
                        database: database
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
        .appAlert(
            title: LS("myapps.import.failed.title"),
            isPresented: $viewModel.showImportError,
            message: viewModel.importError
        )
    }

    // MARK: - 刷新头（整块可点 → 刷新记录）

    private var refreshHeader: some View {
        AppRefreshHeader(
            title: refreshHeaderTitle,
            subtitle: refreshHeaderSubtitle.text,
            status: refreshHeaderSubtitle.status
        ) {
            viewModel.showHistory = true
        }
        .navigationDestination(isPresented: $viewModel.showHistory) {
            HistoryView()
        }
    }

    // MARK: - 步骤卡（无进行中任务时为 Pending 空态；无流程切换 chip）

    @ViewBuilder
    private var stepCardSection: some View {
        if let flow = viewModel.activeFlow {
            // 步骤进度来自真实任务的进行状态；管线分步进度由任务管理器
            // 驱动，视图层不直接持有任务管理器（见 Wave 6 报告），
            // 此处只展示“进行中”的真实状态，不编造当前步骤。
            AppStepCard(
                flow: flow,
                currentStepIndex: nil,
                failedStepIndex: nil,
                note: viewModel.stepNote
            )
        } else {
            AppEmptyState(
                title: LS("myapps.stepcard.empty.title"),
                detail: LS("myapps.stepcard.empty.detail"),
                featureRef: "FEATURE_INVENTORY §2 · 单步进卡片（每任务一张嵌入式进度卡）"
            )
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
                detail: LS("myapps.signed.empty.detail"),
                featureRef: "FEATURE_INVENTORY §4 · 已安装应用列表（活动 / 非活动 / 可更新分组）"
            )
        } else {
            AppGroupCard {
                ForEach(Array(viewModel.signedApps.enumerated()), id: \.element.id) { index, app in
                    MyAppRow(
                        name: app.name,
                        subtitle: signedAppSubtitle(for: app),
                        isRefreshing: viewModel.refreshingBundleIDs.contains(app.id),
                        isRefreshDisabled: refreshService == nil || viewModel.isRefreshing
                    ) {
                        Task {
                            await viewModel.refreshApp(
                                bundleID: app.id,
                                refreshService: refreshService,
                                database: database,
                                appState: appState
                            )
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

    // MARK: - 导入 pill（服务未接线时禁用 + 门控说明）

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

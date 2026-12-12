import SwiftUI
import UniformTypeIdentifiers

// MARK: - MyAppsView（我的应用）
//
// 原型：SCREEN_INVENTORY Screen 2（apps）。
// 结构：顶部三段式导航（文字返回「‹ 应用」+ 居中「健康检查」
// 状态药丸 + 右侧蓝色实心 pill「全部刷新」）、刷新头、步骤卡、
// 「ID 签名安装」分组、导入 pill + 门控说明、「更新」区空态。
// 导航（NAVIGATION_MAP #6–#8）：文字返回 → 首页（真实导航栈回退）；
// 顶部健康药丸点击下拉半屏状态详情（HealthStatusSheet，
// srv 2026-12-10；呼吸灯颜色与首页「ID签」药丸同源
// AppState.healthVerdict）；刷新头整块 → 刷新记录；
// 「全部刷新」触发刷新流程（屏内步骤卡内展示进度）。
//
// 真实接线：
// - ID 签名安装列表：数据库 InstalledApp 记录中 target == sideloaded 的行，
//   每行显示名称、版本与剩余时间逐秒倒计时（不取整天数，
//   见 RemainingCountdown），刷新按钮接单应用刷新；
//   宿主自条目（HostSelfEntry 读 embedded 描述文件生成）
//   置顶显示并可刷新自续签，不可停用 / 删除（原版语义）。
// - 刷新头（Phase 7 Wave 2）：读刷新历史头（上次刷新 · 方式 ·
//   时间 · 成败），整块点按进刷新记录；无记录如实显示无记录。
// - 全部刷新 / 单刷：经刷新中心 ViewModel（出步进卡、管线阶段
//   推进、完成清卡并更新历史头），失败时弹窗显示真实错误说明；
//   刷新后重读列表（证书到期日可能变化）。蜂窝下执行前先弹
//   转跳确认（手动提示门，见刷新中心 Store），确认才转跳
//   快捷指令开关数据，取消不执行、不反复弹；转跳总开关关 /
//   网络不可知诚实告知且不执行。
// - 导入：文件选择器选 .ipa，该入口必定是侧载（srv
//   2026-12-10），不弹容器/侧载二选一，直接经安装管线侧载
//   安装；健康红或免费帐户满 3 个时导入按钮变灰锁住
//   （P8-050 侧载门控），进行中出下载步进卡，失败弹窗
//   显示真实错误说明。其他入口同样固定分流，不弹选择：
//   首页 + 安装恒直达容器，源内首次安装恒直达侧载，
//   深链恒直达容器。
// - 长按行菜单：刷新 / 停用·启用 / 删除记录（无设备卸载
//   命令，只删记录，确认文案如实说明）。
// - 更新区（Wave 4b）：源管理更新检测真数据（已装版本 vs 源
//   最新版，Beta 通道消费在此），仅侧载安装的应用更新
//   （客人更新在首页图标 / 源页，不进侧载页）；无侧载
//   更新时真实空态。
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
    /// 长按「导入更新」的目标应用（P8-067）；nil 表示文件
    /// 选择器走普通导入。菜单点按时置位，导入按钮点按时
    /// 清除，选择器完成（成功或取消）后清除。
    @Published var pendingUpdateApp: InstalledAppListItem? = nil
    /// 待确认删除记录的应用；nil 表示无确认框。
    @Published var pendingDeleteRecord: InstalledAppListItem? = nil
    /// 待展示信息的应用（P8-053）；nil 表示无信息弹窗。
    @Published var pendingInfoApp: InstalledAppListItem? = nil
    /// 菜单动作（停用 / 删除记录）失败说明；nil 表示未失败。
    @Published var actionError: String? = nil
    /// 是否展示菜单动作失败弹窗。
    @Published var showActionError: Bool = false
    /// 刷新头点按 → 刷新记录（真实导航栈跳转）。
    @Published var showHistory: Bool = false

    /// 列表加载合并门（P8-015）：多路重载触发合并，
    /// 不并发、不丢最后一次。仅 MainActor 上访问。
    private var reloadGate = ReloadGate()

    /// 宿主自描述提供者（自条目生成原料；测试注入固定值或 nil）。
    private let hostDescriptorProvider: @Sendable () -> HostAppDescriptor?

    init(
        hostDescriptorProvider: @escaping @Sendable () -> HostAppDescriptor? = {
            HostSelfEntry.currentDescriptor()
        }
    ) {
        self.hostDescriptorProvider = hostDescriptorProvider
    }

    /// 宿主 Bundle ID（无自描述时为 nil）；自条目识别用。
    var hostBundleID: String? {
        hostDescriptorProvider()?.bundleIdentifier
    }

    /// 某行是否为宿主自条目。
    func isHostApp(_ app: InstalledAppListItem) -> Bool {
        HostSelfEntry.isHost(bundleID: app.id, descriptor: hostDescriptorProvider())
    }

    /// 自条目置顶（原版 My Apps 宿主在最前），其余保持
    /// 数据库名称序。纯函数，单测钉死。
    static func pinningHostFirst(
        _ apps: [InstalledAppListItem],
        hostBundleID: String?
    ) -> [InstalledAppListItem] {
        guard let hostBundleID,
              let index = apps.firstIndex(where: { $0.id == hostBundleID }),
              index != 0 else {
            return apps
        }
        var apps = apps
        let host = apps.remove(at: index)
        apps.insert(host, at: 0)
        return apps
    }

    /// 侧载行长按菜单：宿主自条目只留刷新 + 导入更新
    /// （srv 2026-12-12：宿主也要能长按选包自更新；自装
    /// 由管线按 Bundle ID 判定），不可停用 / 删除（原版
    /// 语义）；普通条目走共用判定。
    static func menuActions(
        isHost: Bool,
        isHidden: Bool,
        isActive: Bool,
        canRefresh: Bool,
        canModify: Bool,
        canEnableJIT: Bool = false,
        canReinstallFromSource: Bool = false,
        canImportUpdate: Bool = false
    ) -> [AppMenuAction] {
        let actions = AppMenuAvailability.actions(
            target: .sideloaded,
            isHidden: isHidden,
            isActive: isActive,
            canLaunch: false,
            canRefresh: canRefresh,
            canModify: canModify,
            canEnableJIT: canEnableJIT,
            canReinstallFromSource: canReinstallFromSource,
            canImportUpdate: canImportUpdate
        )
        guard isHost else { return actions }
        return actions.filter { $0 == .refresh || $0 == .importUpdate }
    }

    /// 加载 ID 签名安装列表。数据库未注入时列表保持空态。
    /// 加载前确保宿主自条目记录存在（读 embedded 描述文件
    /// 到期日生成，见 HostSelfEntry），宿主行置顶、倒计时与
    /// 普通条目同源（数据库过期日）；生成失败记日志但不
    /// 拖垮列表，其余条目照常显示。
    /// P8-015：经 ReloadGate 合并重复触发。
    @MainActor
    func loadApps(database: DatabaseStack?) async {
        guard reloadGate.request() else { return }
        repeat {
            if let database {
                do {
                    _ = try await HostSelfEntry.ensureRecord(
                        database: database,
                        descriptor: hostDescriptorProvider()
                    )
                } catch {
                    UnifiedLogger.shared.error(
                        error, context: "宿主自条目生成失败", category: .database
                    )
                }
                do {
                    let apps = try await fetchInstalledApps(database: database, target: .sideloaded)
                    signedApps = Self.pinningHostFirst(apps, hostBundleID: hostBundleID)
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
            if result.results.isEmpty {
                // 空批次（D11）：无活动侧载应用，Store 未弹
                // 转跳确认、未进管线；直接给无可刷新说明，
                // 不报刷新成功、也不记刷新状态。
                refreshError = LS("automation.summary.noAppsToRefresh")
                showRefreshError = true
                isRefreshing = false
                return
            }
            appState.refreshState = result.failureCount == 0 ? .completed : .failed
            appState.lastRefreshDate = result.finishedAt
            appState.lastRefreshErrorCode = result.failureCount == 0 ? nil : AppError.runtime(reason: "").code
            if let firstFailure = result.results.first(where: { !$0.isSuccess }) {
                refreshError = firstFailure.errorDescription ?? LS("myapps.refresh.partial.failed")
                showRefreshError = true
            }
            await loadApps(database: database)
        } catch is CancellationError {
            // 蜂窝转跳确认被取消（或总开关关 / 网络不可知
            // 告知后未执行）：静默回到空闲，不报刷新失败、
            // 不改刷新状态，同一次触发不再反复弹窗。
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
        } catch is CancellationError {
            // 蜂窝转跳确认被取消（或告知后未执行）：静默
            // 回到空闲，不报刷新失败、不反复弹窗。
        } catch {
            UnifiedLogger.shared.error(error, context: "刷新应用失败（\(bundleID)）", category: .refresh)
            refreshError = error.localizedDescription
            showRefreshError = true
        }
        refreshingBundleIDs.remove(bundleID)
    }

    /// 导入入口汇合点：P8-050 固定分流——侧载页导入恒直达侧载。
    /// 门控在导入按钮上（健康红 / 免费帐户满 3 个时锁住），
    /// 此处不再判定目标。
    @MainActor
    func requestImport(
        fileURL: URL,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?
    ) async {
        await importIPA(
            fileURL: fileURL, target: .sideloaded,
            installationService: installationService,
            refreshCenter: refreshCenter, database: database
        )
    }

    /// 长按「导入更新」（P8-067）：先解析所选 .ipa 的 Bundle
    /// ID 与目标应用核对（精确或剥团队后缀），不匹配诚实
    /// 拒绝——更新已装应用不占新名额，但不能借此入口绕过
    /// 满 3 门控装新应用；匹配才走普通侧载导入管线覆盖。
    @MainActor
    func requestImportUpdate(
        app: InstalledAppListItem,
        fileURL: URL,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel,
        database: DatabaseStack?
    ) async {
        guard let installationService, !isImporting else { return }
        let didStartAccessing = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { fileURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let metadata = try await installationService.parse(ipaURL: fileURL)
            guard Self.ipaMatchesApp(
                recordID: app.id,
                ipaBundleIdentifier: metadata.bundleIdentifier
            ) else {
                importError = LS("myapps.import.update.mismatch")
                showImportError = true
                return
            }
        } catch {
            importError = error.localizedDescription
            showImportError = true
            return
        }
        await importIPA(
            fileURL: fileURL, target: .sideloaded,
            installationService: installationService,
            refreshCenter: refreshCenter, database: database
        )
    }

    /// 导入更新的包与应用是否同一应用（纯函数，P8-067）：
    /// 记录 ID 与包 Bundle ID 精确相等（大小写不敏感），或
    /// 记录 ID = 包 ID + "." + 10 位团队后缀（重签 ID 形态，
    /// 与 SourceBundleIDMatcher 同口径：后缀恰 10 位小写字母
    /// 数字、非已知扩展后缀）。
    static func ipaMatchesApp(
        recordID: String,
        ipaBundleIdentifier: String
    ) -> Bool {
        let record = recordID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let ipa = ipaBundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !record.isEmpty, !ipa.isEmpty else { return false }
        if record == ipa { return true }
        let prefix = ipa + "."
        guard record.hasPrefix(prefix) else { return false }
        let suffix = String(record.dropFirst(prefix.count))
        let knownExtensionSuffixes: Set<String> = [
            "liveprocess", "livestorewidget", "widget", "widgets",
            "livewidget", "intents", "intent", "share",
            "shareextension", "notificationservice",
            "notificationcontent", "messages", "stickers",
            "watchkitapp", "watchapp", "complication",
            "fileprovider", "networkextension", "tunnel",
            "broadcast", "clip", "appclip", "tests", "uitests",
            "extension", "appex",
        ]
        guard suffix.count == 10,
              !suffix.contains("."),
              !knownExtensionSuffixes.contains(suffix)
        else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    /// 导入一个 .ipa 文件并按入口分类判定目标（侧载）安装，
    /// 完成后重读列表。
    /// 进行中出下载步进卡（管线阶段推进），结束清卡；用户
    /// 经下载细线取消时静默回到空闲，不弹窗报失败。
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
            // P8-015：广播安装完成，首页列表同步重载。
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

    /// 停用 / 启用一个侧载应用（影响刷新与侧载门控计数）。
    /// 宿主自条目不可停用（原版语义），直接拒绝。
    @MainActor
    func setActive(
        _ app: InstalledAppListItem,
        active: Bool,
        database: DatabaseStack?
    ) async {
        guard let database, !isHostApp(app) else { return }
        do {
            _ = try await database.setAppActive(bundleID: app.id, active: active)
            await loadApps(database: database)
        } catch {
            UnifiedLogger.shared.error(error, context: "应用操作失败（\(app.id)）", category: .database)
            actionError = error.localizedDescription
            showActionError = true
        }
    }

    /// 启用 JIT（侧载活动应用，P8-053）：经注入的 JIT 启用
    /// 回调（App 层接运行时管理服务，工具传 .unspecified，
    /// 由设置页当前 JIT 方式决定）；未注入或宿主自条目时
    /// 不执行、不放假项。失败走 actionError 弹窗（与停用 /
    /// 删除记录同）。
    @MainActor
    func enableJIT(
        _ app: InstalledAppListItem,
        enableJITAction: ((String) async throws -> Void)?
    ) async {
        guard let enableJITAction, !isHostApp(app) else { return }
        do {
            try await enableJITAction(app.id)
        } catch {
            UnifiedLogger.shared.error(error, context: "启用 JIT 失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
            showActionError = true
        }
    }

    /// 信息弹窗文案（P8-053，纯函数）：Bundle ID / 版本 /
    /// 到期日三行，均取行内已有数据；无版本时略过该行，
    /// 无到期日时显示无到期日（复用 cert.row.no.expiry）。
    static func infoMessage(for app: InstalledAppListItem) -> String {
        var lines = [app.id]
        if !app.version.isEmpty {
            lines.append(
                LS("myapps.info.version")
                    .replacingOccurrences(of: "%@", with: app.version)
            )
        }
        if let expirationDate = app.expirationDate {
            lines.append(
                LS("cert.row.expiry")
                    .replacingOccurrences(
                        of: "%@",
                        with: expirationDate.formatted(date: .abbreviated, time: .shortened)
                    )
            )
        } else {
            lines.append(LS("cert.row.no.expiry"))
        }
        return lines.joined(separator: "\n")
    }

    /// 删除侧载应用记录（应用本体仍在设备上，无卸载命令）。
    /// 宿主自条目不可删除（原版语义），直接拒绝。
    @MainActor
    func deleteRecord(
        _ app: InstalledAppListItem,
        database: DatabaseStack?
    ) async {
        guard let database, !isHostApp(app) else { return }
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
    /// 自动回环协调器：黄色状态下刷新 / 导入 / 更新安装
    /// 先确认跳转开回环，回前台再执行原操作。
    @EnvironmentObject private var autoLoopback: AutoLoopbackCoordinator
    @StateObject private var viewModel = MyAppsViewModel()
    @Environment(\.dismiss) private var dismiss
    /// 是否展示健康状态半屏（顶部药丸点击下拉）。
    @State private var showHealthSheet: Bool = false
    /// 是否展示软件源列表（导入 pill 右侧「源」按钮）。
    @State private var showSources: Bool = false
    /// 侧载门控（健康 + 免费帐户 3 上限）；nil = 尚未加载完成。
    @State private var sideloadGate: SideloadGate? = nil
    /// P8-062：侧载页 Anisette 服务器行是否已测过延迟
    ///（进页一次，不轮询；从设置页返回时 .task 重跑也靠此标记跳过）。
    @State private var didPrepareAnisetteServerRow = false

    private let database: DatabaseStack?
    private let installationService: (any InstallationService)?
    private let configuration: Configuration
    /// 账户 VM（P8-027 进页自动获取证书）；未注入时不触发。
    private let accountViewModel: AccountViewModel?
    /// 设置子页 VM：健康半屏三行跳转（连接配置 / JIT /
    /// 配对文件管理）目标页依赖；未注入时半屏内回落组装。
    private let settingsViewModel: SettingsDetailViewModel?
    /// JIT 启用回调（P8-053 启用 JIT 菜单）：App 层注入，接
    /// 运行时管理服务的 enableJIT（工具由设置页当前选择
    /// 决定）；未注入时该项不出现，不放假项。UI 只持闭包，
    /// 不直接引用 Features Store 类型（架构规则）。
    private let enableJITAction: ((String) async throws -> Void)?

    /// 创建我的应用视图。刷新经刷新中心 ViewModel
    ///（environmentObject）；安装服务可选注入，未注入时对应按钮
    /// 禁用并配门控说明，不做假刷新。`configuration` 供入口
    /// 分类判定解析器（本页导入恒直达侧载，不读询问开关）。
    init(
        database: DatabaseStack? = nil,
        installationService: (any InstallationService)? = nil,
        configuration: Configuration = Configuration(),
        accountViewModel: AccountViewModel? = nil,
        settingsViewModel: SettingsDetailViewModel? = nil,
        enableJITAction: ((String) async throws -> Void)? = nil
    ) {
        self.database = database
        self.installationService = installationService
        self.configuration = configuration
        self.accountViewModel = accountViewModel
        self.settingsViewModel = settingsViewModel
        self.enableJITAction = enableJITAction
    }

    private var targetResolver: InstallTargetResolver {
        InstallTargetResolver(configuration: configuration, database: database)
    }

    /// 自动回环判定输入（当前健康结论 + 配对文件 / 网络
    /// 状态，AppState 同源发布）。
    private var autoLoopbackInputs: AutoLoopbackInputs {
        AutoLoopbackInputs(
            verdict: appState.healthVerdict,
            pairingFileLoaded: appState.pairingFileLoaded,
            networkReachable: appState.networkReachable,
            networkKind: appState.networkKind
        )
    }

    /// 药丸呈现结论：自动回环开且条件满足时红色降为黄色
    /// （可一键跳开回环），绿色优先由判定函数保证。
    private var displayVerdict: HealthVerdict {
        AutoLoopbackDecision.displayVerdict(
            enabled: configuration.isAutoLoopbackEnabled,
            inputs: autoLoopbackInputs
        )
    }

    /// 导入 / 源入口是否因自动回环放宽健康锁：开关开且
    /// 判定放宽（蜂窝仍锁，判定函数保证）时不锁。
    private var autoLoopbackRelaxed: Bool {
        configuration.isAutoLoopbackEnabled
            && AutoLoopbackDecision.importSourceRelaxed(
                enabled: configuration.isAutoLoopbackEnabled,
                inputs: autoLoopbackInputs
            )
    }

    /// 侧载入口操作包裹：黄色（needsLoopbackJump）时经
    /// 协调器先确认跳转开回环、回前台再执行原操作；其余
    /// 状态直接执行。蜂窝下原刷新管线自带 TurnOffData /
    /// TurnOnData 转跳，此处不另加数据开关。
    private func performWithLoopback(
        _ action: @escaping () async -> Void
    ) {
        let inputs = autoLoopbackInputs
        Task {
            await autoLoopback.performWithLoopbackIfNeeded(
                enabled: configuration.isAutoLoopbackEnabled,
                inputs: inputs,
                configuration: configuration,
                action: action
            )
        }
    }

    /// 刷新头文案：读刷新历史头（上次刷新 · 方式 · 时间 · 成败）。
    private var refreshHeaderText: (title: String, subtitle: String, status: AppRefreshHeader.Status) {
        RefreshHistoryText.header(entry: refreshCenter.historyHeader)
    }

    /// P8-062：侧载页 Anisette 服务器行（「侧载安装」标题下一行
    /// 小字 caption，不做卡片、不抢导入按钮视觉）。有
    /// settingsViewModel 时订阅其服务器列表与延迟，随测速结果
    /// 刷新；未注入时只按 Configuration 解析名称，不带延迟段、
    /// 不触发测量。完整 URL 永不显示（自建地址含路径令牌）。
    private var anisetteServerRow: some View {
        Group {
            if let settingsViewModel {
                AnisetteServerRow(
                    settingsViewModel: settingsViewModel,
                    configuration: configuration
                )
            } else {
                Text(anisetteServerRowText(
                    AnisetteServerDisplay.resolve(
                        mode: AnisetteEffectiveMode.resolve(
                            configuration: configuration
                        ),
                        servers: [],
                        latencies: [:],
                        defaultRemoteURL: AccountSessionService
                            .defaultRemoteAnisetteURL()
                    ),
                    includeLatency: false
                ))
                .font(.caption)
                .foregroundStyle(AppColors.secondaryLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
            }
        }
    }

    /// 更新分区（Wave 4b）：仅侧载应用的真更新行 + 一键
    /// 更新；无侧载更新空态（客人更新不在此显示）。
    /// 安装目标选择 sheet 由根视图单点呈现。
    @ViewBuilder
    private var updatesSection: some View {
        if sourceManager.sideloadedUpdates.isEmpty {
            AppEmptyState(
                title: LS("myapps.updates.empty.title"),
                detail: LS("myapps.updates.empty.detail")
            )
        } else {
            AppGroupCard {
                ForEach(
                    Array(sourceManager.sideloadedUpdates.enumerated()),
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
                        showsDivider: index < sourceManager.sideloadedUpdates.count - 1
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        performWithLoopback {
                            sourceManager.installUpdate(update)
                        }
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
                anisetteServerRow
                signedAppsSection
                importSection
                AppSectionTitle(LS("myapps.section.updates"))
                updatesSection
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        // 进「我的应用」时已登录空库自动获取证书
        // （P8-027）；已有可用证 / 未登录 / 退避中不触发。
        .task {
            await accountViewModel?
                .ensureCertificateIfNeeded(trigger: .myApps)
        }
        // P8-062：进侧载页测一次 Anisette 服务器延迟（与设置页
        // Anisette 页 didPrepareServers 同款做法；本页生命周期内
        // 不重复，不轮询；未注入 settingsViewModel 时不测）。
        .task {
            guard !didPrepareAnisetteServerRow else { return }
            didPrepareAnisetteServerRow = true
            await settingsViewModel?.prepareAnisetteServers()
        }
        .navigationBarBackButtonHidden(true)
        // P8-042：自定义返回按钮隐藏了系统返回键，系统边缘
        // 右划手势随之失效——与刷新记录页同款：重申 pop
        // 安装 + 自带边缘手势兜底，触发即 dismiss（与左上
        // 返回按钮同路）。
        .interactivePopGestureInstalled()
        .edgeSwipeBack { dismiss() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                AppTextBack(parentTitle: LS("nav.parent.apps")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                // 顶部中间健康检查药丸：呼吸灯颜色随健康结论
                //（与首页「ID签」药丸同源），点击下拉半屏
                // 状态详情。
                Button(action: { showHealthSheet = true }) {
                    HealthStatusPill(
                        title: LS("health.title"),
                        verdict: displayVerdict,
                        isChecking: appState.isHealthChecking,
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    LS("health.title") + ", "
                        + displayVerdict.statusText(
                            isChecking: appState.isHealthChecking
                        )
                )
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                AppPillButton(
                    title: LS("myapps.refresh.all"),
                    isEnabled: refreshCenter.canRefresh,
                    gateNote: refreshCenter.canRefresh ? nil : LS("myapps.refresh.gate.note")
                ) {
                    performWithLoopback {
                        await viewModel.refreshAll(
                            refreshCenter: refreshCenter,
                            database: database,
                            appState: appState
                        )
                    }
                }
            }
        }
        // 健康状态半屏：底部 sheet 半屏（与首页 ＋ 安装 sheet
        // 同形态）；不设 interactiveDismissDisabled，下拉
        // 手势与点击上半屏（sheet 外区域）均可收起，半屏
        // 左上角返回亦可关闭。打开触发一次真检查（见
        // HealthStatusSheet，与整页健康页进页行为一致）。
        .sheet(isPresented: $showHealthSheet) {
            HealthStatusSheet(
                configuration: configuration,
                settingsViewModel: settingsViewModel
            )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        // P8-015：首次出现 / 返回本页 / 回前台 / 安装完成
        // 通知 / InstalledApp 或 RefreshAttempt 落盘，任一
        // 触发即重载列表与刷新头（覆盖全部安装入口与失败 /
        // 拦截 / 客人刷新记录，见 InstalledAppsReload，D3）。
        // 历史头先重载，不被列表加载（含自条目确保）拖住。
        .onInstalledAppsMayHaveChanged {
            Task {
                await refreshCenter.reloadHistory()
                await viewModel.loadApps(database: database)
                sideloadGate = await targetResolver.sideloadGate(
                    healthVerdict: appState.healthVerdict,
                    autoLoopbackRelaxed: autoLoopbackRelaxed
                )
            }
        }
        // 门控随判定输入变化重算：配对文件 / 网络状态变化
        // 而健康结论未变时放宽结论也可能翻转，不能只盯
        // healthVerdict。
        .task(id: "\(appState.healthVerdict.rawValue)-\(appState.pairingFileLoaded)-\(appState.networkReachable)-\(appState.networkKind)-\(configuration.isAutoLoopbackEnabled)") {
            sideloadGate = await targetResolver.sideloadGate(
                healthVerdict: appState.healthVerdict,
                autoLoopbackRelaxed: autoLoopbackRelaxed
            )
        }
        .fileImporter(
            isPresented: $viewModel.showImporter,
            allowedContentTypes: [UTType(filenameExtension: "ipa")].compactMap { $0 },
            allowsMultipleSelection: false
        ) { result in
            // 长按「导入更新」置位的目标应用（P8-067）：有则
            // 走核对包 ID 的更新导入，无则普通导入；用完即清。
            let updateApp = viewModel.pendingUpdateApp
            viewModel.pendingUpdateApp = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                // 导入顺序：先选文件、真正安装前才跳回环。
                // 选文件是本地操作；若先跳快捷指令再选，
                // fileImporter 呈现状态会在跳转后丢失。黄色
                // 时协调器挂起下面的安装动作，确认跳转回
                // 前台后才进安装管线（安全作用域 URL 在同一
                // 进程内跳转往返后仍可 startAccessing）。
                performWithLoopback {
                    if let updateApp {
                        await viewModel.requestImportUpdate(
                            app: updateApp,
                            fileURL: url,
                            installationService: installationService,
                            refreshCenter: refreshCenter,
                            database: database
                        )
                    } else {
                        await viewModel.requestImport(
                            fileURL: url,
                            installationService: installationService,
                            refreshCenter: refreshCenter,
                            database: database
                        )
                    }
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
        // 手动刷新提示门（蜂窝转跳确认 / 总开关关 / 网络
        // 不可知告知）：刷新中心挂起调用等用户选择，确认才
        // 进管线转跳，取消不执行、同一次触发只弹一次。
        // 弹窗被系统收起（绑定置 false）按取消回报，避免
        // 挂起调用永等；按钮已回报时该回报幂等无操作。
        .appAlert(
            title: manualPromptTitle,
            isPresented: Binding(
                get: { refreshCenter.pendingManualPrompt != nil },
                set: { if !$0 { refreshCenter.resolveManualPrompt(confirmed: false) } }
            ),
            message: manualPromptMessage,
            actions: manualPromptActions
        )
        // 离开本页时若提示仍挂起（如系统收起弹窗后返回），
        // 按取消回报，避免刷新调用永等、后续手动刷新被
        // 「提示挂起」误拦；无挂起提示时幂等无操作。
        .onDisappear {
            refreshCenter.resolveManualPrompt(confirmed: false)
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
            title: viewModel.pendingInfoApp?.name ?? "",
            isPresented: Binding(
                get: { viewModel.pendingInfoApp != nil },
                set: { if !$0 { viewModel.pendingInfoApp = nil } }
            ),
            message: viewModel.pendingInfoApp.map(MyAppsViewModel.infoMessage(for:))
        )
        .appAlert(
            title: LS("myapps.import.failed.title"),
            isPresented: $viewModel.showImportError,
            message: viewModel.importError
        )
        // 自动回环确认窗：黄色状态下入口操作挂起等确认，
        // 确认跳开回环快捷指令、回前台执行原操作；取消
        // 不执行。弹窗被系统收起（绑定置 false）按取消
        // 回报；确认后 pendingPrompt 已清，收起回写经
        // cancelPrompt 幂等守卫不会误杀在途跳转。
        .appAlert(
            title: LS("autoLoopback.prompt.title"),
            isPresented: Binding(
                get: { autoLoopback.pendingPrompt },
                set: { if !$0 { autoLoopback.cancelPrompt() } }
            ),
            message: LS("autoLoopback.prompt.message"),
            actions: [
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    autoLoopback.cancelPrompt()
                },
                AppAlertAction(
                    title: LS("autoLoopback.prompt.confirm")
                ) {
                    Task { await autoLoopback.confirmPrompt() }
                },
            ]
        )
        // 开回环快捷指令名为空：确认跳转时发现未配置，
        // 明确告知且原操作未执行（收尾名为空只记日志、
        // 不弹此窗，见协调器）。
        .appAlert(
            title: LS("autoLoopback.name.empty.title"),
            isPresented: $autoLoopback.showNameEmptyAlert,
            message: LS("autoLoopback.name.empty.message")
        )
    }

    // MARK: - 手动刷新提示（蜂窝转跳确认 / 诚实告知）

    /// 新文案键补进 Localizable.xcstrings 前 LS() 回退为
    /// key 本身，此时用英文兜底（与 AccountSignInView
    /// localizedOrFallback 同惯例）；补键后走本地化文案。
    private func promptText(key: String, fallback: String) -> String {
        let localized = LS(key)
        return localized == key ? fallback : localized
    }

    private var manualPromptTitle: String {
        switch refreshCenter.pendingManualPrompt?.decision {
        case .confirmCellularJump:
            return promptText(
                key: "refresh.cellular.prompt.title",
                fallback: "You're on Cellular"
            )
        case .blockedCellularJumpDisabled:
            return LS("cat.autorefresh.cellular.jump")
        case .blockedUnknownNetwork:
            return promptText(
                key: "refresh.cellular.prompt.unknown.title",
                fallback: "Can't Determine the Network"
            )
        case .proceed, nil:
            return LS("myapps.refresh.failed.title")
        }
    }

    private var manualPromptMessage: String? {
        switch refreshCenter.pendingManualPrompt?.decision {
        case .confirmCellularJump:
            // 与自动续签药丸确认同一句（两次跳转开关数据、
            // 是否现在执行），语义一致、复用现有键。
            return LS("autoRenew.cellular.prompt.message")
        case .blockedCellularJumpDisabled:
            return LS("refresh.message.cellularJumpDisabled")
        case .blockedUnknownNetwork:
            return LS("refresh.message.networkEnvironmentUnknown")
        case .proceed, nil:
            return nil
        }
    }

    private var manualPromptActions: [AppAlertAction] {
        switch refreshCenter.pendingManualPrompt?.decision {
        case .confirmCellularJump:
            return [
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    refreshCenter.resolveManualPrompt(confirmed: false)
                },
                AppAlertAction(title: LS("autoRenew.cellular.prompt.confirm")) {
                    refreshCenter.resolveManualPrompt(confirmed: true)
                },
            ]
        case .blockedCellularJumpDisabled, .blockedUnknownNetwork, .proceed, nil:
            return [
                AppAlertAction(title: LS("common.done")) {
                    refreshCenter.resolveManualPrompt(confirmed: false)
                }
            ]
        }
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
                        subtitle: app.subtitle,
                        expirationDate: app.expirationDate,
                        iconData: app.iconData,
                        isRefreshing: viewModel.refreshingBundleIDs.contains(app.id),
                        isRefreshDisabled: !refreshCenter.canRefresh || viewModel.isRefreshing
                    ) {
                        performWithLoopback {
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

    // MARK: - 长按菜单（只放真动作，判定见 AppMenuAvailability）

    private func menuActions(for app: InstalledAppListItem) -> [AppMenuAction] {
        MyAppsViewModel.menuActions(
            isHost: viewModel.isHostApp(app),
            isHidden: app.isHidden,
            isActive: app.isActive,
            canRefresh: refreshCenter.canRefresh && !viewModel.isRefreshing,
            canModify: database != nil,
            canEnableJIT: enableJITAction != nil,
            canReinstallFromSource: pendingSourceUpdate(for: app) != nil,
            // 健康红时隐藏导入更新（与导入/源按钮同口径，
            // srv 2026-12-13：红了装不了，菜单不留入口）。
            canImportUpdate: installationService != nil
                && appState.healthVerdict != .unhealthy
        )
    }

    /// 该应用在源内的待更新（P8-053）：按已装记录 ID 匹配，
    /// 无则按源内原始 ID 匹配；无待更新时从源重新安装项
    /// 不出现（与更新区同一检测口径）。
    private func pendingSourceUpdate(for app: InstalledAppListItem) -> SourceAppUpdate? {
        sourceManager.sideloadedUpdates.first {
            ($0.installedBundleIdentifier ?? $0.bundleIdentifier) == app.id
        }
    }

    @ViewBuilder
    private func menuButton(_ action: AppMenuAction, app: InstalledAppListItem) -> some View {
        switch action {
        case .refresh:
            Button(action: {
                performWithLoopback {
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
        case .enableJIT:
            Button(action: {
                Task {
                    await viewModel.enableJIT(app, enableJITAction: enableJITAction)
                }
            }) {
                Label(LS("myapps.menu.enable.jit"), systemImage: "bolt")
            }
        case .reinstallFromSource:
            Button(action: {
                if let update = pendingSourceUpdate(for: app) {
                    performWithLoopback {
                        sourceManager.installUpdate(update)
                    }
                }
            }) {
                Label(LS("myapps.menu.reinstall.from.source"), systemImage: "arrow.triangle.2.circlepath")
            }
        case .importUpdate:
            // 导入更新（P8-067）：满 3 个时导入/源按钮变灰，
            // 更新已装应用不占新名额，长按此处选包覆盖；
            // 包与应用不匹配时在 ViewModel 诚实拒绝。
            Button(action: {
                viewModel.pendingUpdateApp = app
                viewModel.showImporter = true
            }) {
                Label(LS("myapps.menu.import.update"), systemImage: "square.and.arrow.down")
            }
        case .info:
            Button(action: {
                viewModel.pendingInfoApp = app
            }) {
                Label(LS("myapps.menu.info"), systemImage: "info.circle")
            }
        case .deleteRecord:
            Button(role: .destructive, action: {
                viewModel.pendingDeleteRecord = app
            }) {
                Label(LS("myapps.menu.delete.record"), systemImage: "trash")
            }
        case .launch, .containers, .openDataFolder, .copyLaunchURL, .deleteGuest:
            // 客人动作不在侧载菜单出现（判定函数保证；
            // 侧载刷新保留，P8-019 只去客人刷新）。
            EmptyView()
        }
    }

    // MARK: - 导入 pill + 源按钮（服务不可用时禁用 + 门控说明；
    // P8-056：健康红锁导入——红了安装不了，没必要让导入；
    // P8-050：免费帐户侧载满 3 个同样锁导入。右侧「源」按钮
    // 与导入 pill 平行对称，进软件源列表；P8-066：源按钮同
    // 口径变灰 + 提示，不让进源列表才发现获取被锁。）

    private var importSection: some View {
        // 健康红锁导入 / 源；自动回环开且判定放宽时不锁
        //（黄色可跳开回环后安装；蜂窝仍锁，判定保证）。
        let healthLocked = appState.healthVerdict == .unhealthy
            && !autoLoopbackRelaxed
        let limitLocked = sideloadGate?.reason == .limitReached
        return HStack {
            AppPillButton(
                title: LS("myapps.import.title"),
                systemImage: "plus",
                isEnabled: installationService != nil && !healthLocked && !limitLocked,
                gateNote: installationService == nil
                    ? LS("myapps.import.gate.note")
                    : healthLocked ? LS("myapps.import.gate.health.note")
                    : limitLocked ? LS("myapps.import.gate.limit.note") : nil
            ) {
                viewModel.pendingUpdateApp = nil
                viewModel.showImporter = true
            }
            Spacer()
            AppPillButton(
                title: LS("myapps.sources.button"),
                systemImage: "globe",
                isEnabled: installationService != nil && !healthLocked && !limitLocked,
                gateNote: installationService == nil
                    ? LS("myapps.sources.gate.note")
                    : healthLocked ? LS("sources.detail.get.gate.health.note")
                    : limitLocked ? LS("sources.detail.get.gate.limit.note") : nil,
                alignment: .trailing
            ) {
                showSources = true
            }
        }
        .padding(.top, 4)
        .navigationDestination(isPresented: $showSources) {
            SourcesView(installTarget: .sideloaded)
        }
    }
}

// MARK: - P8-062 Anisette 服务器行
//
// 侧载页「侧载安装」标题下的 Anisette 服务器小字行：当前生效模式 +
// 服务器名 + 延迟。名称与延迟经 AnisetteServerDisplay.resolve 解析；
// 完整 URL 永不显示（自建服务器地址可能含路径令牌）。

/// P8-062：Anisette 服务器行文案（纯函数）。
/// custom / defaultRemote：`Anisette：<名称> · <延迟段>`；
/// onDevice / offline：只显示模式名，不带延迟段。
/// `includeLatency` 为 false（未注入 settingsViewModel）时不带延迟段。
private func anisetteServerRowText(
    _ state: AnisetteServerDisplayState,
    includeLatency: Bool
) -> String {
    switch state.mode {
    case .onDevice:
        return LS("settings.anisette.mode.ondevice")
    case .offline:
        return LS("settings.anisette.mode.offline")
    case .custom, .defaultRemote:
        // resolve 在 custom / defaultRemote 下恒返回名称
        //（列表命中取服务器名，未命中取 host）；回落仅防万一。
        let name = state.name ?? LS("settings.anisette.mode.default")
        guard includeLatency else {
            return String(
                format: LS("myapps.anisette.server.name.only"),
                name
            )
        }
        return String(
            format: LS("myapps.anisette.server"),
            name,
            anisetteServerLatencyText(state.latency)
        )
    }
}

/// P8-062：延迟段文案。nil / 测量中 →「测速中…」；
/// 毫秒 → `123ms`；超时 / 不可达 →「不可达」。
private func anisetteServerLatencyText(
    _ latency: AnisetteServerLatency?
) -> String {
    switch latency {
    case .milliseconds(let value):
        return "\(value)ms"
    case .timeout, .unreachable:
        return LS("settings.anisette.latency.unreachable")
    case .measuring, nil:
        return LS("myapps.anisette.latency.measuring")
    }
}

/// P8-062：侧载页 Anisette 服务器行（订阅 settingsViewModel 的
/// 服务器列表与延迟，随测速结果刷新；只显示名称 + 毫秒数，
/// 永不显示完整 URL）。
private struct AnisetteServerRow: View {
    @ObservedObject var settingsViewModel: SettingsDetailViewModel
    private let configuration: Configuration

    init(
        settingsViewModel: SettingsDetailViewModel,
        configuration: Configuration
    ) {
        self.settingsViewModel = settingsViewModel
        self.configuration = configuration
    }

    var body: some View {
        // 点按重新测一次延迟（srv 2026-12-12）：测速中状态
        // 由 measureAnisetteLatencies 先写入，行文案随之变
        // 「测速中…」，测完刷新毫秒数，有可见反馈。
        Button {
            Task {
                await settingsViewModel.measureAnisetteLatencies()
            }
        } label: {
            Text(anisetteServerRowText(
                AnisetteServerDisplay.resolve(
                    mode: AnisetteEffectiveMode.resolve(
                        configuration: configuration
                    ),
                    servers: settingsViewModel.anisetteServers,
                    latencies: settingsViewModel.anisetteLatencies,
                    defaultRemoteURL: AccountSessionService
                        .defaultRemoteAnisetteURL()
                ),
                includeLatency: true
            ))
            .font(.caption)
            .foregroundStyle(AppColors.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
    }
}

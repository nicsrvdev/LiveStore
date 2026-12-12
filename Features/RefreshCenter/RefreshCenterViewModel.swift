// RefreshCenterViewModel.swift
//
// 刷新中心 ViewModel：UI 层只依赖本类型（模块依赖方向：UI 不直接
// 引用 Features Store 协议，与 AccountViewModel /
// LoopbackConfigViewModel 同款分层）。持有刷新中心 Store 实现与
// AppState，把健康结论 / 历史 / 步进卡发布给健康页、历史页与
// My Apps；健康检查完成后把结论写入 AppState.healthVerdict，
// 首页健康药丸与健康页同源（首次未检查保持 .unknown 灰色，
// 不假绿）。P8-017：自动检测由 HealthAutoCheckCoordinator
// 触发（启动/回前台立即检、网络路径变化防抖重检），
// 结论仍只经 runHealthCheck() 这一条路写入，药丸/健康页/
// 回环页（additionalAutoRecheck 静默探针）同源同语义。

import Combine
import Foundation

/// 横幅结论 → 语义 verdict 的映射（首页药丸与健康页同源的唯一映射点）。
public extension HealthVerdict {
    init(bannerVerdict: HealthBannerVerdict) {
        switch bannerVerdict {
        case .green:
            self = .healthy
        case .orange:
            self = .degraded
        case .red:
            self = .unhealthy
        case .grey:
            self = .unknown
        }
    }
}

/// 一批刷新历史（同一分钟、同一方式的尝试归为一批）。
///
/// 历史记录字段核实（RefreshAttempt 投影）：每条是单个应用的一次
/// 尝试（bundleID / 时间 / 成败 / 错误 / 方式），没有批次 ID 与
/// 应用数字段；全部刷新的一批尝试在同一分钟内以同一方式落盘，
/// 故按「方式 + 分钟」分组派生应用数，单刷自然成批（一批一个）。
public struct RefreshHistoryBatch: Sendable, Equatable, Identifiable {
    /// 批内尝试（新到旧，与输入顺序一致）。
    public var entries: [RefreshHistoryEntry]

    public init(entries: [RefreshHistoryEntry]) {
        self.entries = entries
    }

    public var id: String { entries.first?.id ?? "" }
    /// 批完成时间（批内最新一条）。
    public var date: Date { entries.first?.date ?? Date(timeIntervalSince1970: 0) }
    /// 刷新方式原始值（批内一致）。
    public var method: String? { entries.first?.method }
    /// 批内应用数。
    public var appCount: Int { entries.count }
    public var successCount: Int { entries.filter(\.succeeded).count }
    public var failureCount: Int { appCount - successCount }
    /// 整批是否全部成功。
    public var isSuccess: Bool { failureCount == 0 }

    /// 把历史列表（新到旧）按方式 + 分钟分组，保持新到旧顺序。
    public static func group(_ entries: [RefreshHistoryEntry]) -> [RefreshHistoryBatch] {
        var batches: [RefreshHistoryBatch] = []
        for entry in entries {
            if let last = batches.last,
               last.method == entry.method,
               Calendar.current.isDate(last.date, equalTo: entry.date, toGranularity: .minute) {
                batches[batches.count - 1].entries.append(entry)
            } else {
                batches.append(RefreshHistoryBatch(entries: [entry]))
            }
        }
        return batches
    }
}

@MainActor
public final class RefreshCenterViewModel: ObservableObject {

    /// 最近一次健康检查结果；nil = 尚未检查（药丸/横幅保持灰/未定）。
    @Published public private(set) var healthResult: HealthCheckResult?
    /// 健康检查是否进行中。
    @Published public private(set) var isCheckingHealth = false
    /// 健康检查失败原因（检查本身抛错时）；成功后清掉。
    @Published public private(set) var healthErrorMessage: String?
    /// 刷新历史列表（新到旧；直读 Store，变更经 objectWillChange 转发）。
    public var history: [RefreshHistoryEntry] { store.history }
    /// 最近一次刷新尝试（My Apps 刷新头）。
    public var historyHeader: RefreshHistoryEntry? { store.historyHeader }
    /// 当前任务步进卡；nil = 空闲隐藏。
    public var stepCard: StepProgressState? { store.stepCard }

    /// 刷新服务是否已接线（按钮门控）。
    public var canRefresh: Bool { store.canRefresh }
    /// 待呈现的手动刷新提示（蜂窝转跳确认 / 总开关关 /
    /// 网络不可知告知）；nil = 无提示。ID 签页呈现后经
    /// `resolveManualPrompt(confirmed:)` 回报用户选择，
    /// 取消不执行且不反复弹（同一次触发只弹一次）。
    public var pendingManualPrompt: ManualRefreshPrompt? {
        store.pendingManualPrompt
    }

    private let store: RefreshCenterStoreImpl
    private let appState: AppState
    private var cancellables: Set<AnyCancellable> = []
    /// 自动检测协调器（启动/前台/路径变化触发，见文件头）；
    /// 首次 startAutoHealthChecks() 时才创建，构造无副作用。
    private var autoCheckCoordinator: HealthAutoCheckCoordinator?
    private let pathObserver: (any NetworkPathObserving)?
    private let additionalAutoRecheck: (@MainActor () async -> Void)?
    private let autoCheckDebounceSeconds: TimeInterval
    /// 检查进行中又来请求（手动/自动/路径连变）：合并为
    /// 一次补跑，不并发、不丢最后一次（ReloadGate 同语义）。
    private var hasPendingHealthCheck = false

    /// - Parameters:
    ///   - pathObserver: 网络路径观察接缝；nil 用 NWPathMonitor
    ///     生产实现。仅 startAutoHealthChecks() 后才监听，
    ///     构造本身不触发检测（测试构造不产生副作用）。
    ///   - additionalAutoRecheck: 自动重检时附带刷新的同源
    ///     状态（如回环页静默探针）；手动检查不触发它。
    ///   - autoCheckDebounceSeconds: 路径变化防抖秒数。
    public init(
        store: RefreshCenterStoreImpl,
        appState: AppState,
        pathObserver: (any NetworkPathObserving)? = nil,
        additionalAutoRecheck: (@MainActor () async -> Void)? = nil,
        autoCheckDebounceSeconds: TimeInterval = 1.5
    ) {
        self.store = store
        self.appState = appState
        self.pathObserver = pathObserver
        self.additionalAutoRecheck = additionalAutoRecheck
        self.autoCheckDebounceSeconds = autoCheckDebounceSeconds
        self.healthResult = store.snapshot.healthResult
        // Store 的 @Published 变更（历史 / 历史头 / 步进卡）转发为
        // 本 ViewModel 的 objectWillChange，视图直读计算属性，
        // 不维护第二份状态副本。Store 在 MainActor 上发布，
        // 转发同步发生在主线程。
        store.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// 启动自动健康检测：立即检一次 + 监听网络路径变化
    /// 防抖重检（P8-017）。App 启动时由根视图调用，幂等。
    public func startAutoHealthChecks() {
        makeAutoCheckCoordinatorIfNeeded().start()
    }

    private func makeAutoCheckCoordinatorIfNeeded() -> HealthAutoCheckCoordinator {
        if let autoCheckCoordinator { return autoCheckCoordinator }
        let additionalAutoRecheck = self.additionalAutoRecheck
        let coordinator = HealthAutoCheckCoordinator(
            observer: pathObserver ?? NWPathMonitorObserver(),
            debounceSeconds: autoCheckDebounceSeconds
        ) { [weak self] in
            guard let self else { return }
            await self.runHealthCheck()
            await additionalAutoRecheck?()
        }
        autoCheckCoordinator = coordinator
        return coordinator
    }

    /// 回前台重检（P8-017）：后台期间路径变化可能被挂起
    /// 错过，回前台立即补检；与进行中的检查合并。
    public func handleAppForeground() {
        // 未启动过（根视图 task 未跑）时协调器 start 语义
        // 等同启动检测，不漏检。
        makeAutoCheckCoordinatorIfNeeded().handleForeground()
    }

    /// 执行完整健康检查；结论同步写入 AppState 供首页药丸读取。
    /// 检查抛错时保留上次结论并发布错误，不把失败伪装成未检查。
    /// 进行中再来的请求合并为一次补跑（路径连变只补跑一次，
    /// 不并发起多份）；重检期间保留旧结论，药丸/健康页只
    /// 叠加检查中指示，不闪烁、不假绿。
    public func runHealthCheck() async {
        if isCheckingHealth {
            hasPendingHealthCheck = true
            return
        }
        isCheckingHealth = true
        appState.isHealthChecking = true
        defer {
            isCheckingHealth = false
            appState.isHealthChecking = false
        }
        repeat {
            hasPendingHealthCheck = false
            do {
                try await store.runHealthCheck()
                healthResult = store.snapshot.healthResult
                healthErrorMessage = nil
                if let healthResult {
                    appState.healthVerdict = HealthVerdict(
                        bannerVerdict: healthResult.verdict
                    )
                    // 自动开启回环判定输入与结论同源同次写入：
                    // 配对是否已加载（pairing 项）、网络是否
                    // 可达（net 项）、网络环境种类（同一次
                    // 探测，未探测为 .unknown 不猜）。
                    appState.pairingFileLoaded = healthResult.items
                        .first { $0.item == .pairing }?
                        .isPairingFileLoaded ?? false
                    appState.networkReachable = healthResult.items
                        .first { $0.item == .net }?
                        .isPassing ?? false
                    appState.networkKind = healthResult.networkKind ?? .unknown
                }
            } catch {
                UnifiedLogger.shared.warning(
                    presentedMessage: error.localizedDescription,
                    context: "健康检查失败",
                    category: .network
                )
                healthErrorMessage = error.localizedDescription
            }
        } while hasPendingHealthCheck
    }

    /// 重载刷新历史与历史头（进历史页 / My Apps 时调用）。
    public func reloadHistory() async {
        await store.reloadHistory()
    }

    /// 删除单条刷新历史记录（历史页左划；只删记录，
    /// 不影响应用）。失败抛错且列表已恢复真实状态。
    public func deleteHistoryEntry(id: String) async throws {
        try await store.deleteHistoryEntry(id: id)
    }

    /// 清除全部刷新历史记录（历史页左上按钮二次确认后；
    /// 只删记录，不影响应用）。失败抛错且列表已恢复。
    public func clearHistory() async throws {
        try await store.clearHistory()
    }

    /// 回报手动刷新提示的用户选择（确认转跳 true，取消 /
    /// 告知确认 false）。幂等，见 Store 同名方法。
    public func resolveManualPrompt(confirmed: Bool) {
        store.resolveManualPrompt(confirmed: confirmed)
    }

    /// 刷新单个应用（出步进卡，完成后历史头更新）。蜂窝
    /// 时先经手动提示门确认转跳；取消抛 `CancellationError`。
    public func refresh(bundleID: String) async throws -> RefreshResult {
        try await store.refresh(bundleID: bundleID)
    }

    /// 刷新全部应用（出步进卡，完成后历史头更新）。
    /// `method` 默认应用内手动（蜂窝时先弹转跳确认，取消
    /// 抛 `CancellationError`）；自动续签蜂窝确认传
    /// `.autoRefresh`，已在药丸确认过、不重复弹窗
    /// （见 Store 同名方法）。
    public func refreshAll(
        method: RefreshMethod = .inAppManual
    ) async throws -> RefreshAllResult {
        try await store.refreshAll(method: method)
    }

    /// 下载/导入安装开始：出下载步进卡。
    public func beginDownloadCard() {
        store.beginDownloadCard()
    }

    /// 下载/导入安装结束：终态保留后清卡。
    public func finishDownloadCard(success: Bool) {
        store.finishDownloadCard(success: success)
    }
}

// RefreshCenterViewModel.swift — LiveStore Phase 7 Wave 2
//
// 刷新中心 ViewModel：UI 层只依赖本类型（模块依赖方向：UI 不直接
// 引用 Features Store 协议，与 AccountViewModel /
// LoopbackConfigViewModel 同款分层）。持有刷新中心 Store 实现与
// AppState，把健康结论 / 历史 / 步进卡发布给健康页、历史页与
// My Apps；健康检查完成后把结论写入 AppState.healthVerdict，
// 首页健康药丸与健康页同源（首次未检查保持 .unknown 灰色，
// 不假绿）。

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
    /// 刷新历史列表（新到旧）。
    @Published public private(set) var history: [RefreshHistoryEntry] = []
    /// 最近一次刷新尝试（My Apps 刷新头）。
    @Published public private(set) var historyHeader: RefreshHistoryEntry?
    /// 当前任务步进卡；nil = 空闲隐藏。
    @Published public private(set) var stepCard: StepProgressState?

    /// 刷新服务是否已接线（按钮门控）。
    public var canRefresh: Bool { store.canRefresh }

    private let store: RefreshCenterStoreImpl
    private let appState: AppState
    private var cancellables: Set<AnyCancellable> = []

    public init(store: RefreshCenterStoreImpl, appState: AppState) {
        self.store = store
        self.appState = appState
        self.healthResult = store.snapshot.healthResult
        self.history = store.history
        self.historyHeader = store.historyHeader
        self.stepCard = store.stepCard
        store.$history
            .sink { [weak self] in self?.history = $0 }
            .store(in: &cancellables)
        store.$historyHeader
            .sink { [weak self] in self?.historyHeader = $0 }
            .store(in: &cancellables)
        store.$stepCard
            .sink { [weak self] in self?.stepCard = $0 }
            .store(in: &cancellables)
    }

    /// 执行一次完整健康检查；结论同步写入 AppState 供首页药丸读取。
    /// 检查抛错时保留上次结论并发布错误，不把失败伪装成未检查。
    public func runHealthCheck() async {
        guard !isCheckingHealth else { return }
        isCheckingHealth = true
        defer { isCheckingHealth = false }
        do {
            try await store.runHealthCheck()
            healthResult = store.snapshot.healthResult
            healthErrorMessage = nil
            if let verdict = healthResult?.verdict {
                appState.healthVerdict = HealthVerdict(bannerVerdict: verdict)
            }
        } catch {
            healthErrorMessage = error.localizedDescription
        }
    }

    /// 重载刷新历史与历史头（进历史页 / My Apps 时调用）。
    public func reloadHistory() async {
        await store.reloadHistory()
    }

    /// 刷新单个应用（出步进卡，完成后历史头更新）。
    public func refresh(bundleID: String) async throws -> RefreshResult {
        try await store.refresh(bundleID: bundleID)
    }

    /// 刷新全部应用（出步进卡，完成后历史头更新）。
    public func refreshAll() async throws -> RefreshAllResult {
        try await store.refreshAll()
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

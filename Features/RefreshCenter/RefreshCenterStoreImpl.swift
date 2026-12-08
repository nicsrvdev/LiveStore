// RefreshCenterStoreImpl.swift — LiveStore Phase 5 Wave 4 / Phase 7 Wave 2
//
// 刷新中心 Store 实现：快照（健康结论 / 最近批次 / 刷新中）+ 历史
// 头 + 单步进度卡状态，动作委托统一刷新管线与健康服务。
// Phase 7 Wave 2 接线：管线阶段经 DI 注入的 stage handler 回到
// `advanceStepCard(stage:)` 推进步进卡；下载/导入安装经
// `beginDownloadCard()` / `finishDownloadCard(success:)` 出下载卡；
// 卡 finish 后短暂保留终态再清除（空闲不常驻卡），新任务建卡
// 作废旧的清除计时（单卡一任务）。

import Combine
import Foundation

/// 刷新中心 Store 实现。
@MainActor
public final class RefreshCenterStoreImpl: RefreshCenterStore {

    @Published public private(set) var snapshot = RefreshCenterSnapshot()
    /// 最近一次刷新尝试（My Apps 历史头：上次刷新 · 方式 · 时间）。
    @Published public private(set) var historyHeader: RefreshHistoryEntry?
    /// 当前任务的单步进度卡状态（无任务时 nil，空闲隐藏）。
    @Published public private(set) var stepCard: StepProgressState?
    /// 刷新历史列表（新到旧）。
    @Published public private(set) var history: [RefreshHistoryEntry] = []

    /// 刷新服务是否已接线（UI 按钮门控用；未接线不做假刷新）。
    public var canRefresh: Bool { refreshService != nil }

    /// 卡 finish 后保留终态再清除的秒数（测试可调小）。
    var cardClearDelaySeconds: TimeInterval = 1.2

    private let refreshService: (any RefreshService)?
    private let healthService: any HealthCheckService
    private let database: DatabaseStack?
    private let toggler: (any CellularDataToggling)?

    /// 建卡代次：每次建卡递增，旧卡的延迟清除凭代次作废，
    /// 不得清掉新任务的卡。
    private var cardGeneration = 0
    private var cardClearTask: Task<Void, Never>?

    public init(
        refreshService: (any RefreshService)?,
        healthService: any HealthCheckService,
        database: DatabaseStack?,
        toggler: (any CellularDataToggling)? = nil
    ) {
        self.refreshService = refreshService
        self.healthService = healthService
        self.database = database
        self.toggler = toggler
    }

    public func refresh(bundleID: String) async throws -> RefreshResult {
        let service = try requireService()
        await beginCard()
        snapshot.isRefreshing = true
        defer { snapshot.isRefreshing = false }
        do {
            let result = try await service.refresh(bundleID: bundleID)
            finishCard(success: result.isSuccess)
            await reloadHistory()
            return result
        } catch {
            finishCard(success: false)
            await reloadHistory()
            throw error
        }
    }

    public func refreshAll() async throws -> RefreshAllResult {
        let service = try requireService()
        await beginCard()
        snapshot.isRefreshing = true
        defer { snapshot.isRefreshing = false }
        do {
            let summary = try await service.refreshAll()
            snapshot.lastRefreshAllResult = summary
            finishCard(success: summary.failureCount == 0)
            await reloadHistory()
            return summary
        } catch {
            finishCard(success: false)
            await reloadHistory()
            throw error
        }
    }

    public func cancelRefresh(bundleID: String) async throws {
        try await requireService().cancelRefresh(bundleID: bundleID)
    }

    public func runHealthCheck() async throws {
        snapshot.healthResult = try await healthService.runHealthCheck()
    }

    /// 重载历史头与历史列表。
    public func reloadHistory() async {
        guard let database else { return }
        historyHeader = try? await database.latestRefreshAttempt()
        history = (try? await database.refreshHistory()) ?? []
    }

    // MARK: - 步进卡（管线阶段 / 下载任务）

    /// 管线阶段推进：刷新与下载管线经 DI 的 stage handler 回调到这里，
    /// 阶段字符串与 `StepProgressState.advance(stage:)` 同源映射。
    /// 无卡时忽略（例如快捷指令触发的刷新不在应用内出卡）。
    public func advanceStepCard(stage: String) {
        guard var card = stepCard else { return }
        card.advance(stage: stage)
        stepCard = card
    }

    /// 下载/导入安装开始：出下载 4 步卡（准备 → 下载 → 签名 → 安装）。
    public func beginDownloadCard() {
        cardGeneration += 1
        cardClearTask?.cancel()
        stepCard = StepProgressState(kind: .download)
    }

    /// 下载/导入安装结束：终态短暂保留后清卡。
    public func finishDownloadCard(success: Bool) {
        finishCard(success: success)
    }

    private func requireService() throws -> any RefreshService {
        guard let refreshService else {
            throw AppError.runtime(reason: LocalizedText.string("refresh.error.serviceNotWired"))
        }
        return refreshService
    }

    /// 按当前模式建卡（开关步只在真的会开关时出现）。
    private func beginCard() async {
        // 无 toggler（未接线）时按 Wi-Fi 4 步建卡；生产接线恒有
        // toggler，蜂窝转跳走 6 步（srv 2026-12-08 决定）。
        var kind = StepProgressKind.refreshWiFi
        if let toggler {
            let environment = await toggler.environment()
            kind = StepProgressKind(mode: RefreshModeDecision.decide(environment))
        }
        cardGeneration += 1
        cardClearTask?.cancel()
        stepCard = StepProgressState(kind: kind)
    }

    /// 任务收尾：置终态（全部完成 / 停在当前步失败），
    /// 延迟清除回空闲无卡；期间新任务建卡则旧清除作废。
    private func finishCard(success: Bool) {
        guard var card = stepCard else { return }
        if success {
            card.complete()
        } else {
            card.fail()
        }
        stepCard = card
        let generation = cardGeneration
        let delay = cardClearDelaySeconds
        cardClearTask?.cancel()
        cardClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.cardGeneration == generation else { return }
            self.stepCard = nil
        }
    }
}

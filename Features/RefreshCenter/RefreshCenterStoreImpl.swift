// RefreshCenterStoreImpl.swift — LiveStore Phase 5 Wave 4
//
// 刷新中心 Store 实现：快照（健康结论 / 最近批次 / 刷新中）+ 历史
// 头 + 单步进度卡状态，动作委托统一刷新管线与健康服务。UI 渲染
// 留 Phase 7；状态层完整。

import Combine
import Foundation

/// 刷新中心 Store 实现。
@MainActor
public final class RefreshCenterStoreImpl: RefreshCenterStore {

    @Published public private(set) var snapshot = RefreshCenterSnapshot()
    /// 最近一次刷新尝试（My Apps 历史头：上次刷新 · 方式 · 时间）。
    @Published public private(set) var historyHeader: RefreshHistoryEntry?
    /// 当前批次的单步进度卡状态（无批次时 nil）。
    @Published public private(set) var stepCard: StepProgressState?
    /// 刷新历史列表（新到旧）。
    @Published public private(set) var history: [RefreshHistoryEntry] = []

    private let refreshService: (any RefreshService)?
    private let healthService: any HealthCheckService
    private let database: DatabaseStack?
    private let toggler: (any CellularDataToggling)?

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
        let result = try await service.refresh(bundleID: bundleID)
        finishCard(success: result.isSuccess)
        await reloadHistory()
        return result
    }

    public func refreshAll() async throws -> RefreshAllResult {
        let service = try requireService()
        await beginCard()
        snapshot.isRefreshing = true
        defer { snapshot.isRefreshing = false }
        let summary = try await service.refreshAll()
        snapshot.lastRefreshAllResult = summary
        finishCard(success: summary.failureCount == 0)
        await reloadHistory()
        return summary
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

    private func requireService() throws -> any RefreshService {
        guard let refreshService else {
            throw AppError.runtime(reason: "刷新服务尚未接线。")
        }
        return refreshService
    }

    /// 按当前模式建卡（开关步只在真的会开关时出现）。
    private func beginCard() async {
        var kind = StepProgressKind.refreshDirect
        if let toggler {
            let environment = await toggler.environment()
            kind = StepProgressKind(mode: RefreshModeDecision.decide(environment))
        }
        stepCard = StepProgressState(kind: kind)
    }

    private func finishCard(success: Bool) {
        guard var card = stepCard else { return }
        if success {
            card.complete()
        } else {
            card.fail()
        }
        stepCard = card
    }
}

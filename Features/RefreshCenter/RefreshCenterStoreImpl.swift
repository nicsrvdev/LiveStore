// RefreshCenterStoreImpl.swift — LiveStore Phase 5 Wave 4 / Phase 7 Wave 2
//
// 刷新中心 Store 实现：快照（健康结论 / 最近批次 / 刷新中）+ 历史
// 头 + 单步进度卡状态，动作委托统一刷新管线与健康服务。
// Phase 7 Wave 2 接线：管线阶段经 DI 注入的 stage handler 回到
// `advanceStepCard(stage:)` 推进步进卡；下载/导入安装经
// `beginDownloadCard()` / `finishDownloadCard(success:)` 出下载卡；
// 卡 finish 后短暂保留终态再清除（空闲不常驻卡），新任务建卡
// 作废旧的清除计时（单卡一任务）。
//
// 应用内手动刷新提示门（srv 2026-12-10 真机报告修复）：
// ID 签页全部刷新 / 单应用刷新执行前先探测网络并按
// `ManualRefreshPromptGate` 决策——蜂窝转跳先弹确认（确认
// 才进管线转跳，取消不执行、同一次触发只弹一次），转跳
// 总开关关 / 网络不可知诚实告知且不执行。自动续签确认
// 通道（method = .autoRefresh，已在首页药丸确认过）不重复
// 弹窗。弹窗由 UI 层呈现 `pendingManualPrompt`，用户选择
// 经 `resolveManualPrompt(confirmed:)` 回到挂起的刷新调用；
// 取消 / 告知确认后刷新调用抛 `CancellationError`，UI 静默
// 回到空闲（不报刷新失败、不写刷新历史——未执行不是一次
// 刷新尝试，与自动续签取消同口径）。

import Combine
import Foundation

/// 待呈现的手动刷新提示（UI 层据 `decision` 选文案与按钮）。
public struct ManualRefreshPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// 提示决策（恒为需弹窗的三种之一）。
    public let decision: ManualRefreshPromptDecision

    public init(id: UUID = UUID(), decision: ManualRefreshPromptDecision) {
        self.id = id
        self.decision = decision
    }
}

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
    /// 待呈现的手动刷新提示；nil = 无提示。UI 层呈现后经
    /// `resolveManualPrompt(confirmed:)` 回报用户选择。
    @Published public private(set) var pendingManualPrompt: ManualRefreshPrompt?

    /// 刷新服务是否已接线（UI 按钮门控用；未接线不做假刷新）。
    public var canRefresh: Bool { refreshService != nil }

    /// 卡 finish 后保留终态再清除的秒数（测试可调小）。
    var cardClearDelaySeconds: TimeInterval = 1.2

    private let refreshService: (any RefreshService)?
    private let healthService: any HealthCheckService
    private let database: DatabaseStack?
    private let toggler: (any CellularDataToggling)?
    /// 蜂窝转跳总开关读取（手动提示门判定用；与管线拦截
    /// 同一 Configuration 口径）。
    private let configuration: Configuration
    /// 挂起等待用户选择的手动刷新调用（同一次触发只弹一次，
    /// 提示期间的新触发直接按取消处理，不叠弹窗）。
    private var promptContinuation: CheckedContinuation<Bool, Never>?

    /// 建卡代次：每次建卡递增，旧卡的延迟清除凭代次作废，
    /// 不得清掉新任务的卡。
    private var cardGeneration = 0
    private var cardClearTask: Task<Void, Never>?

    public init(
        refreshService: (any RefreshService)?,
        healthService: any HealthCheckService,
        database: DatabaseStack?,
        toggler: (any CellularDataToggling)? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.refreshService = refreshService
        self.healthService = healthService
        self.database = database
        self.toggler = toggler
        self.configuration = configuration
    }

    /// 刷新单个应用（ID 签页单刷入口，应用内手动）：蜂窝
    /// 时执行前先弹转跳确认，见文件头提示门说明。
    public func refresh(bundleID: String) async throws -> RefreshResult {
        let service = try requireService()
        let environment = try await manualPromptGate(method: .inAppManual)
        await beginCard(environment: environment)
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

    /// 刷新全部（出步进卡）。`method` 默认应用内手动；自动
    /// 续签蜂窝确认传 `.autoRefresh`，历史方式如实记自动
    /// 续签，步进卡仍按当前模式建（蜂窝转跳 6 步）。
    public func refreshAll(
        method: RefreshMethod = .inAppManual
    ) async throws -> RefreshAllResult {
        let service = try requireService()
        let environment = try await manualPromptGate(method: method)
        await beginCard(environment: environment)
        snapshot.isRefreshing = true
        defer { snapshot.isRefreshing = false }
        do {
            let summary = try await service.refreshAll(method: method)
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

    /// 删除单条刷新历史记录（左划删除；只删记录，不影响
    /// 应用）。先乐观移除该行（左划动画即时收起、历史头
    /// 随剩余最新一条更新），落盘失败或记录已不存在时
    /// 重载恢复真实列表并抛错，不假装删成功。
    public func deleteHistoryEntry(id: String) async throws {
        let database = try requireDatabase()
        history.removeAll { $0.id == id }
        historyHeader = history.first
        do {
            let deleted = try await database.deleteRefreshHistoryEntry(id: id)
            guard deleted else {
                // 记录已不存在（如已被清除）：如实报错，
                // 不把「没删到」报成删除成功。
                throw AppError.runtime(
                    reason: "This refresh history record no longer exists."
                )
            }
        } catch {
            UnifiedLogger.shared.error(
                error, context: "删除刷新记录失败（\(id)）", category: .database
            )
            await reloadHistory()
            throw error
        }
        await reloadHistory()
    }

    /// 清除全部刷新历史记录（只删记录，不影响应用）。
    /// 先乐观清空列表与历史头（空态即时可见），落盘失败
    /// 时重载恢复真实列表并抛错，不假装清成功。
    public func clearHistory() async throws {
        let database = try requireDatabase()
        history = []
        historyHeader = nil
        do {
            try await database.clearRefreshHistory()
        } catch {
            UnifiedLogger.shared.error(
                error, context: "清除全部刷新记录失败", category: .database
            )
            await reloadHistory()
            throw error
        }
        await reloadHistory()
    }

    private func requireDatabase() throws -> DatabaseStack {
        guard let database else {
            throw AppError.runtime(reason: "Refresh history is unavailable.")
        }
        return database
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

    // MARK: - 手动刷新提示门

    /// UI 层回报手动提示的用户选择：确认转跳传 true，取消 /
    /// 告知类提示点「完成」传 false。幂等：无挂起提示时
    /// 无操作（弹窗关闭绑定与按钮回调可能各报一次）。
    public func resolveManualPrompt(confirmed: Bool) {
        guard let continuation = promptContinuation else { return }
        promptContinuation = nil
        pendingManualPrompt = nil
        continuation.resume(returning: confirmed)
    }

    /// 手动刷新执行前提示门。返回探测环境结论供建卡复用
    /// （卡步序与提示判定同源，不二次探测出不一致结论；
    /// 管线内仍按其自身探测执行，网络在确认期间变化时
    /// 管线拦截照常生效）。非手动触发 / 无 toggler（未接线，
    /// 生产恒有）直接放行且不探测。需弹窗时挂起等用户
    /// 选择：确认放行，取消 / 告知类抛 `CancellationError`
    /// （不执行、不建卡、不写历史）。提示已挂起时新触发
    /// 同样抛 `CancellationError`——同一次触发只弹一次，
    /// 不叠弹窗、不排队等第二个确认。
    private func manualPromptGate(
        method: RefreshMethod
    ) async throws -> RefreshEnvironment? {
        guard method == .inAppManual, let toggler else { return nil }
        guard pendingManualPrompt == nil else {
            throw CancellationError()
        }
        let environment = await toggler.environment()
        let decision = ManualRefreshPromptGate.decide(
            mode: RefreshModeDecision.decide(environment),
            method: method,
            isCellularJumpEnabled: configuration.isCellularRefreshEnabled
        )
        guard decision.requiresPrompt else { return environment }
        // 探测期间另一触发已挂起提示：本触发按取消处理。
        guard pendingManualPrompt == nil else {
            throw CancellationError()
        }
        let confirmed = await withCheckedContinuation {
            (continuation: CheckedContinuation<Bool, Never>) in
            promptContinuation = continuation
            pendingManualPrompt = ManualRefreshPrompt(decision: decision)
        }
        guard confirmed, decision == .confirmCellularJump else {
            throw CancellationError()
        }
        return environment
    }

    /// 按当前模式建卡（开关步只在真的会开关时出现）。
    /// `environment` 为提示门已探测的结论（手动入口传入，
    /// 与提示判定同源）；nil 时（自动续签确认通道等非手动
    /// 入口）现探测。无 toggler（未接线）时按 Wi-Fi 4 步
    /// 建卡；生产接线恒有 toggler，蜂窝转跳走 6 步
    /// （srv 2026-12-08 决定）。
    private func beginCard(environment: RefreshEnvironment? = nil) async {
        var kind = StepProgressKind.refreshWiFi
        if let environment {
            kind = StepProgressKind(mode: RefreshModeDecision.decide(environment))
        } else if let toggler {
            let probed = await toggler.environment()
            kind = StepProgressKind(mode: RefreshModeDecision.decide(probed))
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

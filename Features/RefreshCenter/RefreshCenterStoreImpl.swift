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
//
// 客人单刷（D6）：客人刷新就地重签、不开关数据，执行前先按
// 数据库记录 / 宿主自条目区分客人 / 侧载（与管线
// `RefreshServiceImpl.refresh` 同口径）；客人跳过蜂窝确认门
// 与 unknown 拦截，也不建侧载步进卡（signing 阶段无对应
// 步序种类——新增种类需同步 AppStepCard 标题 switch，该
// 文件不在本批范围；客人进度由行内刷新态呈现）。分类读
// 失败 / 数据库未接线时按侧载保守处理（宁可多弹一次确认，
// 不让侧载刷新绕过提示门静默转跳）。
//
// 防重入（D7）：Store 层单飞门控——同类重复触发（全部+
// 全部、同应用单刷）合并到进行中的同一任务；异类并发
// （全部+单刷、双单刷）拒绝并抛可见错误（复用
// `myapps.refresh.running` 文案，UI 弹窗呈现），不覆盖
// 进行中的步进卡。卡片归属以批次 token 核对，finish 只
// 收尾自己的卡；下载卡同理（深度计数配对 begin/finish）。
//
// 空批次（D11）：手动全部刷新且无活动侧载应用（含宿主
// 自条目确保后仍为空）时不弹转跳确认、不进管线，直接
// 返回空汇总，UI 据空结果给「没有可刷新的应用」说明。
//
// 模式双探测（D3 Store 侧）：建卡时重新探测（提示确认
// 期间网络可能已变，不复用提示门结论）；管线若上报
// `mode:<RefreshMode.rawValue>` 阶段事件，卡经
// `StepProgressState.updateKind` 跟随修正步序。现有管线
// 阶段字符串不带模式（Wi-Fi 与转跳都发 toggling 阶段），
// 单凭阶段无法判别——管线侧补发 mode 事件为跨界需求，
// 见批次汇报。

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
    /// 宿主自描述提供者（客人/侧载分类与空批次判定用；
    /// 测试注入固定值或 nil，与管线同一口径）。
    private let hostDescriptorProvider: @Sendable () -> HostAppDescriptor?
    private let logger: UnifiedLogger
    /// 挂起等待用户选择的手动刷新调用（同一次触发只弹一次；
    /// 单飞门控下提示期间同类合并、异类拒绝，不叠弹窗）。
    private var promptContinuation: CheckedContinuation<Bool, Never>?

    /// 建卡代次：每次建卡递增，旧卡的延迟清除凭代次作废，
    /// 不得清掉新任务的卡。
    private var cardGeneration = 0
    private var cardClearTask: Task<Void, Never>?
    /// 当前步进卡的归属批次 token（刷新批次或下载任务）；
    /// finish / 阶段推进只认自己的卡（D7）。
    private var cardOwner: UUID?
    /// 下载卡归属与 begin/finish 配对深度：并发下载只出
    /// 一张卡，全部 finish 后才收尾；begin 被进行中刷新
    /// 卡挡下时 finish 不得误收尾刷新卡。
    private var downloadCardOwner: UUID?
    private var downloadCardDepth = 0

    /// 进行中的刷新批次（Store 层单飞门控，D7）。
    private enum ActiveRefreshKind: Equatable {
        case single(bundleID: String)
        case all
    }
    private enum ActiveRefreshTask {
        case single(Task<RefreshResult, Error>)
        case all(Task<RefreshAllResult, Error>)
    }
    private struct ActiveRefresh {
        let token: UUID
        let kind: ActiveRefreshKind
        let task: ActiveRefreshTask
    }
    private var activeRefresh: ActiveRefresh?

    public init(
        refreshService: (any RefreshService)?,
        healthService: any HealthCheckService,
        database: DatabaseStack?,
        toggler: (any CellularDataToggling)? = nil,
        configuration: Configuration = Configuration(),
        hostDescriptorProvider: @escaping @Sendable () -> HostAppDescriptor? = {
            HostSelfEntry.currentDescriptor()
        },
        logger: UnifiedLogger = .shared
    ) {
        self.refreshService = refreshService
        self.healthService = healthService
        self.database = database
        self.toggler = toggler
        self.configuration = configuration
        self.hostDescriptorProvider = hostDescriptorProvider
        self.logger = logger
    }

    /// 刷新单个应用（ID 签页单刷入口，应用内手动）：侧载
    /// 应用蜂窝时执行前先弹转跳确认，见文件头提示门说明；
    /// 客人应用不开关数据，跳过提示门（D6）。进行中同应用
    /// 重复触发合并到同一任务，异类并发拒绝（D7）。
    public func refresh(bundleID: String) async throws -> RefreshResult {
        let service = try requireService()
        if let active = activeRefresh {
            if active.kind == .single(bundleID: bundleID),
               case .single(let task) = active.task {
                return try await task.value
            }
            throw alreadyRefreshingError()
        }
        let token = UUID()
        let task = Task {
            try await self.performRefresh(
                bundleID: bundleID, service: service, token: token
            )
        }
        activeRefresh = ActiveRefresh(
            token: token, kind: .single(bundleID: bundleID), task: .single(task)
        )
        snapshot.isRefreshing = true
        return try await task.value
    }

    private func performRefresh(
        bundleID: String,
        service: any RefreshService,
        token: UUID
    ) async throws -> RefreshResult {
        defer { clearActiveRefresh(token: token) }
        if await isGuestRefresh(bundleID: bundleID) {
            // 客人就地重签：不弹蜂窝确认、不受 unknown 拦截、
            // 不建侧载 6/4 步卡（signing 无对应步序，见文件头）。
            // 清掉上一任务保留的终态卡，避免客人阶段串到旧卡。
            cardGeneration += 1
            cardClearTask?.cancel()
            stepCard = nil
            cardOwner = token
            do {
                let result = try await service.refresh(bundleID: bundleID)
                finishCard(success: result.isSuccess, owner: token)
                await reloadHistory()
                return result
            } catch {
                finishCard(success: false, owner: token)
                await reloadHistory()
                throw error
            }
        }
        _ = try await manualPromptGate(method: .inAppManual)
        await beginCard(owner: token)
        do {
            let result = try await service.refresh(bundleID: bundleID)
            finishCard(success: result.isSuccess, owner: token)
            await reloadHistory()
            return result
        } catch {
            finishCard(success: false, owner: token)
            await reloadHistory()
            throw error
        }
    }

    /// 客人 / 侧载分类（与管线同口径）：宿主自条目恒侧载；
    /// 数据库记录 target == sideloaded 为侧载；其余（客人
    /// 记录、无记录的磁盘客人）为客人。数据库未接线 / 读取
    /// 失败时按侧载保守处理，不绕过提示门。
    private func isGuestRefresh(bundleID: String) async -> Bool {
        if HostSelfEntry.isHost(
            bundleID: bundleID, descriptor: hostDescriptorProvider()
        ) {
            return false
        }
        guard let database else { return false }
        do {
            let record = try await database.installedAppRecord(bundleID: bundleID)
            return record?.target != "sideloaded"
        } catch {
            logger.error(
                error,
                context: "单刷分类读取失败（\(bundleID)），按侧载走提示门",
                category: .database
            )
            return false
        }
    }

    /// 刷新全部（出步进卡）。`method` 默认应用内手动；自动
    /// 续签蜂窝确认传 `.autoRefresh`，历史方式如实记自动
    /// 续签，步进卡仍按当前模式建（蜂窝转跳 6 步）。
    /// 进行中同类重复触发合并，异类并发拒绝（D7）；
    /// 手动且无活动侧载应用时不弹确认、直接返回空汇总
    /// （D11，UI 给无可刷新说明）。
    public func refreshAll(
        method: RefreshMethod = .inAppManual
    ) async throws -> RefreshAllResult {
        let service = try requireService()
        if let active = activeRefresh {
            // 全部刷新不分触发方式合并（手动与自动续签确认
            // 并发时同一批次，先到者方式为准），避免自动
            // 续签被拒后误记失败退避。
            if active.kind == .all,
               case .all(let task) = active.task {
                return try await task.value
            }
            throw alreadyRefreshingError()
        }
        let token = UUID()
        let task = Task {
            try await self.performRefreshAll(
                method: method, service: service, token: token
            )
        }
        activeRefresh = ActiveRefresh(
            token: token, kind: .all, task: .all(task)
        )
        snapshot.isRefreshing = true
        return try await task.value
    }

    private func performRefreshAll(
        method: RefreshMethod,
        service: any RefreshService,
        token: UUID
    ) async throws -> RefreshAllResult {
        defer { clearActiveRefresh(token: token) }
        if method == .inAppManual, await hasNoActiveSideloadedApps() {
            logger.info(
                "手动全部刷新：无活动侧载应用，不弹转跳确认、不进管线",
                category: .refresh
            )
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        _ = try await manualPromptGate(method: method)
        await beginCard(owner: token)
        do {
            let summary = try await service.refreshAll(method: method)
            snapshot.lastRefreshAllResult = summary
            finishCard(success: summary.failureCount == 0, owner: token)
            await reloadHistory()
            return summary
        } catch {
            finishCard(success: false, owner: token)
            await reloadHistory()
            throw error
        }
    }

    /// 是否确无活动侧载应用（空批次判定，D11）：先确保宿主
    /// 自条目（与管线 / 自动续签同一口径，宿主本身可续签
    /// 时不算空），再读活动侧载列表。数据库未接线 / 读取
    /// 失败时返回 false（不误报空批次，交提示门与管线
    /// 如实处理并记日志）。
    private func hasNoActiveSideloadedApps() async -> Bool {
        guard let database else { return false }
        do {
            _ = try await HostSelfEntry.ensureRecord(
                database: database, descriptor: hostDescriptorProvider()
            )
        } catch {
            logger.error(
                error, context: "空批次判定：宿主自条目生成失败",
                category: .database
            )
        }
        do {
            return try await database.activeSideloadedApps().isEmpty
        } catch {
            logger.error(
                error, context: "空批次判定：活动侧载列表读取失败",
                category: .database
            )
            return false
        }
    }

    /// 异类并发拒绝的可见错误（复用现有「正在刷新…」
    /// 文案，UI 弹窗呈现；不静默吞、不叠卡）。
    private func alreadyRefreshingError() -> AppError {
        AppError.runtime(
            reason: LocalizedText.string("myapps.refresh.running")
        )
    }

    /// 批次收尾清理单飞门控（只清自己的批次）。
    private func clearActiveRefresh(token: UUID) {
        guard activeRefresh?.token == token else { return }
        activeRefresh = nil
        snapshot.isRefreshing = false
        if cardOwner == token {
            cardOwner = nil
        }
    }

    public func cancelRefresh(bundleID: String) async throws {
        try await requireService().cancelRefresh(bundleID: bundleID)
    }

    public func runHealthCheck() async throws {
        snapshot.healthResult = try await healthService.runHealthCheck()
    }

    /// 重载历史头与历史列表。读取失败记日志且保留上次
    /// 结果，不把读失败伪装成「无记录」（D3）；真无记录
    /// 时 latestRefreshAttempt 返回 nil、列表为空，照常
    /// 呈现无记录。数据库未接线同样记日志区分。
    public func reloadHistory() async {
        guard let database else {
            logger.warning(
                "刷新历史重载跳过：数据库未接线，历史头保持现状（不等于无记录）",
                category: .database
            )
            return
        }
        do {
            historyHeader = try await database.latestRefreshAttempt()
        } catch {
            logger.error(
                error,
                context: "刷新历史头读取失败，保持上次结果（不等于无记录）",
                category: .database
            )
        }
        do {
            history = try await database.refreshHistory()
        } catch {
            logger.error(
                error,
                context: "刷新历史列表读取失败，保持上次结果（不等于无记录）",
                category: .database
            )
        }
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
    /// 无卡 / 卡已终态时忽略（例如快捷指令触发的刷新不在
    /// 应用内出卡、客人单刷不建卡）；阶段与卡种类不匹配时
    /// 由 advance 内部过滤，不串卡（D7）。管线补发
    /// `mode:<rawValue>` 事件时卡跟随修正步序（D3）。
    public func advanceStepCard(stage: String) {
        guard var card = stepCard, !card.isFinished, !card.isFailed else { return }
        card.advance(stage: stage)
        stepCard = card
    }

    /// 下载/导入安装开始：出下载 4 步卡（准备 → 下载 → 签名 → 安装）。
    /// 刷新进行中 / 已有未终态卡时不覆盖现卡（安装照常
    /// 进行，只是不出卡），finish 配对深度仍计数，绝不
    /// 误收尾别人的卡（D7）。
    public func beginDownloadCard() {
        downloadCardDepth += 1
        guard activeRefresh == nil,
              stepCard == nil || stepCard!.isFinished || stepCard!.isFailed
        else {
            logger.info(
                "下载步进卡跳过：已有进行中任务卡，不覆盖",
                category: .refresh
            )
            return
        }
        let owner = UUID()
        downloadCardOwner = owner
        cardGeneration += 1
        cardClearTask?.cancel()
        stepCard = StepProgressState(kind: .download)
        cardOwner = owner
    }

    /// 下载/导入安装结束：全部配对 finish 后才收尾自己的
    /// 下载卡，终态短暂保留后清卡。
    public func finishDownloadCard(success: Bool) {
        guard downloadCardDepth > 0 else { return }
        downloadCardDepth -= 1
        guard downloadCardDepth == 0, let owner = downloadCardOwner else { return }
        downloadCardOwner = nil
        finishCard(success: success, owner: owner)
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

    /// 手动刷新执行前提示门。返回探测环境结论（仅供调用方
    /// 参考；建卡在确认后重新探测，确认期间网络变化时卡
    /// 步序跟随最新结论，管线内仍按其自身探测执行、拦截
    /// 照常生效）。非手动触发 / 无 toggler（未接线，
    /// 生产恒有）直接放行且不探测。需弹窗时挂起等用户
    /// 选择：确认放行，取消 / 告知类抛 `CancellationError`
    /// （不执行、不建卡、不写历史）。单飞门控下提示期间
    /// 的同类触发合并、异类拒绝（D7），不会叠第二个弹窗；
    /// 提示已挂起的兜底检查保留。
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
    /// 建卡时刻重新探测（D3 Store 侧）：提示确认期间网络
    /// 可能已变，复用提示门结论会让卡步序与管线实际模式
    /// 不一致；重探测把不一致窗口收窄到管线自身探测前
    /// 的极短时间，剩余不一致靠管线 `mode:` 事件修正
    /// （跨界需求见文件头）。无 toggler（未接线）时按
    /// Wi-Fi 4 步建卡；生产接线恒有 toggler，蜂窝转跳走
    /// 6 步（srv 2026-12-08 决定）。
    private func beginCard(owner: UUID) async {
        var kind = StepProgressKind.refreshWiFi
        if let toggler {
            let probed = await toggler.environment()
            kind = StepProgressKind(mode: RefreshModeDecision.decide(probed))
        }
        cardGeneration += 1
        cardClearTask?.cancel()
        stepCard = StepProgressState(kind: kind)
        cardOwner = owner
    }

    /// 任务收尾：只收尾归属 token 自己的卡（D7），置终态
    /// （全部完成 / 停在当前步失败），延迟清除回空闲无卡；
    /// 期间新任务建卡则旧清除作废。无卡（客人单刷）或
    /// 卡已被别的任务接管时无操作。
    private func finishCard(success: Bool, owner: UUID) {
        guard cardOwner == owner, var card = stepCard else { return }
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
            self.cardOwner = nil
        }
    }
}

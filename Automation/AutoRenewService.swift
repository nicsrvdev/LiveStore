// AutoRenewService.swift — LiveStore Phase 5 Wave 4 / srv 2026-12-10 双条件方案
//
// 打开应用时自动续签（base LCAutoRefresh 语义，统一架构内直接调
// 刷新管线，不复活客容器通道）。srv 2026-12-10 双条件方案：
// - 两个独立设定：续签间隔（满多少天打开 App 时检查，1–6 天
//   默认 6）+ 应用剩余天数阈值（剩余不超过多少天才续签，
//   1–6 天默认 3）。双条件都满足才执行：已满间隔，且至少一个
//   ID 签/侧载应用（含 LiveStore 自身条目）剩余 ≤ 阈值天数。
// - 满间隔但全部剩余 > 阈值：不执行，刷新记录写一条「自动
//   续签已跳过」+ 详情。同一轮（同一到期时刻）只记一次，
//   标记持久化，重启不重记；后续打开/网络变化仍复查，剩余
//   跨过阈值后照常触发，不永久吞掉。
// - 满间隔 + 有 ≤ 阈值 + Wi-Fi：直接后台执行（既有行为）。
// - 满间隔 + 有 ≤ 阈值 + 蜂窝（转跳模式）：不自动转跳、不整轮
//   跳过——置蜂窝提醒状态，首页「ID签」药丸黄色抖动；点按
//   药丸弹确认（优先于进 ID 签页），确认走现有蜂窝转跳 6 步
//   （经注入的 confirmedRunner 出步进卡）；取消本轮不反复
//   弹窗（取消标记按轮次持久化），药丸保留黄色，网络切回
//   Wi-Fi 复查时按规则自动执行（或剩余已 > 阈值则恢复正常
//   并按跳过规则记一条）。
// - 四步工作流会话进行中：快捷指令正在开关数据，自动续签
//   不介入、不提醒（skippedWorkflowActive），下次复查再判。
// - 冷启动、回到前台、网络路径变化时复查（网络变化经健康
//   自动检测协调器的 additionalAutoRecheck 同源触发，DI 接线）。
// - 只在成功后更新上次成功时间（新一轮开始，跳过/取消标记
//   随到期时刻变化自然失效）；失败记尝试时间，24 小时内
//   不重试。手动刷新在跑时让路，不记任何时间、不改提醒态。
// - 并发复查只跑一轮（回前台/网络变化会反复响）；已结束的
//   轮次靠上次成功/退避/提醒态去重，不靠进程内一次性标记，
//   否则跨过阈值或切回 Wi-Fi 时同进程内无法再触发。

import Foundation

/// 自动续签一轮复查的结论。
public enum AutoRenewOutcome: Sendable, Equatable {
    /// 开关关（提醒态已清）。
    case disabled
    /// 未满间隔（含失败 24 小时退避；提醒态已清）。
    case notDue
    /// 另一轮复查/执行正在进行，本次合并掉。
    case alreadyRunning
    /// 手动刷新在跑，让路（提醒态不变，下次复查再判）。
    case yieldedToManual
    /// 满间隔但全部应用剩余 > 阈值，本轮跳过。
    /// `recorded` 为本次是否新写了跳过记录（同轮只写一次）。
    case skippedAllFresh(recorded: Bool)
    /// 满双条件且蜂窝：已置黄色提醒，等点按确认。
    /// `promptDismissed` 为本轮已取消过确认（不再弹窗）。
    case cellularReminderPending(promptDismissed: Bool)
    /// 四步工作流会话进行中，不介入。
    case skippedWorkflowActive
    /// 确认转跳时已无待确认提醒（状态已变，不执行）。
    case notPending
    /// 续签成功。
    case succeeded
    /// 续签失败（记尝试时间，24 小时退避）。
    case failed(String)
}

/// 自动续签服务（双条件状态机）。
public final class AutoRenewService: @unchecked Sendable {

    public static let minIntervalDays = 1
    public static let maxIntervalDays = 6
    public static let defaultIntervalDays = 6
    public static let minRemainingThresholdDays = 1
    public static let maxRemainingThresholdDays = 6
    public static let defaultRemainingThresholdDays = 3
    public static let failureRetryInterval: TimeInterval = 24 * 60 * 60

    private let configuration: Configuration
    private let refreshService: any RefreshService
    private let toggler: any CellularDataToggling
    /// 全部 ID 签/侧载应用（含宿主自条目）的描述文件过期日；
    /// 未知过期日为 nil 元素。DI 接线确保自条目存在后读活动
    /// 侧载列表，与全部刷新同一口径。
    private let expirationDatesProvider: @Sendable () async -> [Date?]
    /// 写一条「自动续签已跳过」刷新记录（详情 + 时间）。
    private let skipHistoryRecorder: @Sendable (String, Date) async -> Void
    private let now: @Sendable () -> Date
    private let logger: UnifiedLogger

    private let lock = NSLock()
    private var running = false
    private var reminderState: AutoRenewReminderState = .none
    /// 蜂窝确认后的执行通道：DI 接到刷新中心（出 6 步步进卡，
    /// method = autoRefresh）；未接线时直调刷新服务（管线仍走
    /// 转跳模式，只是不出卡）。
    private var confirmedRunner: (@Sendable () async throws -> RefreshAllResult)?
    /// 提醒态变化发布（DI 接到 AppState，首页药丸只读呈现）。
    private var reminderStateHandler: (@MainActor @Sendable (AutoRenewReminderState) -> Void)?

    public init(
        configuration: Configuration,
        refreshService: any RefreshService,
        toggler: any CellularDataToggling,
        expirationDatesProvider: @escaping @Sendable () async -> [Date?],
        skipHistoryRecorder: @escaping @Sendable (String, Date) async -> Void,
        now: @escaping @Sendable () -> Date = { Date() },
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.refreshService = refreshService
        self.toggler = toggler
        self.expirationDatesProvider = expirationDatesProvider
        self.skipHistoryRecorder = skipHistoryRecorder
        self.now = now
        self.logger = logger
    }

    /// 生效续签间隔天数（1…6；0 按默认 6）。
    public var intervalDays: Int {
        let raw = configuration.lcAutoRefreshIntervalDays
        guard raw != 0 else { return Self.defaultIntervalDays }
        return min(max(raw, Self.minIntervalDays), Self.maxIntervalDays)
    }

    /// 生效剩余天数阈值（1…6；0 按默认 3）。
    public var remainingThresholdDays: Int {
        let raw = configuration.lcAutoRefreshRemainingThresholdDays
        guard raw != 0 else { return Self.defaultRemainingThresholdDays }
        return min(
            max(raw, Self.minRemainingThresholdDays),
            Self.maxRemainingThresholdDays
        )
    }

    /// 当前蜂窝提醒态（与发布给 AppState 的一致）。
    public var currentReminderState: AutoRenewReminderState {
        lock.withLock { reminderState }
    }

    /// 接线蜂窝确认执行通道（DI 在刷新中心建好后调用）。
    public func setConfirmedRunner(
        _ runner: (@Sendable () async throws -> RefreshAllResult)?
    ) {
        lock.withLock { confirmedRunner = runner }
    }

    /// 接线提醒态发布（DI 接到 AppState）；接线时立即发布
    /// 当前态，避免接线前已置的提醒丢失。
    public func setReminderStateHandler(
        _ handler: (@MainActor @Sendable (AutoRenewReminderState) -> Void)?
    ) {
        let state = lock.withLock { () -> AutoRenewReminderState in
            reminderStateHandler = handler
            return reminderState
        }
        if let handler {
            Task { @MainActor in handler(state) }
        }
    }

    /// 复查一轮（冷启动/回前台/网络变化调用）：按双条件与
    /// 当前网络决定执行、跳过记记录、或置蜂窝提醒。
    @discardableResult
    public func checkAndRunIfDue() async -> AutoRenewOutcome {
        guard configuration.lcAutoRefreshEnabled else {
            setReminderState(.none)
            return .disabled
        }
        guard claimRun() else { return .alreadyRunning }
        defer { lock.withLock { running = false } }

        let current = now()
        guard let dueSince = dueSince(asOf: current) else {
            setReminderState(.none)
            return .notDue
        }
        if isInFailureBackoff(asOf: current) {
            setReminderState(.none)
            return .notDue
        }

        if await refreshService.isRefreshing {
            logger.debug("自动续签：手动刷新在跑，让路", category: .automation)
            return .yieldedToManual
        }

        let expirations = await expirationDatesProvider()
        guard Self.hasExpiringApp(
            expirations: expirations,
            thresholdDays: remainingThresholdDays,
            asOf: current
        ) else {
            // 满间隔但全部剩余 > 阈值：跳过并记一条（同轮
            // 只记一次）；不记成功/尝试时间，后续复查仍判，
            // 剩余跨过阈值后照常触发。
            setReminderState(.none)
            let recorded = await recordSkipIfNeeded(dueSince: dueSince, at: current)
            logger.info(
                "自动续签：满间隔但全部应用剩余均大于设定天数，跳过本轮"
                    + (recorded ? "（已记刷新记录）" : "（本轮已记过）"),
                category: .automation
            )
            return .skippedAllFresh(recorded: recorded)
        }

        let environment = await toggler.environment()
        let mode = RefreshModeDecision.decide(environment)
        switch mode {
        case .directWiFi:
            // Wi-Fi 满双条件：直接后台执行（既有行为）。
            return await executeRenewal(confirmed: false)
        case .shortcutJumps:
            // 蜂窝：不自动转跳、不整轮跳过，置黄色提醒等确认。
            let dismissed = configuration
                .lcAutoRefreshPromptDismissedForDueSince == dueSince
            setReminderState(.cellularPending(promptDismissed: dismissed))
            logger.info(
                "自动续签：满双条件且蜂窝，药丸黄色提醒待确认"
                    + (dismissed ? "（本轮已取消过确认）" : ""),
                category: .automation
            )
            return .cellularReminderPending(promptDismissed: dismissed)
        case .workflowToggle:
            // 四步工作流进行中：快捷指令负责开关数据，不介入。
            setReminderState(.none)
            logger.info("自动续签：四步工作流进行中，不介入", category: .automation)
            return .skippedWorkflowActive
        }
    }

    /// 用户点按黄色药丸并确认「执行转跳续签」：走现有蜂窝
    /// 转跳 6 步（confirmedRunner 出步进卡）。确认即消费提醒；
    /// 若确认瞬间已切回 Wi-Fi，管线按 Wi-Fi 直刷执行（同一次
    /// 确认，不重复执行）；提醒已失效则不跑。
    @discardableResult
    public func confirmCellularRenewal() async -> AutoRenewOutcome {
        let pending = currentReminderState
        guard pending.isPending else { return .notPending }
        guard claimRun() else { return .alreadyRunning }
        defer { lock.withLock { running = false } }
        setReminderState(.none)
        if await refreshService.isRefreshing {
            // 让路不消费提醒：恢复黄色态，下次复查/点按再判。
            setReminderState(pending)
            logger.debug("自动续签确认：手动刷新在跑，让路", category: .automation)
            return .yieldedToManual
        }
        return await executeRenewal(confirmed: true)
    }

    /// 用户取消蜂窝确认：本轮不反复弹窗（按轮次持久化，
    /// 重启也不再弹），药丸保留黄色；切回 Wi-Fi 复查时
    /// 自动执行或恢复正常。
    public func dismissCellularPrompt() {
        guard currentReminderState.isPending else { return }
        if let dueSince = dueSince(asOf: now()) {
            configuration.lcAutoRefreshPromptDismissedForDueSince = dueSince
        }
        setReminderState(.cellularPending(promptDismissed: true))
        logger.info("自动续签：用户取消蜂窝确认，本轮不再弹窗", category: .automation)
    }

    // MARK: - 判定（纯函数，可单测）

    /// 是否至少一个应用剩余 ≤ 阈值天数。过期日未知（nil）
    /// 按「需要续签」计——无法证明剩余 > 阈值时宁可触发，
    /// 也不把未知当新鲜跳过；无任何应用时为 false（走跳过
    /// 记录路径）。已过期自然 ≤ 阈值。
    public static func hasExpiringApp(
        expirations: [Date?],
        thresholdDays: Int,
        asOf current: Date
    ) -> Bool {
        let limit = current.addingTimeInterval(
            TimeInterval(thresholdDays * 24 * 60 * 60)
        )
        return expirations.contains { expiration in
            guard let expiration else { return true }
            return expiration <= limit
        }
    }

    /// 本轮到期时刻（上次成功 + 间隔）；未满间隔为 nil，
    /// 从未成功过视为已到期（到期时刻为 distantPast，
    /// 同一轮标识稳定，跳过/取消标记可按它去重）。
    private func dueSince(asOf current: Date) -> Date? {
        guard let lastSuccess = configuration.lcAutoRefreshLastSuccess else {
            return .distantPast
        }
        let due = lastSuccess.addingTimeInterval(
            TimeInterval(intervalDays * 24 * 60 * 60)
        )
        return current >= due ? due : nil
    }

    /// 失败后 24 小时退避内（成功后不退避）。
    private func isInFailureBackoff(asOf current: Date) -> Bool {
        guard let lastAttempt = configuration.lcAutoRefreshLastAttempt,
              lastAttempt > (configuration.lcAutoRefreshLastSuccess ?? .distantPast)
        else { return false }
        return current.timeIntervalSince(lastAttempt) < Self.failureRetryInterval
    }

    /// 同轮只写一次跳过记录；返回本次是否新写。
    private func recordSkipIfNeeded(dueSince: Date, at current: Date) async -> Bool {
        guard configuration.lcAutoRefreshSkipRecordedForDueSince != dueSince else {
            return false
        }
        // 先落标记再写记录：并发/重入复查不重复写；记录写
        // 失败时标记已在，宁可少记一条也不刷屏（落盘失败在
        // DI 侧记日志）。
        configuration.lcAutoRefreshSkipRecordedForDueSince = dueSince
        await skipHistoryRecorder(
            LocalizedText.string("autoRenew.skipped.detail"),
            current
        )
        return true
    }

    /// 执行一轮续签并记成功/尝试时间。`confirmed` 为蜂窝
    /// 确认通道（出步进卡）；Wi-Fi 后台执行直调刷新服务。
    private func executeRenewal(confirmed: Bool) async -> AutoRenewOutcome {
        setReminderState(.none)
        do {
            let summary: RefreshAllResult
            if confirmed, let runner = lock.withLock({ confirmedRunner }) {
                summary = try await runner()
            } else {
                summary = try await refreshService.refreshAll(method: .autoRefresh)
            }
            if summary.failureCount == 0 {
                configuration.lcAutoRefreshLastSuccess = now()
                logger.info("自动续签成功：\(summary.successCount) 个应用", category: .automation)
                return .succeeded
            }
            configuration.lcAutoRefreshLastAttempt = now()
            let reason = summary.results.first(where: { !$0.isSuccess })?.errorDescription
                ?? LocalizedText.string("refresh.error.failed")
            logger.warning("自动续签失败：\(reason)", category: .automation)
            return .failed(reason)
        } catch {
            configuration.lcAutoRefreshLastAttempt = now()
            logger.warning("自动续签失败：\(error.localizedDescription)", category: .automation)
            return .failed(error.localizedDescription)
        }
    }

    private func claimRun() -> Bool {
        lock.withLock {
            if running { return false }
            running = true
            return true
        }
    }

    private func setReminderState(_ state: AutoRenewReminderState) {
        let handler = lock.withLock {
            () -> (@MainActor @Sendable (AutoRenewReminderState) -> Void)? in
            guard reminderState != state else { return nil }
            reminderState = state
            return reminderStateHandler
        }
        if let handler {
            Task { @MainActor in handler(state) }
        }
    }
}

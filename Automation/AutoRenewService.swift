// AutoRenewService.swift — LiveStore Phase 5 Wave 4 / srv 2026-12-10 简化方案
//
// 打开应用时自动续签（base LCAutoRefresh 语义，统一架构内直接调
// 刷新管线，不复活客容器通道）。srv 2026-12-10 06:45 简化：
// 取消续签间隔触发条件，只保留单一条件——打开 App（冷启动 /
// 回到前台 / 网络路径变化复查）时，任一 ID 签/侧载应用（含
// LiveStore 自身条目）剩余天数严格小于设定天数（阈值 1–6 天，
// 默认 3）即触发；全部剩余 ≥ 设定天数不执行，也不写跳过记录
// （简化去掉，避免每次打开刷历史；旧跳过记录的呈现保留）。
// - 有剩余 < 设定 + Wi-Fi：直接后台执行。
// - 有剩余 < 设定 + 蜂窝（转跳模式）：不自动转跳、不整轮
//   跳过——置蜂窝提醒状态，首页「ID签」药丸黄色抖动；点按
//   药丸弹确认（优先于进 ID 签页），确认走现有蜂窝转跳 6 步
//   （经注入的 confirmedRunner 出步进卡）；取消后本轮不反复
//   弹窗（取消标记按本轮最早到期日持久化），药丸保留黄色，
//   网络切回 Wi-Fi 复查时自动执行（或剩余已 ≥ 设定则恢复
//   正常）。
// - 四步工作流会话进行中：快捷指令正在开关数据，自动续签
//   不介入、不提醒（skippedWorkflowActive），下次复查再判。
// - 防重复（非间隔条件）：一轮以触发应用的最早到期日为标识；
//   成功后同一到期日仍 < 设定不再重复执行，到期日变化
//   （新一轮）照常触发。过期日未知（nil）仍触发，但轮次
//   标识按日取（D9）：旧实现恒 distantPast，成功/取消后
//   永久命中、再也不触发/弹窗；按日后同日去重、次日若
//   仍未知照常再判（旧 distantPast 标记自然失效、自愈）。
//   失败记尝试时间，24 小时内不重试。手动刷新在跑时
//   让路，不记时间、不改提醒态。并发复查只跑一轮。
// - 过期日提供者返回空数组（D9）：生产接线先确保宿主
//   自条目再读活动侧载，空数组只可能来自数据库不可用 /
//   读取失败 / 自条目生成失败，不等于「全部新鲜」——记
//   警告日志、保留提醒态、不记尝试，下次复查再判。提供
//   者闭包在 DI 层把读错误吞成空数组，精确区分失败原因
//   需 DI 改为可抛错提供者（跨界需求，见批次汇报）。

import Foundation

/// 自动续签一轮复查的结论。
public enum AutoRenewOutcome: Sendable, Equatable {
    /// 开关关（提醒态已清）。
    case disabled
    /// 失败 24 小时退避内（提醒态已清）。
    case backoff
    /// 本轮（同一最早到期日）已成功续签过，不重复执行。
    case alreadyHandled
    /// 另一轮复查/执行正在进行，本次合并掉。
    case alreadyRunning
    /// 手动刷新在跑，让路（提醒态不变，下次复查再判）。
    case yieldedToManual
    /// 全部应用剩余 ≥ 设定天数，不执行、不记跳过记录。
    case skippedAllFresh
    /// 过期日提供者返回空数组（数据库不可用 / 读取失败 /
    /// 自条目生成失败）：不按全部新鲜静默跳过，保留提醒
    /// 态，下次复查再判（D9）。
    case skippedNoExpirationData
    /// 有应用剩余 < 设定且蜂窝：已置黄色提醒，等点按确认。
    /// `promptDismissed` 为本轮已取消过确认（不再弹窗）。
    case cellularReminderPending(promptDismissed: Bool)
    /// 四步工作流会话进行中，不介入。
    case skippedWorkflowActive
    /// 网络环境不可知（探测超时 / 无可识别接口）：不执行、
    /// 不置蜂窝提醒（不冒充蜂窝），下次复查重新探测。
    case skippedNetworkUnknown
    /// 蜂窝但转跳刷新总开关关：不置黄色提醒、不弹转跳
    /// 确认（用户已明确关闭应用内蜂窝转跳，确认后管线
    /// 也只会拦截失败）；切回 Wi-Fi 复查照常自动执行。
    case skippedCellularJumpDisabled
    /// 确认转跳时已无待确认提醒（状态已变，不执行）。
    case notPending
    /// 续签成功。
    case succeeded
    /// 续签失败（记尝试时间，24 小时退避）。
    case failed(String)
}

/// 自动续签服务（剩余天数单条件状态机）。
public final class AutoRenewService: @unchecked Sendable {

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
    private let now: @Sendable () -> Date
    private let logger: UnifiedLogger

    private let lock = NSLock()
    private var running = false
    private var reminderState: AutoRenewReminderState = .none
    /// 当前蜂窝提醒轮次标识（触发应用的最早到期日；含
    /// 未知过期日时为当日零点，见 triggerRoundKey），
    /// 确认/取消时落标记用。
    private var pendingRoundKey: Date?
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
        now: @escaping @Sendable () -> Date = { Date() },
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.refreshService = refreshService
        self.toggler = toggler
        self.expirationDatesProvider = expirationDatesProvider
        self.now = now
        self.logger = logger
    }

    /// 生效剩余天数阈值（1…6；0 按默认 3）：剩余严格小于
    /// 本值才触发。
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

    /// 复查一轮（冷启动/回前台/网络变化调用）：只按剩余
    /// 天数与当前网络决定执行、跳过、或置蜂窝提醒。
    @discardableResult
    public func checkAndRunIfDue() async -> AutoRenewOutcome {
        guard configuration.lcAutoRefreshEnabled else {
            setReminderState(.none)
            return .disabled
        }
        guard claimRun() else { return .alreadyRunning }
        defer { lock.withLock { running = false } }

        let current = now()
        let expirations = await expirationDatesProvider()
        guard !expirations.isEmpty else {
            // 空数组不等于全部新鲜（D9，见文件头）：不清除
            // 提醒态、不记尝试/成功，日志可判别，下次复查再判。
            logger.warning(
                "自动续签：过期日列表为空（数据库不可用或读取失败），"
                    + "本轮不按全部新鲜跳过，下次复查再判",
                category: .automation
            )
            return .skippedNoExpirationData
        }
        guard let roundKey = Self.triggerRoundKey(
            expirations: expirations,
            thresholdDays: remainingThresholdDays,
            asOf: current
        ) else {
            // 全部剩余 ≥ 设定天数：不执行、不记跳过记录；
            // 后续打开仍复查，剩余跨过阈值后照常触发。
            setReminderState(.none)
            logger.debug(
                "自动续签：全部应用剩余均不小于设定天数，不执行",
                category: .automation
            )
            return .skippedAllFresh
        }
        if configuration.lcAutoRefreshHandledExpiration == roundKey {
            setReminderState(.none)
            return .alreadyHandled
        }
        if isInFailureBackoff(asOf: current) {
            setReminderState(.none)
            return .backoff
        }
        if await refreshService.isRefreshing {
            logger.debug("自动续签：手动刷新在跑，让路", category: .automation)
            return .yieldedToManual
        }

        let environment = await toggler.environment()
        let mode = RefreshModeDecision.decide(environment)
        switch mode {
        case .directWiFi:
            // Wi-Fi 且有剩余 < 设定：直接后台执行。
            return await executeRenewal(confirmed: false, roundKey: roundKey)
        case .shortcutJumps:
            // 蜂窝转跳总开关关：不置黄色提醒、不弹确认——
            // 用户已关闭应用内蜂窝转跳，药丸确认后管线也
            // 只会按设置拦截；切回 Wi-Fi 复查照常执行。
            guard configuration.isCellularRefreshEnabled else {
                setReminderState(.none)
                logger.info(
                    "自动续签：蜂窝转跳刷新已关闭，不置提醒，等 Wi-Fi 复查",
                    category: .automation
                )
                return .skippedCellularJumpDisabled
            }
            // 蜂窝：不自动转跳、不整轮跳过，置黄色提醒等确认。
            let dismissed = configuration
                .lcAutoRefreshPromptDismissedForExpiration == roundKey
            lock.withLock { pendingRoundKey = roundKey }
            setReminderState(.cellularPending(promptDismissed: dismissed))
            logger.info(
                "自动续签：有应用剩余小于设定天数且蜂窝，药丸黄色提醒待确认"
                    + (dismissed ? "（本轮已取消过确认）" : ""),
                category: .automation
            )
            return .cellularReminderPending(promptDismissed: dismissed)
        case .workflowToggle:
            // 四步工作流进行中：快捷指令负责开关数据，不介入。
            setReminderState(.none)
            logger.info("自动续签：四步工作流进行中，不介入", category: .automation)
            return .skippedWorkflowActive
        case .unknownNetwork:
            // 环境不可知：不自动执行（可能真是蜂窝）、不置蜂窝
            // 黄色提醒（不冒充蜂窝）、不记尝试/退避——下次打开 /
            // 网络变化复查时重新探测再判。
            setReminderState(.none)
            logger.warning(
                "自动续签：网络环境不可知，本轮不执行，下次复查再判",
                category: .automation
            )
            return .skippedNetworkUnknown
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
        let roundKey = lock.withLock { pendingRoundKey }
        setReminderState(.none)
        if await refreshService.isRefreshing {
            // 让路不消费提醒：恢复黄色态，下次复查/点按再判。
            lock.withLock { pendingRoundKey = roundKey }
            setReminderState(pending)
            logger.debug("自动续签确认：手动刷新在跑，让路", category: .automation)
            return .yieldedToManual
        }
        // 提醒置位后用户关掉转跳总开关、且当前仍为蜂窝：
        // 不执行、不记失败退避（管线只会按设置拦截），
        // 提醒已消费，等 Wi-Fi 复查照常自动执行。已切回
        // Wi-Fi 时确认照常直刷，不受总开关影响。
        if !configuration.isCellularRefreshEnabled {
            let mode = RefreshModeDecision.decide(await toggler.environment())
            if mode == .shortcutJumps {
                logger.info(
                    "自动续签确认：蜂窝转跳刷新已关闭，本轮不执行",
                    category: .automation
                )
                return .skippedCellularJumpDisabled
            }
        }
        // 药丸确认即转跳授权：autoRefresh 管线凭一次性
        // 授权才可转跳；未确认自动续签翻蜂窝被隔离门拦截。
        toggler.armShortcutJumpAuthorization()
        return await executeRenewal(confirmed: true, roundKey: roundKey)
    }

    /// 用户取消蜂窝确认：本轮不反复弹窗（按轮次持久化，
    /// 重启也不再弹），药丸保留黄色；切回 Wi-Fi 复查时
    /// 自动执行或恢复正常。
    public func dismissCellularPrompt() {
        guard currentReminderState.isPending else { return }
        if let roundKey = lock.withLock({ pendingRoundKey }) {
            configuration.lcAutoRefreshPromptDismissedForExpiration = roundKey
        }
        setReminderState(.cellularPending(promptDismissed: true))
        logger.info("自动续签：用户取消蜂窝确认，本轮不再弹窗", category: .automation)
    }

    // MARK: - 判定（纯函数，可单测）

    /// 触发轮次标识：至少一个应用剩余严格小于阈值天数时，
    /// 返回触发应用中的最早到期日；全部剩余 ≥ 阈值（或无
    /// 应用）返回 nil。恰等于阈值不触发。过期日未知（nil）
    /// 按「需要续签」计——无法证明剩余 ≥ 阈值时宁可触发；
    /// 含未知过期日时轮次标识为当日零点（D9）：同日成功 /
    /// 取消去重，次日仍未知则新一轮再判，不再像旧
    /// distantPast 那样永久命中。已过期自然 < 阈值。
    public static func triggerRoundKey(
        expirations: [Date?],
        thresholdDays: Int,
        asOf current: Date,
        calendar: Calendar = .current
    ) -> Date? {
        let limit = current.addingTimeInterval(
            TimeInterval(thresholdDays * 24 * 60 * 60)
        )
        var earliest: Date?
        var hasUnknownExpiration = false
        for expiration in expirations {
            guard let expiration else {
                hasUnknownExpiration = true
                continue
            }
            if expiration < limit,
               earliest == nil || expiration < earliest! {
                earliest = expiration
            }
        }
        if hasUnknownExpiration {
            return calendar.startOfDay(for: current)
        }
        return earliest
    }

    /// 是否至少一个应用剩余严格小于阈值天数。
    public static func hasExpiringApp(
        expirations: [Date?],
        thresholdDays: Int,
        asOf current: Date
    ) -> Bool {
        triggerRoundKey(
            expirations: expirations,
            thresholdDays: thresholdDays,
            asOf: current
        ) != nil
    }

    /// 失败后 24 小时退避内（成功后不退避）。
    private func isInFailureBackoff(asOf current: Date) -> Bool {
        guard let lastAttempt = configuration.lcAutoRefreshLastAttempt,
              lastAttempt > (configuration.lcAutoRefreshLastSuccess ?? .distantPast)
        else { return false }
        return current.timeIntervalSince(lastAttempt) < Self.failureRetryInterval
    }

    /// 执行一轮续签并记成功/尝试时间。`confirmed` 为蜂窝
    /// 确认通道（出步进卡）；Wi-Fi 后台执行直调刷新服务。
    /// 成功后记本轮标识，同到期日不重复执行。
    private func executeRenewal(
        confirmed: Bool,
        roundKey: Date?
    ) async -> AutoRenewOutcome {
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
                if let roundKey {
                    configuration.lcAutoRefreshHandledExpiration = roundKey
                }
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
            if state == .none { pendingRoundKey = nil }
            return reminderStateHandler
        }
        if let handler {
            Task { @MainActor in handler(state) }
        }
    }
}

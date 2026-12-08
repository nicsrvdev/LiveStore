// AutoRenewService.swift — LiveStore Phase 5 Wave 4
//
// 打开应用时自动续签（base LCAutoRefresh 语义，统一架构内直接调
// 刷新管线，不复活客容器通道）：
// - 开关默认关；间隔 1–6 天（默认 6，非法值夹到 1…6，0 按默认）。
// - 冷启动与回到前台时检查；距上次成功满 N 天才跑（从未成功过
//   视为到期）。
// - 绝不跳 Shortcuts：当前模式会开关数据（跳转/工作流）时整轮
//   跳过（skippedNoJumps）——不跑管线、不发通知、不记尝试时间，
//   下次打开再试，并置浮动提示标记供 UI 渲染。srv 2026-12-08
//   决定蜂窝不做直刷后，非 Wi-Fi 一律是开关模式，自动续签在蜂窝
//   下恒整轮跳过，绝不直刷。
// - 只在成功后更新上次成功时间；失败记尝试时间，24 小时内不重试。
// - 手动刷新在跑时让路，不记任何时间。
// - 同一进程重复触发只跑一轮（回前台会反复响）。

import Foundation

/// 自动续签一轮的结论。
public enum AutoRenewOutcome: Sendable, Equatable {
    /// 开关关。
    case disabled
    /// 未到间隔（含失败 24 小时退避）。
    case notDue
    /// 本进程已跑过/正在跑。
    case alreadyRanThisProcess
    /// 手动刷新在跑，让路。
    case yieldedToManual
    /// 会走数据开关，整轮跳过（不记时间）。
    case skippedNoJumps
    /// 续签成功。
    case succeeded
    /// 续签失败（记尝试时间，24 小时退避）。
    case failed(String)
}

/// 自动续签服务。
public final class AutoRenewService: @unchecked Sendable {

    public static let minIntervalDays = 1
    public static let maxIntervalDays = 6
    public static let defaultIntervalDays = 6
    public static let failureRetryInterval: TimeInterval = 24 * 60 * 60

    private let configuration: Configuration
    private let refreshService: any RefreshService
    private let toggler: any CellularDataToggling
    private let now: @Sendable () -> Date
    private let logger: UnifiedLogger

    private let lock = NSLock()
    private var running = false
    private var ranThisProcess = false
    private var skippedHintPending = false

    public init(
        configuration: Configuration,
        refreshService: any RefreshService,
        toggler: any CellularDataToggling,
        now: @escaping @Sendable () -> Date = { Date() },
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.refreshService = refreshService
        self.toggler = toggler
        self.now = now
        self.logger = logger
    }

    /// 生效间隔天数（1…6；0 按默认 6）。
    public var intervalDays: Int {
        let raw = configuration.lcAutoRefreshIntervalDays
        guard raw != 0 else { return Self.defaultIntervalDays }
        return min(max(raw, Self.minIntervalDays), Self.maxIntervalDays)
    }

    /// 跳过浮动提示是否待展示（UI 渲染后调用 `consumeSkippedHint`）。
    public var hasSkippedHint: Bool {
        lock.withLock { skippedHintPending }
    }

    /// 消费跳过提示（点一下消失）。
    public func consumeSkippedHint() {
        lock.withLock { skippedHintPending = false }
    }

    /// 到间隔就跑一轮自动续签（冷启动/回前台调用）。
    @discardableResult
    public func checkAndRunIfDue() async -> AutoRenewOutcome {
        guard configuration.lcAutoRefreshEnabled else { return .disabled }
        let claimed = lock.withLock { () -> Bool in
            if running || ranThisProcess { return false }
            running = true
            return true
        }
        guard claimed else { return .alreadyRanThisProcess }
        defer { lock.withLock { running = false } }

        let current = now()
        let interval = TimeInterval(intervalDays * 24 * 60 * 60)
        if let lastSuccess = configuration.lcAutoRefreshLastSuccess,
           current.timeIntervalSince(lastSuccess) < interval {
            return .notDue
        }
        if let lastAttempt = configuration.lcAutoRefreshLastAttempt,
           lastAttempt > (configuration.lcAutoRefreshLastSuccess ?? .distantPast),
           current.timeIntervalSince(lastAttempt) < Self.failureRetryInterval {
            return .notDue
        }

        if await refreshService.isRefreshing {
            logger.debug("自动续签：手动刷新在跑，让路", category: .automation)
            return .yieldedToManual
        }

        let environment = await toggler.environment()
        let mode = RefreshModeDecision.decide(environment)
        if mode.requiresDataToggle {
            lock.withLock { skippedHintPending = true }
            logger.info("自动续签：当前模式需开关数据（\(mode.rawValue)），整轮跳过", category: .automation)
            return .skippedNoJumps
        }

        lock.withLock { ranThisProcess = true }
        do {
            let summary = try await refreshService.refreshAll(method: .autoRefresh)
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
}

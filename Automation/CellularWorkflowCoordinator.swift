// CellularWorkflowCoordinator.swift — LiveStore Phase 5 Wave 2
//
// 四步蜂窝续签工作流协调员：快捷指令当工头负责开关蜂窝数据，协调员
// 是应用侧账房——建会话、点火真刷新管线、把管线在开关点的期望登记
// 下来并挂起管线、等工头用「继续蜂窝续签」确认、把进展翻译成 Step
// 纸条。语义与 base 协调员逐条一致：
// - 会话落盘 App Group（CellularWorkflowSession.json）；进程被杀后
//   重启读回对账，未结束且本进程无管线在跑 = 孤儿，收尾 interrupted，
//   Step 恒 cellularEnabled=true 让指令走无条件开蜂窝兜底。
// - 开关请求序号防旧确认误放新请求；请求只能在被纸条宣布之后的
//   下一次 Continue 里确认，绝不在宣布它的同一次里确认。
// - Continue 短轮询（25 s）等新开关请求或管线结束；重复确认忽略；
//   未知/陈旧 continuation 返回 finished 拒绝纸条，不抛错。
// - 开关确认超时 180 s；超时/取消撤下挂起登记，不假装开关成功，
//   不回退打开 Shortcuts（锁屏打不开，只会藏起真原因）。
// - Silent 直刷时会话记 directRefresh 阶段，Step 不等开关请求。

import Foundation
import Network

/// 四步蜂窝续签工作流的一张 Step 纸条。
///
/// 与 base 同字段同标题：`continuation` 同时是会话标识；
/// `cellularEnabled` 表示快捷指令应把蜂窝数据设为开启（true）还是
/// 关闭（false）；`finished` 表示本次续签已结束；`state` 为
/// running / dataOffRequested / dataOnRequested / directRefresh /
/// succeeded / failed / interrupted；`sequence` 为已宣布的开关
/// 请求序号。
public struct CellularRenewalStep: Sendable, Equatable {
    /// 接续标识（同时是会话标识）。
    public var continuation: String
    /// 快捷指令应保持蜂窝数据开启（true）还是关闭（false）。
    public var cellularEnabled: Bool
    /// 本次续签是否已结束。
    public var finished: Bool
    /// 显式阶段名。
    public var state: String
    /// 任务标识。
    public var taskId: String
    /// 已宣布的开关请求序号。
    public var sequence: Int

    public init(
        continuation: String,
        cellularEnabled: Bool,
        finished: Bool,
        state: String,
        taskId: String,
        sequence: Int
    ) {
        self.continuation = continuation
        self.cellularEnabled = cellularEnabled
        self.finished = finished
        self.state = state
        self.taskId = taskId
        self.sequence = sequence
    }
}

/// 管线在开关点等待确认的结果。
public enum CellularWorkflowToggleOutcome: Sendable, Equatable {
    /// 指令侧已确认按期望设定完蜂窝，可以继续。
    case confirmed
    /// 等待超时；不回退打开 Shortcuts，调用方如实失败。
    case timedOut
    /// 等待期间任务被取消；不得假装开关成功。
    case cancelled
    /// 没有活动会话，调用方走原有逻辑。
    case noSession
}

/// 落盘的会话状态（简单类型，跨进程/跨版本可读）。
struct CellularWorkflowSessionState: Codable {
    var continuation: String
    var taskId: String = ""
    var stage: String = "running"
    var desiredCellularEnabled: Bool = true
    var awaitingConfirmation: Bool = false
    var requestSequence: Int = 0
    var confirmedSequence: Int = 0
    var announcedSequence: Int = 0
    var finished: Bool = false
    var resultSummary: String?
    var lastToggleVerification: String?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

/// 四步蜂窝续签工作流协调员。
public final class CellularWorkflowCoordinator: @unchecked Sendable {

    /// 开关确认等待上限（秒）。
    public let toggleConfirmationTimeout: TimeInterval
    /// Continue 单次短轮询上限（秒）。
    public let continuePollTimeout: TimeInterval

    private let sessionFileURL: URL?
    private let logger: UnifiedLogger
    private let lock = NSLock()
    private var session: CellularWorkflowSessionState?
    private var didLoadSession = false
    /// 本进程是否有 Begin 点火的管线在跑（不落盘）。
    private var pipelineRunningInThisProcess = false
    /// 真刷新管线入口（DI 接线；未接线时 Begin 明确失败收尾）。
    private var refreshHandler: (@Sendable () async throws -> RefreshAllResult)?

    /// - Parameters:
    ///   - sessionFileURL: 会话落盘位置；nil 时用 App Group 容器。
    ///     测试传临时文件。
    ///   - toggleConfirmationTimeout: 开关确认超时（默认 180 s）。
    ///   - continuePollTimeout: Continue 轮询超时（默认 25 s）。
    public init(
        sessionFileURL: URL? = nil,
        toggleConfirmationTimeout: TimeInterval = 180,
        continuePollTimeout: TimeInterval = 25,
        logger: UnifiedLogger = .shared
    ) {
        self.sessionFileURL = sessionFileURL ?? Self.defaultSessionFileURL()
        self.toggleConfirmationTimeout = toggleConfirmationTimeout
        self.continuePollTimeout = continuePollTimeout
        self.logger = logger
    }

    private static func defaultSessionFileURL() -> URL? {
        let directory = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return directory?.appendingPathComponent("CellularWorkflowSession.json")
    }

    /// 接线真刷新管线（refreshAll，method 由调用方定）。
    public func setRefreshHandler(
        _ handler: (@Sendable () async throws -> RefreshAllResult)?
    ) {
        lock.withLock { refreshHandler = handler }
    }

    /// 是否有未结束的会话。
    public var hasActiveSession: Bool {
        lock.withLock {
            guard let session = snapshotLocked() else { return false }
            return !session.finished
        }
    }

    // MARK: - Begin / Continue / Finish

    /// 开始：已有未结束会话时返回现有纸条不重复点火；孤儿会话先
    /// 收尾 interrupted 再建新会话；新会话点火真管线后立即返回。
    public func begin() -> CellularRenewalStep {
        let (step, continuationToStart): (CellularRenewalStep, String?) = lock.withLock {
            if let existing = snapshotLocked(), !existing.finished {
                if pipelineRunningInThisProcess {
                    logger.debug("蜂窝续签：已有会话 \(existing.continuation)，不重复点火", category: .automation)
                    return (makeStep(from: existing), nil)
                }
                var orphaned = existing
                orphaned.finished = true
                orphaned.awaitingConfirmation = false
                orphaned.desiredCellularEnabled = true
                orphaned.stage = "interrupted"
                orphaned.resultSummary = "会话已中断（应用进程退出）"
                orphaned.updatedAt = Date()
                session = orphaned
                persistLocked()
                logger.debug("蜂窝续签：孤儿会话 \(existing.continuation) 收尾 interrupted", category: .automation)
            }
            let continuation = UUID().uuidString
            let state = CellularWorkflowSessionState(
                continuation: continuation,
                taskId: UUID().uuidString
            )
            session = state
            persistLocked()
            logger.debug("蜂窝续签：会话已创建 \(continuation)，点火管线", category: .automation)
            return (makeStep(from: state), continuation)
        }
        if let continuationToStart {
            startPipeline(continuation: continuationToStart)
        }
        return step
    }

    /// 继续：先确认上一张纸条宣布的开关请求（若有），再短轮询等
    /// 新开关请求宣布或管线结束，返回新纸条。
    public func continueSession(continuation: String) async -> CellularRenewalStep {
        let confirmation: (exists: Bool, confirmedDesired: Bool?) = lock.withLock {
            guard var current = snapshotLocked(),
                  current.continuation == continuation,
                  !current.finished else {
                return (false, nil)
            }
            if current.awaitingConfirmation,
               current.requestSequence == current.announcedSequence,
               current.confirmedSequence < current.requestSequence {
                let desired = current.desiredCellularEnabled
                current.confirmedSequence = current.requestSequence
                current.awaitingConfirmation = false
                current.stage = "running"
                current.updatedAt = Date()
                session = current
                persistLocked()
                logger.debug(
                    "蜂窝续签：Continue 确认开关请求 #\(current.requestSequence)（期望开=\(desired)）",
                    category: .automation
                )
                return (true, desired)
            }
            return (true, nil)
        }
        guard confirmation.exists else {
            logger.debug("蜂窝续签：Continue 拒绝陈旧纸条 \(continuation)", category: .automation)
            return Self.staleFallbackStep(continuation: continuation)
        }
        if let desired = confirmation.confirmedDesired {
            let outcome = await verifyToggle(desired: desired)
            lock.withLock {
                if var current = snapshotLocked(),
                   current.continuation == continuation, !current.finished {
                    current.lastToggleVerification = outcome
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                }
            }
            logger.debug("蜂窝续签：开关核对 \(outcome)", category: .automation)
        }

        // 孤儿检查：会话未结束但本进程无管线 → interrupted 收尾。
        let orphanedStep: CellularRenewalStep? = lock.withLock {
            guard var current = snapshotLocked(),
                  current.continuation == continuation,
                  !current.finished,
                  !pipelineRunningInThisProcess else { return nil }
            current.finished = true
            current.awaitingConfirmation = false
            current.desiredCellularEnabled = true
            current.stage = "interrupted"
            current.resultSummary = "会话已中断（应用进程退出）"
            current.updatedAt = Date()
            session = current
            persistLocked()
            logger.debug("蜂窝续签：Continue 发现孤儿会话，收尾 interrupted", category: .automation)
            return makeStep(from: current)
        }
        if let orphanedStep { return orphanedStep }

        // 短轮询：等新开关请求出现（宣布它）或管线结束。
        let deadline = Date().addingTimeInterval(continuePollTimeout)
        while Date() < deadline {
            let current: CellularWorkflowSessionState? = lock.withLock {
                guard var state = snapshotLocked(), state.continuation == continuation else {
                    return nil
                }
                if !state.finished,
                   state.awaitingConfirmation,
                   state.requestSequence > state.announcedSequence {
                    state.announcedSequence = state.requestSequence
                    state.updatedAt = Date()
                    session = state
                    persistLocked()
                    logger.debug(
                        "蜂窝续签：Continue 宣布开关请求 #\(state.requestSequence)（期望开=\(state.desiredCellularEnabled)）",
                        category: .automation
                    )
                }
                return state
            }
            guard let current else {
                return Self.staleFallbackStep(continuation: continuation)
            }
            if current.finished {
                return makeStep(from: current)
            }
            if current.awaitingConfirmation,
               current.requestSequence <= current.announcedSequence {
                return makeStep(from: current)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        let current: CellularWorkflowSessionState? = lock.withLock { snapshotLocked() }
        guard let current, current.continuation == continuation else {
            return Self.staleFallbackStep(continuation: continuation)
        }
        return makeStep(from: current)
    }

    /// 结束：会话已结束 → 清存档返回 true；还在跑 → 不强杀返回
    /// false；未知会话 → false。
    @discardableResult
    public func finishSession(continuation: String) -> Bool {
        lock.withLock {
            guard let current = snapshotLocked(), current.continuation == continuation else {
                return false
            }
            guard current.finished else {
                logger.debug("蜂窝续签：Finish 时管线仍在跑，保留会话", category: .automation)
                return false
            }
            session = nil
            persistLocked()
            logger.debug("蜂窝续签：会话已清理 \(continuation)", category: .automation)
            return true
        }
    }

    // MARK: - 管线开关点

    /// Silent 直刷：管线到开关点时 Silent 开，不会有开关请求；
    /// 会话记 directRefresh，Step 不等开关。幂等。
    public func noteSilentDirectRefresh() {
        lock.withLock {
            guard var current = snapshotLocked(), !current.finished,
                  current.stage == "running" else { return }
            current.stage = "directRefresh"
            current.updatedAt = Date()
            session = current
            persistLocked()
            logger.debug("蜂窝续签：Silent 直刷，不请求开关数据", category: .automation)
        }
    }

    /// 管线在开关点调用：登记期望并挂起，直到 Continue 确认、
    /// 超时或取消。
    public func requestToggleAndWait(desired: Bool) async -> CellularWorkflowToggleOutcome {
        let request: (continuation: String, sequence: Int)? = lock.withLock {
            guard var current = snapshotLocked(), !current.finished else { return nil }
            current.desiredCellularEnabled = desired
            current.requestSequence += 1
            current.awaitingConfirmation = true
            current.stage = desired ? "dataOnRequested" : "dataOffRequested"
            current.updatedAt = Date()
            session = current
            persistLocked()
            return (current.continuation, current.requestSequence)
        }
        guard let request else { return .noSession }
        logger.debug(
            "蜂窝续签：开关请求 #\(request.sequence)（期望开=\(desired)），管线挂起等确认",
            category: .automation
        )

        let deadline = Date().addingTimeInterval(toggleConfirmationTimeout)
        while Date() < deadline {
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                withdrawRequest(request)
                logger.debug("蜂窝续签：开关等待 #\(request.sequence) 被取消", category: .automation)
                return .cancelled
            }
            let state: (confirmed: Bool, gone: Bool) = lock.withLock {
                guard let current = snapshotLocked(),
                      current.continuation == request.continuation else {
                    return (false, true)
                }
                // 会话被中断收尾（finished）不等于开关已确认：只有
                // confirmedSequence 推进才算确认，否则按会话消失处理，
                // 管线如实失败而不是误以为数据已开关。
                if current.finished {
                    return (current.confirmedSequence >= request.sequence,
                            current.confirmedSequence < request.sequence)
                }
                return (current.confirmedSequence >= request.sequence, false)
            }
            if state.confirmed {
                logger.debug("蜂窝续签：开关请求 #\(request.sequence) 已确认，管线继续", category: .automation)
                return .confirmed
            }
            if state.gone {
                logger.warning("蜂窝续签：开关请求 #\(request.sequence) 会话已结束，未确认", category: .automation)
                return .noSession
            }
        }
        withdrawRequest(request)
        logger.warning("蜂窝续签：开关请求 #\(request.sequence) 确认超时", category: .automation)
        return .timedOut
    }

    private func withdrawRequest(_ request: (continuation: String, sequence: Int)) {
        lock.withLock {
            if var current = snapshotLocked(),
               current.continuation == request.continuation,
               current.requestSequence == request.sequence {
                current.awaitingConfirmation = false
                current.stage = "running"
                current.updatedAt = Date()
                session = current
                persistLocked()
            }
        }
    }

    // MARK: - 管线点火与收尾

    private func startPipeline(continuation: String) {
        let handler = lock.withLock { refreshHandler }
        lock.withLock { pipelineRunningInThisProcess = true }
        Task.detached { [weak self] in
            guard let self else { return }
            guard let handler else {
                self.markFinished(
                    continuation: continuation,
                    summary: "续签启动失败：刷新服务尚未接线",
                    succeeded: false
                )
                return
            }
            do {
                let summary = try await handler()
                if summary.results.isEmpty {
                    self.markFinished(
                        continuation: continuation,
                        summary: "没有可刷新的应用",
                        succeeded: true
                    )
                } else {
                    self.markFinished(
                        continuation: continuation,
                        summary: "成功 \(summary.successCount) 个，失败 \(summary.failureCount) 个",
                        succeeded: summary.failureCount == 0
                    )
                }
            } catch {
                self.markFinished(
                    continuation: continuation,
                    summary: "续签启动失败：\(error.localizedDescription)",
                    succeeded: false
                )
            }
        }
    }

    private func markFinished(continuation: String, summary: String, succeeded: Bool) {
        lock.withLock {
            pipelineRunningInThisProcess = false
            guard var current = snapshotLocked(),
                  current.continuation == continuation else { return }
            current.finished = true
            current.awaitingConfirmation = false
            current.desiredCellularEnabled = true
            current.stage = succeeded ? "succeeded" : "failed"
            current.resultSummary = summary
            current.updatedAt = Date()
            session = current
            persistLocked()
            logger.info("蜂窝续签会话结束：\(summary)", category: .automation)
        }
    }

    // MARK: - 开关核对（只记日志，不阻塞管线）

    /// 确认后独立核对蜂窝接口是否真如期望。核对不一致只记录——
    /// 管线自己的回环探针会暴露真失败。
    private func verifyToggle(desired: Bool) async -> String {
        let monitor = NWPathMonitor()
        let path = await withCheckedContinuation { (continuation: CheckedContinuation<NWPath?, Never>) in
            let box = ResumeOnceBox()
            monitor.pathUpdateHandler = { path in
                if box.claim() {
                    continuation.resume(returning: path)
                }
            }
            monitor.start(queue: DispatchQueue(label: "livestore.workflow.verify"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if box.claim() {
                    continuation.resume(returning: nil)
                }
            }
        }
        monitor.cancel()
        guard let path else { return "unverified: no path snapshot" }
        let cellularAvailable = path.availableInterfaces.contains { $0.type == .cellular }
        if cellularAvailable == desired {
            return "verified"
        }
        return "mismatch: desired=\(desired) cellularAvailable=\(cellularAvailable)"
    }

    private final class ResumeOnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.withLock {
                if claimed { return false }
                claimed = true
                return true
            }
        }
    }

    // MARK: - 存档与纸条

    private func snapshotLocked() -> CellularWorkflowSessionState? {
        if !didLoadSession {
            didLoadSession = true
            if let sessionFileURL,
               let data = try? Data(contentsOf: sessionFileURL) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let saved = try? decoder.decode(CellularWorkflowSessionState.self, from: data) {
                    session = saved
                    logger.debug(
                        "蜂窝续签：读回落盘会话 \(saved.continuation)（finished=\(saved.finished)）",
                        category: .automation
                    )
                }
            }
        }
        return session
    }

    private func persistLocked() {
        guard let sessionFileURL else { return }
        guard let session else {
            try? FileManager.default.removeItem(at: sessionFileURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(session) {
            try? data.write(to: sessionFileURL, options: [.atomic])
        }
    }

    private func makeStep(from state: CellularWorkflowSessionState) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: state.continuation,
            cellularEnabled: state.desiredCellularEnabled,
            finished: state.finished,
            state: state.stage,
            taskId: state.taskId,
            sequence: state.announcedSequence
        )
    }

    private static func staleFallbackStep(continuation: String) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: continuation,
            cellularEnabled: true,
            finished: true,
            state: "interrupted",
            taskId: "",
            sequence: 0
        )
    }
}

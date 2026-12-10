// CellularWorkflowCoordinator.swift — LiveStore Phase 5 Wave 2
//
// 四步蜂窝续签工作流协调员：快捷指令当工头负责开关蜂窝数据，协调员
// 是应用侧账房——建会话、点火真刷新管线、把管线在开关点的期望登记
// 下来并挂起管线、等工头用「继续续签」确认、把进展翻译成 Step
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
// - srv 2026-12-08 决定蜂窝不做直刷后，Silent 直刷告知入口已移除；
//   会话只经开关请求推进（工作流本体不变）。

import Foundation
import Network

/// 四步蜂窝续签工作流的一张 Step 纸条。
///
/// 与 base 同字段同标题：`continuation` 同时是会话标识；
/// `cellularEnabled` 表示快捷指令应把蜂窝数据设为开启（true）还是
/// 关闭（false）；`finished` 表示本次续签已结束；`state` 为
/// running / dataOffRequested / dataOnRequested /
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
    /// 网络类型文案（Wi-Fi / 蜂窝 / 未知，随界面语言）。
    /// 统一续签入口按探测结论填；四步会话恒为蜂窝。
    public var networkType: String
    /// 已结束时的成功数（未结束为 0）。
    public var successCount: Int
    /// 已结束时的失败数（未结束为 0；整批失败如网络不可知 /
    /// 管线抛错 / 会话中断记 1，配合 errorMessage 判断）。
    public var failureCount: Int
    /// 已结束且有失败时的错误信息；成功 / 未结束为空串。
    /// 失败不抛错、只进实体，快捷指令循环不被打断，
    /// 结束后按本字段与失败数判断结果。
    public var errorMessage: String

    public init(
        continuation: String,
        cellularEnabled: Bool,
        finished: Bool,
        state: String,
        taskId: String,
        sequence: Int,
        networkType: String = NetworkEnvironmentKind.cellular.localizedName,
        successCount: Int = 0,
        failureCount: Int = 0,
        errorMessage: String = ""
    ) {
        self.continuation = continuation
        self.cellularEnabled = cellularEnabled
        self.finished = finished
        self.state = state
        self.taskId = taskId
        self.sequence = sequence
        self.networkType = networkType
        self.successCount = successCount
        self.failureCount = failureCount
        self.errorMessage = errorMessage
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
    var networkType: String = NetworkEnvironmentKind.cellular.localizedName
    var successCount: Int = 0
    var failureCount: Int = 0
    var errorMessage: String = ""
    var lastToggleVerification: String?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

extension CellularWorkflowSessionState {
    /// 容缺解码：旧版本落盘的会话没有统一续签新增字段，
    /// 缺键用默认值读回，不因升级把进行中会话整份丢弃。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        continuation = try container.decode(String.self, forKey: .continuation)
        taskId = try container.decodeIfPresent(String.self, forKey: .taskId) ?? ""
        stage = try container.decodeIfPresent(String.self, forKey: .stage) ?? "running"
        desiredCellularEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .desiredCellularEnabled) ?? true
        awaitingConfirmation = try container.decodeIfPresent(
            Bool.self, forKey: .awaitingConfirmation) ?? false
        requestSequence = try container.decodeIfPresent(
            Int.self, forKey: .requestSequence) ?? 0
        confirmedSequence = try container.decodeIfPresent(
            Int.self, forKey: .confirmedSequence) ?? 0
        announcedSequence = try container.decodeIfPresent(
            Int.self, forKey: .announcedSequence) ?? 0
        finished = try container.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        resultSummary = try container.decodeIfPresent(
            String.self, forKey: .resultSummary)
        networkType = try container.decodeIfPresent(
            String.self, forKey: .networkType)
            ?? NetworkEnvironmentKind.cellular.localizedName
        successCount = try container.decodeIfPresent(
            Int.self, forKey: .successCount) ?? 0
        failureCount = try container.decodeIfPresent(
            Int.self, forKey: .failureCount) ?? 0
        errorMessage = try container.decodeIfPresent(
            String.self, forKey: .errorMessage) ?? ""
        lastToggleVerification = try container.decodeIfPresent(
            String.self, forKey: .lastToggleVerification)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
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
                    // 二次触发返回同一会话的纸条（同一接续
                    // 标识）：其循环只会把数据设为纸条期望
                    // 值并 Continue 同一会话，不重复点火、
                    // 不干扰首批取描述文件。
                    logger.debug("蜂窝续签：已有会话 \(existing.continuation)，不重复点火，返回现有纸条（期望开=\(existing.desiredCellularEnabled)，序号=\(existing.announcedSequence)）", category: .automation)
                    return (makeStep(from: existing), nil)
                }
                var orphaned = existing
                orphaned.finished = true
                orphaned.awaitingConfirmation = false
                orphaned.desiredCellularEnabled = true
                orphaned.stage = "interrupted"
                orphaned.resultSummary = LocalizedText.string("automation.summary.sessionInterrupted")
                orphaned.failureCount = 1
                orphaned.errorMessage = orphaned.resultSummary ?? ""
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
            // 陈旧纸条不触碰当前会话状态，返回已结束 +
            // 期望开数据的兜底纸条：调用方循环退出且不
            // 开关数据，不干扰进行中的首批。记短前缀与
            // 当前会话对照，判别纸条来源（旧变量残留等）。
            let currentDescription: String = lock.withLock {
                guard let current = snapshotLocked() else {
                    return "no current session"
                }
                return "current \(current.continuation.prefix(8)) finished=\(current.finished)"
            }
            logger.debug("蜂窝续签：Continue 拒绝陈旧纸条 \(continuation.prefix(8))…（\(currentDescription)）", category: .automation)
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
            current.resultSummary = LocalizedText.string("automation.summary.sessionInterrupted")
            current.failureCount = 1
            current.errorMessage = current.resultSummary ?? ""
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
                let message = LocalizedText.string("automation.summary.renewalStartFailedRefreshNotWired")
                self.markFinished(
                    continuation: continuation,
                    summary: message,
                    succeeded: false,
                    failureCount: 1,
                    errorMessage: message
                )
                return
            }
            let pipelineStarted = Date()
            do {
                let summary = try await handler()
                // 管线总耗时入日志：与管线内逐阶段日志对齐，
                // 判别时间花在取描述文件、等开关确认还是注入；
                // 单应用有记录、另一应用无记录时先看此处是否
                // 有结束行（无结束行 = 管线未跑完 / 进程被杀）。
                self.logger.info(
                    "蜂窝续签管线结束：\(summary.successCount) 成功 \(summary.failureCount) 失败，总耗时 \(String(format: "%.2fs", Date().timeIntervalSince(pipelineStarted)))",
                    category: .automation
                )
                if summary.results.isEmpty {
                    self.markFinished(
                        continuation: continuation,
                        summary: LocalizedText.string("automation.summary.noAppsToRefresh"),
                        succeeded: true
                    )
                } else {
                    // 失败只进实体不抛错：最后一张纸条带成功 /
                    // 失败数与首个失败原因，快捷指令循环正常
                    // 结束后再判断，不被抛错打断。
                    let firstFailure = summary.results
                        .first(where: { !$0.isSuccess })?.errorDescription
                    self.markFinished(
                        continuation: continuation,
                        summary: LocalizedText.string("automation.summary.successFailureCounts", summary.successCount, summary.failureCount),
                        succeeded: summary.failureCount == 0,
                        successCount: summary.successCount,
                        failureCount: summary.failureCount,
                        errorMessage: summary.failureCount == 0
                            ? ""
                            : LocalizedText.string(
                                "intent.error.renewalIncomplete",
                                summary.successCount,
                                summary.failureCount,
                                firstFailure
                                    ?? LocalizedText.string("refresh.error.failed")
                            )
                    )
                }
            } catch {
                let message = LocalizedText.string("automation.summary.renewalStartFailed", error.localizedDescription)
                self.markFinished(
                    continuation: continuation,
                    summary: message,
                    succeeded: false,
                    failureCount: 1,
                    errorMessage: message
                )
            }
        }
    }

    private func markFinished(
        continuation: String,
        summary: String,
        succeeded: Bool,
        successCount: Int = 0,
        failureCount: Int = 0,
        errorMessage: String = ""
    ) {
        lock.withLock {
            pipelineRunningInThisProcess = false
            guard var current = snapshotLocked(),
                  current.continuation == continuation else { return }
            current.finished = true
            current.awaitingConfirmation = false
            current.desiredCellularEnabled = true
            current.stage = succeeded ? "succeeded" : "failed"
            current.resultSummary = summary
            current.successCount = successCount
            current.failureCount = failureCount
            current.errorMessage = errorMessage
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
            sequence: state.announcedSequence,
            networkType: state.networkType,
            successCount: state.successCount,
            failureCount: state.failureCount,
            errorMessage: state.errorMessage
        )
    }

    private static func staleFallbackStep(continuation: String) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: continuation,
            cellularEnabled: true,
            finished: true,
            state: "interrupted",
            taskId: "",
            sequence: 0,
            networkType: NetworkEnvironmentKind.unknown.localizedName,
            failureCount: 1,
            errorMessage: LocalizedText.string(
                "automation.summary.sessionInterrupted")
        )
    }
}

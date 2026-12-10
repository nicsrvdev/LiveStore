// CellularWorkflowCoordinator.swift — LiveStore Phase 5 Wave 2
//
// 四步蜂窝续签工作流协调员：快捷指令当工头负责开关蜂窝数据，协调员
// 是应用侧账房——建会话、点火真刷新管线、把管线在开关点的期望登记
// 下来并挂起管线、等工头用「继续续签」确认、把进展翻译成 Step
// 纸条。语义与 base 协调员逐条一致：
// - 会话落盘 App Group（CellularWorkflowSession.json）；进程被杀后
//   重启读回对账，未结束且本进程无管线在跑 = 孤儿，收尾 interrupted；
//   已宣布关数据时先给一轮开数据恢复纸条再给终局（D-3），终局
//   Step 恒 cellularEnabled=true。已结束会话重复 Continue 返回
//   保留的真实终局计数（D-5）；Finish 对运行中会话取消管线、
//   数据关着时保留会话走恢复轮（D-8）。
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
    /// 会话目的："cellular" = 四步工作流（管线在开关点挂起等
    /// Continue 确认开关数据）；"segmented" = Wi-Fi / unknown
    /// 分段会话（2026-12-10 Wi-Fi intent 超时修复）：整批在
    /// 后台管线跑，intent 只点火即返回未结束纸条、Continue
    /// 轮询终局，避免 perform() 同步等整批撞系统时限被包装
    /// 成「未知错误」。分段会话不算工作流会话——管线模式
    /// 判定不因它翻 workflowToggle，Wi-Fi 直刷 / unknown
    /// 整批拦截 / 复探翻蜂窝诚实拦截语义全部不变。
    var purpose: String = "cellular"
    var successCount: Int = 0
    var failureCount: Int = 0
    var errorMessage: String = ""
    var lastToggleVerification: String?
    /// 最近一张已交付纸条宣布的期望（begin 纸条恒 true；
    /// Continue 宣布开关请求时更新）。终局交付时若为 false，
    /// 数据正关着，必须先给一轮开数据纸条再给终局（D-3）。
    var announcedDesiredCellularEnabled: Bool = true
    /// 开数据恢复轮纸条是否已交付（落盘防重复，D-3）。
    var restoreRoundDelivered: Bool = false
    /// Finish 已请求取消（D-8）：管线迟到收尾不得覆盖
    /// Finish 写下的 interrupted 终局。
    var finishRequested: Bool = false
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
        purpose = try container.decodeIfPresent(
            String.self, forKey: .purpose) ?? "cellular"
        successCount = try container.decodeIfPresent(
            Int.self, forKey: .successCount) ?? 0
        failureCount = try container.decodeIfPresent(
            Int.self, forKey: .failureCount) ?? 0
        errorMessage = try container.decodeIfPresent(
            String.self, forKey: .errorMessage) ?? ""
        lastToggleVerification = try container.decodeIfPresent(
            String.self, forKey: .lastToggleVerification)
        announcedDesiredCellularEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .announcedDesiredCellularEnabled) ?? true
        restoreRoundDelivered = try container.decodeIfPresent(
            Bool.self, forKey: .restoreRoundDelivered) ?? false
        finishRequested = try container.decodeIfPresent(
            Bool.self, forKey: .finishRequested) ?? false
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
    /// 会话总时限（秒，srv 2026-12-10 19:23 蜂窝空转修复）：
    /// 管线在首个开关请求前（取描述文件 / 排队等无界阶段）
    /// 挂住时，旧实现无任何总时限——Continue 每轮短轮询后
    /// 返回同一张 running 纸条，快捷指令 20 轮耗尽仍未
    /// 终局，历史 / 通知（都在管线完成回调里）迟迟不发生，
    /// 且未终局会话毒化进程：后续 begin 返回同一会话不
    /// 重新点火。超时即取消管线并终局 interrupted（失败
    /// 记 1），终局纸条必在 20 轮循环内交付（默认 360 s
    /// ≈ 第 15 轮，含恢复轮仍 <20）；已宣布关数据时仍先走 D-3 开数据
    /// 恢复轮，不把数据留在关闭状态。
    public let sessionTimeout: TimeInterval

    private let sessionFileURL: URL?
    private let logger: UnifiedLogger
    private let lock = NSLock()
    private var session: CellularWorkflowSessionState?
    private var didLoadSession = false
    /// 本进程是否有 Begin 点火的管线在跑（不落盘）。
    /// begin 在锁内与会话创建原子置位（D-6），消除
    /// 「会话已建、标志未置」时 Continue 误判孤儿的窗口。
    private var pipelineRunningInThisProcess = false
    /// 本进程管线所属会话标识：markFinished / Finish 清
    /// 标志前核对，不清新会话的标志（D-6）。
    private var pipelineContinuation: String?
    /// 本进程管线任务句柄（Finish 取消用，D-8）。
    private var pipelineTask: Task<Void, Never>?
    /// 真刷新管线入口（DI 接线；未接线时 Begin 明确失败收尾）。
    private var refreshHandler: (@Sendable () async throws -> RefreshAllResult)?

    /// - Parameters:
    ///   - sessionFileURL: 会话落盘位置；nil 时用 App Group 容器。
    ///     测试传临时文件。
    ///   - toggleConfirmationTimeout: 开关确认超时（默认 180 s）。
    ///   - continuePollTimeout: Continue 轮询超时（默认 25 s）。
    ///   - sessionTimeout: 会话总时限（默认 360 s，见属性注释）。
    public init(
        sessionFileURL: URL? = nil,
        toggleConfirmationTimeout: TimeInterval = 180,
        continuePollTimeout: TimeInterval = 25,
        sessionTimeout: TimeInterval = 360,
        logger: UnifiedLogger = .shared
    ) {
        self.sessionFileURL = sessionFileURL ?? Self.defaultSessionFileURL()
        self.toggleConfirmationTimeout = toggleConfirmationTimeout
        self.continuePollTimeout = continuePollTimeout
        self.sessionTimeout = sessionTimeout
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

    /// 是否有未结束的会话（四步工作流或 Wi-Fi 分段均算）。
    public var hasActiveSession: Bool {
        lock.withLock {
            guard let session = snapshotLocked() else { return false }
            return !session.finished
        }
    }

    /// 是否有未结束的四步工作流会话（管线模式判定用）：
    /// Wi-Fi / unknown 分段会话不算，否则分段管线会被误判
    /// workflowToggle 去请求开关数据。分段会话只承载
    /// 「点火即返回 + Continue 轮询终局」，不开关数据。
    public var hasActiveWorkflowSession: Bool {
        lock.withLock {
            guard let session = snapshotLocked() else { return false }
            return !session.finished && session.purpose == "cellular"
        }
    }

    /// 按接续标识读当前会话纸条（App Intents 实体查询用，
    /// 对齐一体版 fork step(forContinuation:)）：快捷指令
    /// 把 Step 存进变量后按实体 id 回查属性时，查询必须
    /// 能读回活会话，旧实现恒返回空集会让纸条属性无从
    /// 解析（循环条件 / 接续标识读不到，指令 2 秒空转
    /// 结束且无记录）。标识不匹配返回 nil，不冒充。
    public func step(forContinuation continuation: String) -> CellularRenewalStep? {
        lock.withLock {
            guard let current = snapshotLocked(),
                  current.continuation == continuation else { return nil }
            return makeStep(from: current)
        }
    }

    // MARK: - Begin / Continue / Finish

    /// 开始四步蜂窝续签：已有未结束会话时返回现有纸条不重复
    /// 点火；孤儿会话先收尾 interrupted 再建新会话；新会话
    /// 点火真管线后立即返回。
    public func begin() -> CellularRenewalStep {
        beginSession(purpose: "cellular", networkKind: .cellular, handler: nil)
    }

    /// 开始 Wi-Fi / unknown 分段续签（2026-12-10 Wi-Fi intent
    /// 超时修复）：与四步共用同一会话 / 纸条 / Continue 轮询
    /// 机制，区别只在目的标记与管线入口（handler 由统一
    /// 入口注入 intentWiFi 管线）。首张纸条未结束 +
    /// cellularEnabled=true：srv 现有快捷指令内层「开启蜂窝
    /// 是是→打开蜂窝数据，否则→关闭」只会打开数据（Wi-Fi
    /// 下无害），绝不误关；随后 Continue 短轮询等终局，
    /// 终局纸条带成功 / 失败数。整批耗时（逐应用现拉
    /// Anisette + 门户请求 + 注入）不再压在单次 perform()
    /// 的系统时限内。
    public func beginSegmented(
        networkKind: NetworkEnvironmentKind,
        handler: @escaping @Sendable () async throws -> RefreshAllResult
    ) -> CellularRenewalStep {
        beginSession(purpose: "segmented", networkKind: networkKind, handler: handler)
    }

    private func beginSession(
        purpose: String,
        networkKind: NetworkEnvironmentKind,
        handler: (@Sendable () async throws -> RefreshAllResult)?
    ) -> CellularRenewalStep {
        let (step, continuationToStart, expiredTaskToCancel): (
            CellularRenewalStep, String?, Task<Void, Never>?
        ) = lock.withLock {
            // unknown 单轮去重（srv 2026-12-10 18:14 两轮
            // unknown 历史 ×4 条）：10 秒内重复触发且网络
            // 仍不可知时返回上一轮终局纸条，不再起新批次
            // 重复写历史 / 发通知；网络恢复 Wi-Fi / 蜂窝
            // 时照常新起。窗口只兜自动化 + 手动近同时双
            // 触发：旧 60 秒窗会把 srv 手动复测的一轮整轮
            // 静默吞掉（2 秒完成、无通知、无记录，2026-12-11
            // 蜂窝快捷指令证据同型），复测间隔通常 >10 秒
            // 应如实新起一轮写历史 + 发通知。进行中会话的
            // 二次触发本就返回现有纸条不重复点火（下方）。
            if purpose == "segmented", networkKind == .unknown,
               let existing = snapshotLocked(), existing.finished,
               existing.purpose == "segmented",
               existing.networkType
                   == NetworkEnvironmentKind.unknown.localizedName,
               Date().timeIntervalSince(existing.updatedAt) < 10 {
                logger.info(
                    "统一续签 unknown 去重：10 秒内重复触发，返回上一轮终局纸条，不重复写历史（本轮无新记录 / 通知属去重，非管线未跑）",
                    category: .automation
                )
                return (makeStep(from: existing), nil, nil)
            }
            var expiredTask: Task<Void, Never>?
            if let existing = snapshotLocked(), !existing.finished {
                var existingState = existing
                let expiry = expireIfTimedOutLocked(&existingState)
                if expiry.expired {
                    // 超时毒化会话（srv 2026-12-10 19:23
                    // 空转后尾部 Finish 传错参未清理）：终局
                    // 取消旧管线后照常建新会话重新点火，不再
                    // 返回同一张 running 纸条让新一轮继续
                    // 空转。新会话首张纸条 cellularEnabled
                    // =true，循环首轮先打开数据，旧会话若
                    // 已宣布关数据也不会把数据留在关闭。
                    expiredTask = expiry.taskToCancel
                } else if pipelineRunningInThisProcess {
                    // 二次触发返回同一会话的纸条（同一接续
                    // 标识）：其循环只会把数据设为纸条期望
                    // 值并 Continue 同一会话，不重复点火、
                    // 不干扰首批取描述文件。日志带会话年龄 /
                    // 阶段 / 序号，判别是正常进行中还是已
                    // 挂住（年龄逼近总时限即后者）。
                    logger.info("续签 begin：已有未结束会话 \(existing.continuation.prefix(8))…（目的 \(existing.purpose)，阶段 \(existing.stage)，年龄 \(String(format: "%.0fs", Date().timeIntervalSince(existing.createdAt)))，期望开=\(existing.desiredCellularEnabled)，请求序号=\(existing.requestSequence)，已宣布=\(existing.announcedSequence)，已确认=\(existing.confirmedSequence)，待确认=\(existing.awaitingConfirmation)），不重复点火，返回现有纸条", category: .automation)
                    var announced = existing
                    announced.announcedDesiredCellularEnabled =
                        existing.desiredCellularEnabled
                    session = announced
                    persistLocked()
                    return (makeStep(from: announced), nil, nil)
                } else {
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
            }
            let continuation = UUID().uuidString
            var state = CellularWorkflowSessionState(
                continuation: continuation,
                taskId: UUID().uuidString
            )
            state.purpose = purpose
            state.networkType = networkKind.localizedName
            session = state
            // D-6：标志与会话创建在同一把锁内原子置位，
            // begin 返回后立刻 Continue 也不会误判孤儿。
            pipelineRunningInThisProcess = true
            pipelineContinuation = continuation
            pipelineTask = nil
            persistLocked()
            logger.info("续签会话已创建 \(continuation.prefix(8))…（目的 \(purpose)，网络 \(networkKind.rawValue)），点火管线后立即返回未结束纸条", category: .automation)
            return (makeStep(from: state), continuation, expiredTask)
        }
        // 先取消超时旧管线再点火新管线：旧批次占着刷新单飞
        // 队列时，取消才能让新批次真正开始而不是排队空转。
        expiredTaskToCancel?.cancel()
        if let continuationToStart {
            startPipeline(continuation: continuationToStart, handlerOverride: handler)
        }
        return step
    }

    /// 会话总时限看门狗（须持锁）：未终局且年龄超限时终局
    /// interrupted（失败记 1、期望回到开数据），清管线标志，
    /// 返回待取消的管线任务（锁外取消）。未超时返回
    /// expired=false。终局交付仍走 deliverTerminalLocked，
    /// 已宣布关数据时先给 D-3 开数据恢复轮。
    private func expireIfTimedOutLocked(
        _ state: inout CellularWorkflowSessionState
    ) -> (expired: Bool, taskToCancel: Task<Void, Never>?) {
        guard !state.finished,
              Date().timeIntervalSince(state.createdAt) > sessionTimeout
        else { return (false, nil) }
        let age = Date().timeIntervalSince(state.createdAt)
        logger.warning(
            "续签会话超时终局 \(state.continuation.prefix(8))…（目的 \(state.purpose)，阶段 \(state.stage)，年龄 \(String(format: "%.0fs", age))，时限 \(String(format: "%.0fs", sessionTimeout))，请求序号=\(state.requestSequence)，已宣布=\(state.announcedSequence)，已确认=\(state.confirmedSequence)，待确认=\(state.awaitingConfirmation)，已宣布期望开=\(state.announcedDesiredCellularEnabled)）：取消管线，终局 interrupted，不再让快捷指令循环空转",
            category: .automation
        )
        state.finished = true
        state.finishRequested = true
        state.awaitingConfirmation = false
        state.desiredCellularEnabled = true
        state.stage = "interrupted"
        let message = LocalizedText.string(
            "settings.anisette.latency.timeout")
            + " (\(Int(sessionTimeout))s)"
        state.resultSummary = message
        state.failureCount = 1
        state.errorMessage = message
        state.updatedAt = Date()
        let task = pipelineContinuation == state.continuation
            ? pipelineTask : nil
        clearPipelineLocked(continuation: state.continuation)
        session = state
        persistLocked()
        return (true, task)
    }

    /// 继续：先确认上一张纸条宣布的开关请求（若有），再短轮询等
    /// 新开关请求宣布或管线结束，返回新纸条。每轮入口 / 出口
    /// 各记一条判别日志（srv 2026-12-10 19:24 蜂窝失败）：
    /// 入口会话阶段 / 年龄 / 请求·宣布·确认序号 / 待确认，
    /// 出口纸条已结束 / 开启蜂窝 / 阶段 / 序号 / 成功失败数。
    /// 据此区分管线挂在取描述文件（running、序号 0）、开关
    /// 确认未被消费（待确认且宣布=请求多轮不变）、关数据
    /// 核实未通过（确认后很快终局失败）三类空转。
    public func continueSession(continuation: String) async -> CellularRenewalStep {
        let entry: String = lock.withLock {
            guard let current = snapshotLocked() else {
                return "no session archive"
            }
            guard current.continuation == continuation else {
                return "continuation mismatch (current \(current.continuation.prefix(8)) stage=\(current.stage) finished=\(current.finished))"
            }
            return "purpose=\(current.purpose) stage=\(current.stage) age=\(String(format: "%.0fs", Date().timeIntervalSince(current.createdAt))) desiredOn=\(current.desiredCellularEnabled) requestSeq=\(current.requestSequence) announcedSeq=\(current.announcedSequence) confirmedSeq=\(current.confirmedSequence) awaiting=\(current.awaitingConfirmation) finished=\(current.finished) pipelineInProcess=\(pipelineRunningInThisProcess)"
        }
        logger.info(
            "继续续签 Continue 入口 \(continuation.prefix(8))…：\(entry)",
            category: .automation
        )
        let started = Date()
        let step = await performContinueSession(continuation: continuation)
        logger.info(
            "继续续签 Continue 出口 \(continuation.prefix(8))…：耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))，已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，阶段=\(step.state)，序号=\(step.sequence)，网络=\(step.networkType)，成功=\(step.successCount)，失败=\(step.failureCount)\(step.errorMessage.isEmpty ? "" : "，错误=\(step.errorMessage)")",
            category: .automation
        )
        return step
    }

    private func performContinueSession(
        continuation: String
    ) async -> CellularRenewalStep {
        let confirmation: (
            exists: Bool, confirmedDesired: Bool?,
            terminalStep: CellularRenewalStep?,
            expiredTaskToCancel: Task<Void, Never>?
        ) = lock.withLock {
            guard var current = snapshotLocked(),
                  current.continuation == continuation else {
                return (false, nil, nil, nil)
            }
            // 总时限看门狗先于开关确认：超时会话不再消费
            // 确认推进管线，直接终局（已宣布关数据时
            // deliverTerminalLocked 先给开数据恢复轮）。
            let expiry = expireIfTimedOutLocked(&current)
            if expiry.expired {
                return (
                    true, nil, deliverTerminalLocked(&current),
                    expiry.taskToCancel
                )
            }
            if current.finished {
                // D-5：已正常结束的会话重复 Continue 返回保留
                // 的真实终局（原成功 / 失败计数与错误信息），
                // 不再报陈旧 interrupted 覆盖成功计数。
                return (true, nil, deliverTerminalLocked(&current), nil)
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
                logger.info(
                    "蜂窝续签：Continue 确认开关请求 #\(current.requestSequence)（期望开=\(desired)，会话年龄 \(String(format: "%.0fs", Date().timeIntervalSince(current.createdAt)))），确认以 Continue 为准，管线开关等待解除、继续执行",
                    category: .automation
                )
                return (true, desired, nil, nil)
            }
            return (true, nil, nil, nil)
        }
        confirmation.expiredTaskToCancel?.cancel()
        if let terminalStep = confirmation.terminalStep {
            return terminalStep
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
            // 核对只记日志、不阻塞管线（确认已在上方消费、
            // 管线已解除挂起）：旧实现在 Continue 内 await
            // 核对（等首个 path 更新，上限 2 秒）才进入短
            // 轮询宣布下一请求 / 终局，快捷指令每轮白等、
            // Wi-Fi 分段终局纸条也被拖慢（srv 2026-12-11
            // 快捷指令完成但 App 卡几秒才通知）。改后台
            // 核对，判据与落盘字段不变，结果回来再记日志。
            Task.detached { [weak self] in
                guard let self else { return }
                let outcome = await self.verifyToggle(desired: desired)
                self.lock.withLock {
                    if var current = self.snapshotLocked(),
                       current.continuation == continuation,
                       !current.finished {
                        current.lastToggleVerification = outcome
                        current.updatedAt = Date()
                        self.session = current
                        self.persistLocked()
                    }
                }
                self.logger.info(
                    "蜂窝续签：开关核对（期望开=\(desired)）\(outcome)",
                    category: .automation
                )
            }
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
            // D-3：已宣布关数据（或开数据请求未宣布）时先给
            // 一轮开数据恢复纸条，下一轮 Continue 再给终局，
            // 不让循环带着关着的数据退出。
            return deliverTerminalLocked(&current)
        }
        if let orphanedStep { return orphanedStep }

        // 短轮询：等新开关请求出现（宣布它）或管线结束。
        // 轮询中同样查总时限：管线挂住跨过时限时本轮
        // Continue 内即终局交付，不等下一轮才发现。
        let deadline = Date().addingTimeInterval(continuePollTimeout)
        while Date() < deadline {
            var expiredTask: Task<Void, Never>?
            let current: CellularWorkflowSessionState? = lock.withLock {
                guard var state = snapshotLocked(), state.continuation == continuation else {
                    return nil
                }
                let expiry = expireIfTimedOutLocked(&state)
                if expiry.expired {
                    expiredTask = expiry.taskToCancel
                    return state
                }
                if !state.finished,
                   state.awaitingConfirmation,
                   state.requestSequence > state.announcedSequence {
                    state.announcedSequence = state.requestSequence
                    state.announcedDesiredCellularEnabled =
                        state.desiredCellularEnabled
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
            expiredTask?.cancel()
            guard let current else {
                return Self.staleFallbackStep(continuation: continuation)
            }
            if current.finished {
                var finishedState = current
                return lock.withLock {
                    deliverTerminalLocked(&finishedState)
                }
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
        if current.finished {
            var finishedState = current
            return lock.withLock { deliverTerminalLocked(&finishedState) }
        }
        return makeStep(from: current)
    }

    /// 交付终局纸条（须持锁）。D-3：最近已宣布期望为关
    /// 数据且恢复轮未交付时，先返回一轮未结束 +
    /// cellularEnabled=true 让循环把数据打开（落盘标志
    /// 防重复），下一轮 Continue 再返回真实终局；desired
    /// =true 但开数据请求未宣布（上一张纸条仍是关）同理，
    /// 因 announcedDesired 仍为 false 一并覆盖。终局纸条
    /// cellularEnabled 恒 true，与全系统终局语义一致。
    private func deliverTerminalLocked(
        _ state: inout CellularWorkflowSessionState
    ) -> CellularRenewalStep {
        if let current = session,
           current.continuation == state.continuation, current.finished {
            state = current
        }
        if !state.announcedDesiredCellularEnabled,
           !state.restoreRoundDelivered {
            state.restoreRoundDelivered = true
            state.updatedAt = Date()
            session = state
            persistLocked()
            logger.debug(
                "蜂窝续签：终局前先交付开数据恢复轮纸条",
                category: .automation
            )
            var step = makeStep(from: state)
            step.finished = false
            step.cellularEnabled = true
            step.state = "dataOnRequested"
            step.successCount = 0
            step.failureCount = 0
            step.errorMessage = ""
            return step
        }
        var step = makeStep(from: state)
        step.cellularEnabled = true
        return step
    }

    /// 结束（D-8）：已结束且无待交付恢复轮 → 清存档返回
    /// true；恢复轮待交付（数据还关着）→ 返回 false 保留
    /// 会话，循环须 Continue 拿到开数据纸条后再 Finish，
    /// 不把数据悬置在关。运行中 → 请求取消管线并写下
    /// interrupted 终局（期望回到开）：数据本就开着时清
    /// 存档返回 true；已宣布关数据时保留会话返回 false，
    /// 走恢复轮路径。未知会话 → false。
    /// 参数是否疑似传错成「已结束」布尔（srv 2026-12-10
    /// 真机：结束续签的接续标识参数误绑步骤的已结束，
    /// 传入「否」）。只用于日志判别与容错路径说明。
    static func looksLikeFinishedBoolean(_ value: String) -> Bool {
        ["\u{662F}", "\u{5426}", "true", "false", "True", "False", "1", "0"]  // 是 / 否
            .contains(value.trimmingCharacters(in: .whitespaces))
    }

    @discardableResult
    public func finishSession(continuation: String) -> Bool {
        // Finish 入参判别日志：只记短前缀 / 长度 / 是否疑似
        // 布尔传错，不记完整接续标识。通知由管线完成回调在
        // 终局纸条交付前已发出，Finish 只做会话清理，
        // 传错参不得吞通知、不得误取消已完成批次。
        logger.info(
            "结束续签 Finish 入参：前缀 \(continuation.prefix(8))，长度 \(continuation.count)，疑似已结束布尔传错=\(Self.looksLikeFinishedBoolean(continuation))",
            category: .automation
        )
        let (result, taskToCancel): (Bool, Task<Void, Never>?) =
            lock.withLock {
                guard var current = snapshotLocked() else {
                    // 无会话：重复 Finish（已清理）或从未开始，
                    // 幂等返回 true，不报错、不影响已发通知。
                    logger.info(
                        "结束续签：无会话存档，重复 Finish 幂等返回 true",
                        category: .automation
                    )
                    return (true, nil)
                }
                guard current.continuation == continuation else {
                    if current.finished,
                       current.announcedDesiredCellularEnabled
                           || current.restoreRoundDelivered {
                        // 参数传错但批次已终局且无待交付恢复轮：
                        // 容错清理该会话返回 true。终局计数 /
                        // 通知已在管线完成时定局，清理不回滚。
                        session = nil
                        persistLocked()
                        logger.warning(
                            "结束续签：接续标识不匹配（疑似传错参），会话已终局，容错清理并返回 true（成功 \(current.successCount)，失败 \(current.failureCount)）",
                            category: .automation
                        )
                        return (true, nil)
                    }
                    // 会话运行中（或恢复轮待交付）而参数不匹配：
                    // 绝不误取消进行中的批次，返回 false，
                    // 循环应继续 Continue 拿终局纸条。
                    logger.warning(
                        "结束续签：接续标识不匹配且会话未终局（finished=\(current.finished)），不取消批次，返回 false",
                        category: .automation
                    )
                    return (false, nil)
                }
                if current.finished {
                    if !current.announcedDesiredCellularEnabled,
                       !current.restoreRoundDelivered {
                        logger.debug(
                            "蜂窝续签：Finish 时开数据恢复轮待交付，保留会话等 Continue",
                            category: .automation
                        )
                        return (false, nil)
                    }
                    session = nil
                    persistLocked()
                    logger.debug("蜂窝续签：会话已清理 \(continuation)", category: .automation)
                    return (true, nil)
                }
                // 运行中：取消管线，不再悬置等开关确认超时。
                current.finishRequested = true
                current.finished = true
                current.awaitingConfirmation = false
                current.desiredCellularEnabled = true
                current.stage = "interrupted"
                current.resultSummary = LocalizedText.string(
                    "automation.summary.sessionInterrupted")
                current.failureCount = 1
                current.errorMessage = current.resultSummary ?? ""
                current.updatedAt = Date()
                let task = pipelineContinuation == continuation
                    ? pipelineTask : nil
                clearPipelineLocked(continuation: continuation)
                if current.announcedDesiredCellularEnabled {
                    session = nil
                    persistLocked()
                    logger.debug(
                        "蜂窝续签：Finish 取消运行中管线并清理会话",
                        category: .automation
                    )
                    return (true, task)
                }
                session = current
                persistLocked()
                logger.debug(
                    "蜂窝续签：Finish 取消运行中管线，数据已宣布关闭，保留会话走恢复轮",
                    category: .automation
                )
                return (false, task)
            }
        taskToCancel?.cancel()
        return result
    }

    /// 清本进程管线标志（须持锁）：仅当标志属于该会话时
    /// 才清，不清新会话的标志（D-6）。
    private func clearPipelineLocked(continuation: String) {
        guard pipelineContinuation == continuation else { return }
        pipelineRunningInThisProcess = false
        pipelineContinuation = nil
        pipelineTask = nil
    }

    // MARK: - 管线开关点

    /// 管线在开关点调用：登记期望并挂起，直到 Continue 确认、
    /// 超时或取消。
    public func requestToggleAndWait(desired: Bool) async -> CellularWorkflowToggleOutcome {
        let request: (continuation: String, sequence: Int)? = lock.withLock {
            guard var current = snapshotLocked(), !current.finished,
                  pipelineContinuation == current.continuation else {
                return nil
            }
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
               !current.finished,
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

    private func startPipeline(
        continuation: String,
        handlerOverride: (@Sendable () async throws -> RefreshAllResult)? = nil
    ) {
        let handler = handlerOverride ?? lock.withLock { refreshHandler }
        // 点火判别日志：begin 返回未结束纸条不等于管线真
        // 点火——handler 未接线时当场终局失败（下方），
        // 日志明示接线状态，判别空转是没点火还是管线挂住。
        logger.info(
            "续签管线点火 \(continuation.prefix(8))…：handler 已接线=\(handler != nil)（来源 \(handlerOverride != nil ? "分段注入" : "DI 注册")），会话总时限 \(String(format: "%.0fs", sessionTimeout))",
            category: .automation
        )
        // pipelineRunningInThisProcess 已在 begin 锁内原子
        // 置位（D-6），此处只登记任务句柄供 Finish 取消。
        let task = Task.detached { [weak self] in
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
        lock.withLock {
            if pipelineContinuation == continuation {
                pipelineTask = task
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
            clearPipelineLocked(continuation: continuation)
            guard var current = snapshotLocked(),
                  current.continuation == continuation else { return }
            // 已有终局（Finish 取消写下的 interrupted 等）
            // 不被管线迟到收尾覆盖（D-5 / D-8）。
            guard !current.finished else { return }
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
            logger.info("续签会话终局：\(summary)（目的 \(current.purpose)，网络 \(current.networkType)，成功 \(current.successCount)，失败 \(current.failureCount)）", category: .automation)
        }
    }

    // MARK: - 开关核对（只记日志，不阻塞管线）

    /// 确认后独立核对蜂窝接口是否真如期望。核对不一致只记录
    /// （对齐一体版 LC verifyToggle：mismatch 只记 WARNING，
    /// 管线继续，回环探活真失败才如实失败）；确认以 Continue
    /// 调用本身为准，开关管理器同样不再以探针整批否决。
    /// 结果串带接口名与 path.status（srv 2026-12-10 19:24
    /// 关数据核实未通过判别）：区分「cellular 接口仍在列且
    /// status=satisfied（数据真没关 / VPN 隧道保活接口）」
    /// 与「接口仍在列但 status=unsatisfied（数据已关、判据
    /// 只看接口存在性误杀）」——两种根因修复点不同。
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
        let interfaces = path.availableInterfaces
            .map { "\($0.name):\($0.type)" }
            .sorted()
            .joined(separator: ",")
        let evidence = "interfaces=[\(interfaces)] status=\(path.status) usesCellular=\(path.usesInterfaceType(.cellular)) usesWiFi=\(path.usesInterfaceType(.wifi)) usesOther=\(path.usesInterfaceType(.other))"
        if cellularAvailable == desired {
            return "verified (\(evidence))"
        }
        return "mismatch: desired=\(desired) cellularAvailable=\(cellularAvailable) (\(evidence))"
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
               FileManager.default.fileExists(atPath: sessionFileURL.path) {
                // D-7：读回 / 解码失败（含 continuation 缺失）
                // 记 error，不再静默丢会话；日志不含令牌。
                do {
                    let data = try Data(contentsOf: sessionFileURL)
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let saved = try decoder.decode(
                        CellularWorkflowSessionState.self, from: data)
                    session = saved
                    logger.debug(
                        "蜂窝续签：读回落盘会话 \(saved.continuation)（finished=\(saved.finished)）",
                        category: .automation
                    )
                } catch {
                    logger.error(
                        "蜂窝续签：会话存档读回失败，按无会话处理：\(error.localizedDescription)",
                        category: .automation
                    )
                }
            }
        }
        return session
    }

    private func persistLocked() {
        // D-7：落盘失败记 error / warning，不再静默；
        // 日志不含接续令牌。
        guard let sessionFileURL else {
            logger.warning(
                "蜂窝续签：会话存档路径不可用，状态未落盘",
                category: .automation
            )
            return
        }
        guard let session else {
            do {
                try FileManager.default.removeItem(at: sessionFileURL)
            } catch let error as NSError
                where error.code == NSFileNoSuchFileError {
                // 存档本就不存在，清理目标已达成。
            } catch {
                logger.error(
                    "蜂窝续签：会话存档清理失败：\(error.localizedDescription)",
                    category: .automation
                )
            }
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(session)
            try data.write(to: sessionFileURL, options: [.atomic])
        } catch {
            logger.error(
                "蜂窝续签：会话落盘失败：\(error.localizedDescription)",
                category: .automation
            )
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

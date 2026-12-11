// CellularWorkflowCoordinator.swift — LiveStore 快捷指令续签改版
//
// 形态对齐 97 版（SideStore 01d2850f CellularRenewalWorkflow
// Intents + CellularWorkflowCoordinator）：快捷指令当工头，
// Begin / Continue / Finish + Step 纸条循环；开始 Wi-Fi 续签
// 为独立入口。旧统一续签（自动判网络分流）已删除不兼容，
// 网络判断交快捷指令获取网络信息后选入口。
//
// 与 97 版的机制差异（srv 2026-12-11 改版要点）：
// - 97 版管线在开关点挂起等 Continue 确认（requestToggle
//   AndWait + 序号宣布/确认协议）；本版管线切三段：Begin
//   点火取齐描述文件并落盘会话，Continue 确认关数据后只
//   注入（准备批次落盘，进程被杀后 Continue 仍可注入，
//   不必在数据关闭时重取门户），注入完宣布开数据，下一
//   轮 Continue 确认恢复后返回终局纸条，Finish 写历史 +
//   发一次通知并清理会话。关数据确认以 Continue 调用
//   本身为准，不轮询接口否决整批（97 版 verifyToggle
//   本就只记日志，本版连核对轮询一并去掉）。
// - Wi-Fi 入口点火即返回未结束纸条，整批后台跑、完成
//   通知带计数；重复调用开始 Wi-Fi（带接续标识）轮询
//   终局，避免 perform() 同步等整批撞 intent 时限
//   （97 版 Wi-Fi 口同步等整批靠外层看门狗，本版不然）。
// - 每步幂等：重复 Begin 返回现有会话、重复 Continue
//   返回当前真实阶段、终局后重复 Continue 返回同一终局、
//   重复 Finish 返回 true 且不重复写历史 / 发通知
//   （finalized 落盘认领）。
// - 会话落盘 App Group；旧统一续签存档（purpose=
//   segmented 等）不兼容，读到未结束旧会话直接收尾
//   interrupted 并要求开数据，不冒充新形态推进。

import Foundation

/// 续签步骤纸条（字段对齐 97 版 CellularRenewalWorkflow
/// Step）：接续标识 / 开启蜂窝 / 已结束 / 状态 / 任务
/// 标识 / 序号。成功失败计数不进纸条，终局通知与历史
/// 承载计数（与 97 版一致）。
public struct CellularRenewalStep: Sendable, Equatable {
    /// 接续标识（同时是会话标识与实体 id）。
    public var continuation: String
    /// 快捷指令应把蜂窝数据设为开启（true）还是关闭（false）。
    public var cellularEnabled: Bool
    /// 本次续签是否已结束（终局纸条恒 cellularEnabled=true）。
    public var finished: Bool
    /// 显式阶段名：running / dataOffRequested / injecting /
    /// dataOnRequested / succeeded / failed / interrupted。
    public var state: String
    /// 任务标识（会话创建时生成，与接续标识不同）。
    public var taskId: String
    /// 已宣布的开关请求序号（首张纸条 0，关数据宣布 1，
    /// 开数据宣布 2；快捷指令不回传，只作可见性）。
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

/// 落盘的会话状态（简单类型，跨进程可读；新字段容缺
/// 解码，旧存档读回后按不兼容规则收尾，见文件头）。
struct CellularWorkflowSessionState: Codable {
    var continuation: String
    var taskId: String = ""
    /// running / dataOffRequested / injecting /
    /// dataOnRequested / succeeded / failed / interrupted。
    var stage: String = "running"
    var desiredCellularEnabled: Bool = true
    var announcedSequence: Int = 0
    var finished: Bool = false
    var resultSummary: String?
    /// "wifi" = 开始 Wi-Fi 续签会话；"cellular" = 蜂窝
    /// Begin/Continue/Finish 会话。旧值 segmented 等为
    /// 旧统一续签存档，不兼容收尾。
    var purpose: String = "cellular"
    var successCount: Int = 0
    var failureCount: Int = 0
    var errorMessage: String = ""
    /// 蜂窝第一段取齐的准备批次（落盘，关数据期间进程
    /// 被杀后 Continue 凭它注入）。
    var preparedBatch: PreparedRefreshBatch?
    /// 注入产出的逐应用结果快照（落盘，Finish 凭它写
    /// 历史 + 发通知）。
    var resultSnapshots: [RefreshResultSnapshot]?
    /// Finish 已认领落盘（写历史 + 发通知只做一次；
    /// 认领先落盘再执行，进程恰在认领后被杀时下次
    /// Finish 凭 finalized 不重复执行——该窗口内历史 /
    /// 通知可能未落，属已知残余风险，见汇报）。
    var finalized: Bool = false
    /// 开数据纸条已返回给快捷指令（下一次 Continue 才确认恢复终局；取文件极快时首个 Continue 只宣布不终局）。
    var dataOnPaperReturned: Bool = false
    /// 关数据纸条已返回给快捷指令（下一次 Continue 才确认已关数据点火注入；与开数据纸条对称。CI #195：取文件极快时首个 Continue 只宣布不注入，否则宣布与确认混在同一调用，prepare 已完成时首 Continue 直接点火注入、poll 等到注入完回开数据纸条，跳过了关数据宣布）。
    var dataOffPaperReturned: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

extension CellularWorkflowSessionState {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        continuation = try container.decode(String.self, forKey: .continuation)
        taskId = try container.decodeIfPresent(String.self, forKey: .taskId) ?? ""
        stage = try container.decodeIfPresent(String.self, forKey: .stage) ?? "running"
        desiredCellularEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .desiredCellularEnabled) ?? true
        announcedSequence = try container.decodeIfPresent(
            Int.self, forKey: .announcedSequence) ?? 0
        finished = try container.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        resultSummary = try container.decodeIfPresent(
            String.self, forKey: .resultSummary)
        purpose = try container.decodeIfPresent(
            String.self, forKey: .purpose) ?? "cellular"
        successCount = try container.decodeIfPresent(
            Int.self, forKey: .successCount) ?? 0
        failureCount = try container.decodeIfPresent(
            Int.self, forKey: .failureCount) ?? 0
        errorMessage = try container.decodeIfPresent(
            String.self, forKey: .errorMessage) ?? ""
        preparedBatch = try container.decodeIfPresent(
            PreparedRefreshBatch.self, forKey: .preparedBatch)
        resultSnapshots = try container.decodeIfPresent(
            [RefreshResultSnapshot].self, forKey: .resultSnapshots)
        finalized = try container.decodeIfPresent(
            Bool.self, forKey: .finalized) ?? false
        dataOnPaperReturned = try container.decodeIfPresent(
            Bool.self, forKey: .dataOnPaperReturned) ?? false
        dataOffPaperReturned = try container.decodeIfPresent(
            Bool.self, forKey: .dataOffPaperReturned) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/// 快捷指令续签协调员（Wi-Fi 点火轮询 + 蜂窝
/// Begin/Continue/Finish 状态机）。
public final class CellularWorkflowCoordinator: @unchecked Sendable {

    /// Continue / Wi-Fi 轮询单次短等上限（秒，对齐 97 版 25 s）。
    public let continuePollTimeout: TimeInterval
    /// 会话无进展总时限（秒）：取文件 / 注入挂住或快捷
    /// 指令中途放弃时终局收尾，不让未结束会话毒化后续
    /// Begin（旧实现空转根因）。等待开关的阶段以最近
    /// 更新时刻计，工头正常推进不断刷新。
    public let sessionTimeout: TimeInterval

    private let sessionFileURL: URL?
    private let logger: UnifiedLogger
    private let lock = NSLock()
    private var session: CellularWorkflowSessionState?
    private var didLoadSession = false
    /// 本进程是否有后台段（Wi-Fi 整批 / 取文件 / 注入）
    /// 在跑及其所属会话；进程重启后自然为 false，落盘
    /// 会话据此判孤儿（等待开关的阶段不算孤儿，凭落盘
    /// 批次继续推进）。
    private var pipelineRunningInThisProcess = false
    private var pipelineContinuation: String?
    private var pipelineTask: Task<Void, Never>?

    public init(
        sessionFileURL: URL? = nil,
        continuePollTimeout: TimeInterval = 25,
        sessionTimeout: TimeInterval = 360,
        logger: UnifiedLogger = .shared
    ) {
        self.sessionFileURL = sessionFileURL ?? Self.defaultSessionFileURL()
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

    /// 旧整批管线接线（统一续签时代 DI 注册 refreshAll
    /// 分流管线）：已删除不保留——快捷指令入口一律显式
    /// 注入分段 handler，应用内不判网络分流。本方法只
    /// 为 DI 调用点兼容保留空实现（DI 在文件边界外，
    /// 清理时连同注册一并删），传入的 handler 永不执行。
    public func setRefreshHandler(
        _ handler: (@Sendable () async throws -> RefreshAllResult)?
    ) {
        _ = handler
    }

    /// 是否有未结束会话（Wi-Fi 或蜂窝均算）。
    public var hasActiveSession: Bool {
        lock.withLock {
            guard let session = snapshotLocked() else { return false }
            return !session.finished
        }
    }

    /// 是否有未结束的蜂窝会话（自动续签让路 / 应用内
    /// 批次拦截判定用；Wi-Fi 会话不算，其整批在管线
    /// 单飞队列里自然串行）。
    public var hasActiveWorkflowSession: Bool {
        lock.withLock {
            guard let session = snapshotLocked() else { return false }
            return !session.finished && session.purpose == "cellular"
        }
    }

    /// 按接续标识读当前会话纸条（App Intents 实体查询；
    /// 对齐 97 版 step(forContinuation:)）。标识不匹配
    /// 返回 nil，不冒充。
    public func step(forContinuation continuation: String) -> CellularRenewalStep? {
        lock.withLock {
            guard let current = snapshotLocked(),
                  current.continuation == continuation else { return nil }
            return makeStep(from: current)
        }
    }

    // MARK: - 开始 Wi-Fi 续签（点火 + 带标识轮询）

    /// 开始 Wi-Fi 续签：点火后台整批并立即返回未结束
    /// 纸条（开启蜂窝=是，Wi-Fi 下不开关数据），完成
    /// 通知带计数。带接续标识重复调用 = 轮询同一会话
    /// 终局（短等上限内）；不带标识且已有未结束 Wi-Fi
    /// 会话时返回现有纸条不重复点火；蜂窝会话进行中
    /// 时返回已结束失败纸条，不干扰蜂窝会话。终局后
    /// 不带标识调用开启新一轮。
    public func beginWiFi(
        continuation: String? = nil,
        handler: (@Sendable () async throws -> RefreshAllResult)? = nil
    ) async -> CellularRenewalStep {
        if let continuation, !continuation.isEmpty {
            return await pollSession(continuation: continuation, purpose: "wifi")
        }
        let (step, continuationToStart, expiredTask): (
            CellularRenewalStep, String?, Task<Void, Never>?
        ) = lock.withLock {
            if let existing = snapshotLocked(),
               !existing.finished
                   || (existing.purpose == "cellular" && !existing.finalized) {
                var state = existing
                if let task = expireIfTimedOutLocked(&state) {
                    return (makeStep(from: state), nil, task)
                }
                if existing.purpose == "wifi", !existing.finished {
                    if pipelineRunningInThisProcess {
                        logger.info(
                            "开始 Wi-Fi 续签：已有未结束会话 \(existing.continuation.prefix(8))…，不重复点火，返回现有纸条",
                            category: .automation
                        )
                        return (makeStep(from: existing), nil, nil)
                    }
                    // 孤儿 Wi-Fi 会话（进程被杀）：收尾
                    // interrupted 后照常新起一轮。
                    var orphaned = existing
                    markInterruptedLocked(&orphaned)
                    session = orphaned
                    persistLocked()
                } else {
                    logger.warning(
                        "开始 Wi-Fi 续签：蜂窝会话进行中（阶段 \(existing.stage)），不点火，返回失败纸条",
                        category: .automation
                    )
                    return (Self.busyStep(), nil, nil)
                }
            }
            let newContinuation = UUID().uuidString
            var state = CellularWorkflowSessionState(
                continuation: newContinuation, taskId: UUID().uuidString
            )
            state.purpose = "wifi"
            session = state
            pipelineRunningInThisProcess = true
            pipelineContinuation = newContinuation
            pipelineTask = nil
            persistLocked()
            logger.info(
                "开始 Wi-Fi 续签会话已创建 \(newContinuation.prefix(8))…，点火后台整批后立即返回未结束纸条",
                category: .automation
            )
            return (makeStep(from: state), newContinuation, nil)
        }
        expiredTask?.cancel()
        if let continuationToStart {
            startWiFiPipeline(continuation: continuationToStart, handler: handler)
        }
        return step
    }

    private func startWiFiPipeline(
        continuation: String,
        handler: (@Sendable () async throws -> RefreshAllResult)?
    ) {
        let effectiveHandler = handler
        let task = Task.detached { [weak self] in
            guard let self else { return }
            guard let effectiveHandler else {
                let message = LocalizedText.string(
                    "automation.summary.renewalStartFailedRefreshNotWired")
                self.markFinished(
                    continuation: continuation, summary: message,
                    succeeded: false, failureCount: 1, errorMessage: message
                )
                return
            }
            do {
                let summary = try await effectiveHandler()
                self.logger.info(
                    "Wi-Fi 续签管线结束：\(summary.successCount) 成功 \(summary.failureCount) 失败（通知已由管线完成回调发出）",
                    category: .automation
                )
                self.markFinished(
                    continuation: continuation,
                    summary: summary.results.isEmpty
                        ? LocalizedText.string("automation.summary.noAppsToRefresh")
                        : LocalizedText.string(
                            "automation.summary.successFailureCounts",
                            summary.successCount, summary.failureCount),
                    succeeded: summary.failureCount == 0,
                    successCount: summary.successCount,
                    failureCount: summary.failureCount,
                    errorMessage: summary.results
                        .first(where: { !$0.isSuccess })?.errorDescription ?? ""
                )
            } catch {
                let message = LocalizedText.string(
                    "automation.summary.renewalStartFailed",
                    error.localizedDescription)
                self.markFinished(
                    continuation: continuation, summary: message,
                    succeeded: false, failureCount: 1, errorMessage: message
                )
            }
        }
        lock.withLock {
            if pipelineContinuation == continuation { pipelineTask = task }
        }
    }

    // MARK: - 蜂窝 Begin / Continue / Finish

    /// 开始蜂窝续签（Begin）：建会话并点火取文件段
    /// （关数据前整批取齐描述文件落盘会话），立即返回
    /// 首张纸条（未结束、开启蜂窝=是）。已有未结束蜂窝
    /// 会话时返回现有纸条不重复点火（97 版重入规则）；
    /// Wi-Fi 会话进行中返回已结束失败纸条不干扰。
    public func beginCellular(
        prepare: @escaping @Sendable () async throws -> PreparedRefreshBatch
    ) -> CellularRenewalStep {
        let (step, continuationToStart, expiredTask): (
            CellularRenewalStep, String?, Task<Void, Never>?
        ) = lock.withLock {
            if let existing = snapshotLocked(),
               !existing.finished
                   || (existing.purpose == "cellular" && !existing.finalized) {
                var state = existing
                if let task = expireIfTimedOutLocked(&state) {
                    return (makeStep(from: state), nil, task)
                }
                if existing.purpose == "cellular" {
                    logger.info(
                        "开始蜂窝续签：已有未结束会话 \(existing.continuation.prefix(8))…（阶段 \(existing.stage)），不重复点火，返回现有纸条",
                        category: .automation
                    )
                    return (makeStep(from: existing), nil, nil)
                }
                logger.warning(
                    "开始蜂窝续签：Wi-Fi 会话进行中，不点火，返回失败纸条",
                    category: .automation
                )
                return (Self.busyStep(), nil, nil)
            }
            let continuation = UUID().uuidString
            var state = CellularWorkflowSessionState(
                continuation: continuation, taskId: UUID().uuidString
            )
            state.purpose = "cellular"
            session = state
            pipelineRunningInThisProcess = true
            pipelineContinuation = continuation
            pipelineTask = nil
            persistLocked()
            logger.info(
                "开始蜂窝续签会话已创建 \(continuation.prefix(8))…，点火取文件段后立即返回首张纸条",
                category: .automation
            )
            return (makeStep(from: state), continuation, nil)
        }
        expiredTask?.cancel()
        if let continuationToStart {
            startPrepare(continuation: continuationToStart, prepare: prepare)
        }
        return step
    }

    private func startPrepare(
        continuation: String,
        prepare: @escaping @Sendable () async throws -> PreparedRefreshBatch
    ) {
        let task = Task.detached { [weak self] in
            guard let self else { return }
            do {
                let batch = try await prepare()
                self.lock.withLock {
                    self.clearPipelineLocked(continuation: continuation)
                    guard var current = self.snapshotLocked(),
                          current.continuation == continuation,
                          !current.finished else { return }
                    current.preparedBatch = batch
                    if batch.hasReadyApps {
                        // 取齐且有可注入应用：宣布关数据，
                        // 等工头关数据后 Continue 确认注入。
                        current.stage = "dataOffRequested"
                        current.desiredCellularEnabled = false
                        current.announcedSequence = 1
                    } else {
                        // 无可注入应用（空名单 / 取文件全
                        // 失败）：不要求关数据，直接宣布
                        // 开数据，工头 Continue 后终局、
                        // Finish 写记录发通知。
                        current.stage = "dataOnRequested"
                        current.desiredCellularEnabled = true
                        current.announcedSequence = 2
                        current.resultSnapshots = batch.apps.map {
                            RefreshResultSnapshot(
                                bundleIdentifier: $0.bundleIdentifier,
                                isSuccess: false,
                                finishedAt: $0.fetchFinishedAt ?? Date(),
                                errorMessage: $0.fetchErrorMessage
                                    ?? LocalizedText.string("refresh.error.failed"),
                                displayName: $0.displayName
                            )
                        }
                        current.successCount = 0
                        current.failureCount = current.resultSnapshots?.count ?? 0
                        current.errorMessage = current.resultSnapshots?
                            .first?.errorMessage ?? ""
                    }
                    current.updatedAt = Date()
                    self.session = current
                    self.persistLocked()
                    self.logger.info(
                        "蜂窝取文件段完成 \(continuation.prefix(8))…：阶段 \(current.stage)，可注入 \(batch.apps.filter(\.isReadyToInject).count)/\(batch.apps.count)，准备批次已落盘",
                        category: .automation
                    )
                }
            } catch {
                // 取文件段整批抛错（名单读不出等）：不要求
                // 关数据，宣布开数据走终局 + Finish 落盘
                // 通知，不把数据悬置。
                let message = LocalizedText.string(
                    "automation.summary.renewalStartFailed",
                    error.localizedDescription)
                self.lock.withLock {
                    self.clearPipelineLocked(continuation: continuation)
                    guard var current = self.snapshotLocked(),
                          current.continuation == continuation,
                          !current.finished else { return }
                    current.stage = "dataOnRequested"
                    current.desiredCellularEnabled = true
                    current.announcedSequence = 2
                    current.resultSnapshots = []
                    current.failureCount = 1
                    current.errorMessage = message
                    current.resultSummary = message
                    current.updatedAt = Date()
                    self.session = current
                    self.persistLocked()
                }
                self.logger.error(
                    "蜂窝取文件段失败：\(message)",
                    category: .automation
                )
            }
        }
        lock.withLock {
            if pipelineContinuation == continuation { pipelineTask = task }
        }
    }

    /// 继续蜂窝续签（Continue）：语义对齐 97 版——调用
    /// 即确认工头已按上一张纸条设定完蜂窝数据。状态机：
    /// - running（取文件段）：短轮询等宣布关 / 开数据
    ///   或终局，超时回当前纸条，循环再来问。
    /// - dataOffRequested：首投只宣布关数据（标记
    ///   dataOffPaperReturned 并返回关数据纸条，不注入，
    ///   与开数据纸条 dataOnPaperReturned 对称——宣布与
    ///   确认分两次调用）；下一次 Continue 才确认关数据
    ///   （不轮询接口否决），点火注入段并短轮询；注入
    ///   未完回 injecting 纸条（开启蜂窝=否，数据保持
    ///   关），注入完宣布开数据（开启蜂窝=是，未结束）。
    /// - injecting：重复 Continue 只轮询，不重复注入。
    /// - dataOnRequested：本调用确认数据已恢复，返回
    ///   终局纸条（计数已定，历史 / 通知待 Finish）。
    /// - 已结束：重复 Continue 返回同一真实终局。
    /// - 陈旧 / 未知标识：返回已结束 + 开数据兜底纸条，
    ///   不触碰当前会话。
    public func continueCellular(
        continuation: String,
        inject: @escaping @Sendable (PreparedRefreshBatch) async -> [RefreshResultSnapshot]
    ) async -> CellularRenewalStep {
        // 先处理即时状态变迁（确认关数据点火注入 /
        // 确认开数据终局 / 孤儿与超时收尾）。
        let immediate: (step: CellularRenewalStep?, injectBatch: PreparedRefreshBatch?, expiredTask: Task<Void, Never>?) =
            lock.withLock {
                guard var current = snapshotLocked(),
                      current.continuation == continuation,
                      current.purpose == "cellular" else {
                    return (Self.staleFallbackStep(continuation: continuation), nil, nil)
                }
                if let task = expireIfTimedOutLocked(&current) {
                    return (makeStep(from: current), nil, task)
                }
                if current.finished {
                    return (makeStep(from: current), nil, nil)
                }
                switch current.stage {
                case "dataOffRequested" where !current.dataOffPaperReturned:
                    // 首投关数据纸条只宣布不注入：工头尚未
                    // 见到关数据纸条，本调用不能当作“已关
                    // 数据”确认（CI #195：prepare 已完成时
                    // 首 Continue 在此直接点火注入，poll 等
                    // 到注入完回开数据纸条，跳过了关数据宣布）。
                    // 标记落盘，进程被杀后新进程的 Continue
                    // 凭它直接确认注入，不重复宣布。
                    current.dataOffPaperReturned = true
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    logger.info(
                        "继续蜂窝续签：首投宣布关数据纸条 \(continuation.prefix(8))…（阶段 \(current.stage)，dataOffPaperReturned=\(current.dataOffPaperReturned)），下一次 Continue 才确认已关数据点火注入",
                        category: .automation
                    )
                    return (makeStep(from: current), nil, nil)
                case "dataOffRequested":
                    guard let batch = current.preparedBatch else {
                        // 准备批次丢失（存档损坏）：不注入、
                        // 宣布开数据走终局，Finish 落盘。
                        current.stage = "dataOnRequested"
                        current.desiredCellularEnabled = true
                        current.announcedSequence = 2
                        current.resultSnapshots = []
                        current.failureCount = 1
                        current.errorMessage = LocalizedText.string(
                            "automation.summary.sessionInterrupted")
                        current.updatedAt = Date()
                        session = current
                        persistLocked()
                        return (makeStep(from: current), nil, nil)
                    }
                    current.stage = "injecting"
                    current.desiredCellularEnabled = false
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    pipelineRunningInThisProcess = true
                    pipelineContinuation = continuation
                    pipelineTask = nil
                    logger.info(
                        "继续蜂窝续签：Continue 确认关数据（调用本身为准，不轮询接口），点火注入段 \(continuation.prefix(8))…",
                        category: .automation
                    )
                    return (nil, batch, nil)
                case "injecting" where !pipelineRunningInThisProcess:
                    // 进程在注入期间被杀：准备批次已落盘，
                    // 重新注入（描述文件注入幂等），不重取
                    // 文件（数据正关着，门户不可达）。
                    guard let batch = current.preparedBatch else {
                        current.stage = "dataOnRequested"
                        current.desiredCellularEnabled = true
                        current.announcedSequence = 2
                        current.resultSnapshots = []
                        current.failureCount = 1
                        current.errorMessage = LocalizedText.string(
                            "automation.summary.sessionInterrupted")
                        current.updatedAt = Date()
                        session = current
                        persistLocked()
                        return (makeStep(from: current), nil, nil)
                    }
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    pipelineRunningInThisProcess = true
                    pipelineContinuation = continuation
                    pipelineTask = nil
                    logger.info(
                        "继续蜂窝续签：注入段孤儿（进程重启），凭落盘准备批次重新注入 \(continuation.prefix(8))…",
                        category: .automation
                    )
                    return (nil, batch, nil)
                case "dataOnRequested" where !current.dataOnPaperReturned:
                    current.dataOnPaperReturned = true
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    logger.info(
                        "继续蜂窝续签：首投宣布开数据纸条 \(continuation.prefix(8))…（阶段 \(current.stage)，dataOnPaperReturned=\(current.dataOnPaperReturned)），下一次 Continue 才确认恢复终局",
                        category: .automation
                    )
                    return (makeStep(from: current), nil, nil)
                case "dataOnRequested":
                    // 工头已按纸条恢复数据：终局。历史 /
                    // 通知在 Finish 落盘发出（只一次）。
                    current.finished = true
                    current.desiredCellularEnabled = true
                    current.stage = current.failureCount == 0
                        ? "succeeded" : "failed"
                    current.resultSummary = current.resultSnapshots?.isEmpty == true
                        && current.errorMessage.isEmpty
                        ? LocalizedText.string("automation.summary.noAppsToRefresh")
                        : LocalizedText.string(
                            "automation.summary.successFailureCounts",
                            current.successCount, current.failureCount)
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    logger.info(
                        "继续蜂窝续签：Continue 确认数据已恢复，终局纸条 \(continuation.prefix(8))…（阶段 \(current.stage)，dataOnPaperReturned=\(current.dataOnPaperReturned)，成功 \(current.successCount)，失败 \(current.failureCount)），历史与通知待 Finish",
                        category: .automation
                    )
                    return (makeStep(from: current), nil, nil)
                case "running" where !pipelineRunningInThisProcess:
                    // 取文件段孤儿（进程被杀且批次未落盘）：
                    // 数据未关过，宣布开数据走终局，Finish
                    // 写失败记录发通知，不假装续签过。
                    current.stage = "dataOnRequested"
                    current.desiredCellularEnabled = true
                    current.announcedSequence = 2
                    current.resultSnapshots = []
                    current.failureCount = 1
                    current.errorMessage = LocalizedText.string(
                        "automation.summary.sessionInterrupted")
                    current.updatedAt = Date()
                    session = current
                    persistLocked()
                    logger.warning(
                        "继续蜂窝续签：取文件段孤儿（进程重启），收尾待 Finish 落盘",
                        category: .automation
                    )
                    return (makeStep(from: current), nil, nil)
                default:
                    return (nil, nil, nil)
                }
            }
        immediate.expiredTask?.cancel()
        if let step = immediate.step { return step }
        if let batch = immediate.injectBatch {
            startInject(continuation: continuation, batch: batch, inject: inject)
        }
        return await pollSession(continuation: continuation, purpose: "cellular")
    }

    private func startInject(
        continuation: String,
        batch: PreparedRefreshBatch,
        inject: @escaping @Sendable (PreparedRefreshBatch) async -> [RefreshResultSnapshot]
    ) {
        let task = Task.detached { [weak self] in
            guard let self else { return }
            let snapshots = await inject(batch)
            self.lock.withLock {
                self.clearPipelineLocked(continuation: continuation)
                guard var current = self.snapshotLocked(),
                      current.continuation == continuation,
                      !current.finished else { return }
                current.resultSnapshots = snapshots
                current.successCount = snapshots.filter(\.isSuccess).count
                current.failureCount = snapshots.filter { !$0.isSuccess }.count
                current.errorMessage = snapshots
                    .first(where: { !$0.isSuccess })?.errorMessage ?? ""
                current.stage = "dataOnRequested"
                current.desiredCellularEnabled = true
                current.announcedSequence = 2
                current.updatedAt = Date()
                self.session = current
                self.persistLocked()
                self.logger.info(
                    "蜂窝注入段完成 \(continuation.prefix(8))…：成功 \(current.successCount)，失败 \(current.failureCount)，宣布开数据，结果快照已落盘",
                    category: .automation
                )
            }
        }
        lock.withLock {
            if pipelineContinuation == continuation { pipelineTask = task }
        }
    }

    /// 结束蜂窝续签（Finish，对齐 97 版返回 Bool）：
    /// 工头无条件恢复数据后调用。会话已终局或正宣布
    /// 开数据时，认领 finalized 并写历史 + 发一次通知、
    /// 清理会话返回 true；重复 Finish（已清理）幂等
    /// true 不重复落盘。会话还在取文件 / 等关数据 /
    /// 注入时返回 false 保留会话，不强杀、不误取消。
    /// 参数传错（误绑已结束布尔等）且会话已可收尾时
    /// 容错收尾；会话进行中传错参绝不误取消。
    @discardableResult
    public func finishCellular(
        continuation: String,
        finalize: @escaping @Sendable ([RefreshResultSnapshot]) async -> RefreshAllResult
    ) async -> Bool {
        logger.info(
            "结束蜂窝续签 Finish 入参：前缀 \(continuation.prefix(8))，长度 \(continuation.count)，疑似已结束布尔传错=\(Self.looksLikeFinishedBoolean(continuation))",
            category: .automation
        )
        enum Claim {
            case finalize(continuation: String, snapshots: [RefreshResultSnapshot])
            case done(Bool)
        }
        let claim: Claim = lock.withLock {
            guard var current = snapshotLocked() else {
                logger.info(
                    "结束蜂窝续签：无会话存档，重复 Finish 幂等返回 true",
                    category: .automation
                )
                return .done(true)
            }
            guard current.purpose == "cellular" else {
                // Wi-Fi 会话不经 Finish 收尾（终局通知已由
                // 管线发出）；误调不清理 Wi-Fi 会话。
                logger.warning(
                    "结束蜂窝续签：当前为 Wi-Fi 会话，不清理，返回 false",
                    category: .automation
                )
                return .done(false)
            }
            let canFinalize = current.finished
                || current.stage == "dataOnRequested"
            if current.continuation != continuation {
                guard canFinalize else {
                    logger.warning(
                        "结束蜂窝续签：接续标识不匹配且会话未终局（阶段 \(current.stage)），不取消批次，返回 false",
                        category: .automation
                    )
                    return .done(false)
                }
                logger.warning(
                    "结束蜂窝续签：接续标识不匹配（疑似传错参），会话已可收尾，容错收尾",
                    category: .automation
                )
            } else if !canFinalize {
                logger.info(
                    "结束蜂窝续签：会话仍在 \(current.stage) 阶段，保留会话返回 false（不强杀）",
                    category: .automation
                )
                return .done(false)
            }
            if current.finalized {
                session = nil
                persistLocked()
                logger.info(
                    "结束蜂窝续签：已落盘过，清理会话幂等返回 true（不重复写历史 / 发通知）",
                    category: .automation
                )
                return .done(true)
            }
            // 认领先落盘：并发 / 重复 Finish 只执行一次。
            current.finished = true
            current.desiredCellularEnabled = true
            if current.stage == "dataOnRequested" {
                current.stage = current.failureCount == 0
                    ? "succeeded" : "failed"
            }
            current.finalized = true
            current.updatedAt = Date()
            session = current
            persistLocked()
            return .finalize(
                continuation: current.continuation,
                snapshots: current.resultSnapshots ?? []
            )
        }
        switch claim {
        case .done(let value):
            return value
        case .finalize(let sessionContinuation, let snapshots):
            let summary = await finalize(snapshots)
            lock.withLock {
                if let current = snapshotLocked(),
                   current.continuation == sessionContinuation {
                    session = nil
                    persistLocked()
                }
            }
            logger.info(
                "结束蜂窝续签完成：历史已写、通知已发（成功 \(summary.successCount)，失败 \(summary.failureCount)），会话已清理",
                category: .automation
            )
            return true
        }
    }

    /// 参数是否疑似传错成「已结束」布尔（真机曾误绑）。
    static func looksLikeFinishedBoolean(_ value: String) -> Bool {
        ["\u{662F}", "\u{5426}", "true", "false", "True", "False", "1", "0"]
            .contains(value.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - 轮询与终局

    /// 短轮询等会话到达下一个宣布点或终局（Continue /
    /// Wi-Fi 带标识重调共用）：阶段离开 running /
    /// injecting 即返回当前纸条；超时回当前纸条，循环
    /// 再来问。陈旧标识返回兜底纸条不触碰会话。
    private func pollSession(
        continuation: String, purpose: String
    ) async -> CellularRenewalStep {
        let deadline = Date().addingTimeInterval(continuePollTimeout)
        while true {
            var expiredTask: Task<Void, Never>?
            let current: CellularWorkflowSessionState? = lock.withLock {
                guard var state = snapshotLocked(),
                      state.continuation == continuation,
                      state.purpose == purpose else { return nil }
                expiredTask = expireIfTimedOutLocked(&state)
                return state
            }
            expiredTask?.cancel()
            guard let current else {
                return Self.staleFallbackStep(continuation: continuation)
            }
            if current.finished
                || (current.stage != "running" && current.stage != "injecting") {
                if current.stage == "dataOffRequested",
                   !current.dataOffPaperReturned {
                    lock.withLock {
                        // 快照与二次加锁之间会话可能已被并发
                        // Continue 推进：记账只落未结束的
                        // 蜂窝会话，不给终局 / 非蜂窝会话补记
                        // 首投宣布（与开数据纸条同款）。
                        guard var state = snapshotLocked(),
                              state.continuation == continuation,
                              !state.finished,
                              state.purpose == "cellular" else { return }
                        let firstDelivery = !state.dataOffPaperReturned
                        state.dataOffPaperReturned = true
                        session = state
                        persistLocked()
                        if firstDelivery {
                            logger.info(
                                "继续蜂窝续签：首投宣布关数据纸条 \(continuation.prefix(8))…（阶段 \(state.stage)，dataOffPaperReturned=\(state.dataOffPaperReturned)），下一次 Continue 才确认已关数据点火注入",
                                category: .automation
                            )
                        }
                    }
                }
                if current.stage == "dataOnRequested",
                   !current.dataOnPaperReturned {
                    lock.withLock {
                        // 快照与二次加锁之间会话可能已被并发
                        // Continue 终局化：记账只落未结束的
                        // 蜂窝会话，不给终局 / 非蜂窝会话补记
                        // 首投宣布。
                        guard var state = snapshotLocked(),
                              state.continuation == continuation,
                              !state.finished,
                              state.purpose == "cellular" else { return }
                        let firstDelivery = !state.dataOnPaperReturned
                        state.dataOnPaperReturned = true
                        session = state
                        persistLocked()
                        if firstDelivery {
                            logger.info(
                                "继续蜂窝续签：首投宣布开数据纸条 \(continuation.prefix(8))…（阶段 \(state.stage)，dataOnPaperReturned=\(state.dataOnPaperReturned)），下一次 Continue 才确认恢复终局",
                                category: .automation
                            )
                        }
                    }
                }
                return makeStep(from: current)
            }
            // 孤儿后台段（进程重启后轮询）：Wi-Fi 收尾
            // interrupted；蜂窝 running / injecting 由
            // Continue 的状态变迁处理，轮询只回当前纸条
            // 让循环下一轮 Continue 推进，不在此误判。
            if !pipelineRunningInThisProcess, purpose == "wifi" {
                return lock.withLock {
                    guard var state = snapshotLocked(),
                          state.continuation == continuation,
                          !state.finished else {
                        return makeStep(from: current)
                    }
                    markInterruptedLocked(&state)
                    session = state
                    persistLocked()
                    return makeStep(from: state)
                }
            }
            if Date() >= deadline {
                return makeStep(from: current)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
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
            guard !current.finished else { return }
            current.finished = true
            current.desiredCellularEnabled = true
            current.stage = succeeded ? "succeeded" : "failed"
            current.resultSummary = summary
            current.successCount = successCount
            current.failureCount = failureCount
            current.errorMessage = errorMessage
            current.updatedAt = Date()
            session = current
            persistLocked()
            logger.info(
                "续签会话终局：\(summary)（目的 \(current.purpose)，成功 \(successCount)，失败 \(failureCount)）",
                category: .automation
            )
        }
    }

    /// 孤儿收尾 interrupted（须持锁）：终局恒要求开数据。
    private func markInterruptedLocked(
        _ state: inout CellularWorkflowSessionState
    ) {
        state.finished = true
        state.desiredCellularEnabled = true
        state.stage = "interrupted"
        state.resultSummary = LocalizedText.string(
            "automation.summary.sessionInterrupted")
        state.failureCount = 1
        state.errorMessage = state.resultSummary ?? ""
        state.updatedAt = Date()
        logger.warning(
            "续签会话孤儿收尾 interrupted \(state.continuation.prefix(8))…（目的 \(state.purpose)）",
            category: .automation
        )
    }

    /// 无进展超时收尾（须持锁）：后台段挂住（running /
    /// injecting 超总时限）或工头放弃（等待开关阶段超
    /// 总时限无更新）时，蜂窝会话转宣布开数据待 Finish
    /// 落盘（结果快照缺席时记整批失败），Wi-Fi 会话
    /// 直接终局 interrupted。返回待取消的后台任务。
    /// 未超时返回 nil。
    private func expireIfTimedOutLocked(
        _ state: inout CellularWorkflowSessionState
    ) -> Task<Void, Never>? {
        guard !state.finished else { return nil }
        // 以最近阶段变迁计：取文件 / 等开关 / 注入各段
        // 独立计时，正常推进不断刷新 updatedAt，长会话
        // 不因总时长被误杀，挂住一段才超时。
        guard Date().timeIntervalSince(state.updatedAt) > sessionTimeout else {
            return nil
        }
        logger.warning(
            "续签会话无进展超时 \(state.continuation.prefix(8))…（目的 \(state.purpose)，阶段 \(state.stage)，时限 \(String(format: "%.0fs", sessionTimeout))）：收尾，不再让循环空转",
            category: .automation
        )
        let task = pipelineContinuation == state.continuation
            ? pipelineTask : nil
        clearPipelineLocked(continuation: state.continuation)
        if state.purpose == "cellular" {
            if state.resultSnapshots == nil {
                state.resultSnapshots = []
                state.failureCount = 1
                state.errorMessage = LocalizedText.string(
                    "automation.summary.sessionInterrupted")
            }
            state.stage = "dataOnRequested"
            state.desiredCellularEnabled = true
            state.announcedSequence = 2
            state.updatedAt = Date()
        } else {
            markInterruptedLocked(&state)
        }
        session = state
        persistLocked()
        return task
    }

    private func clearPipelineLocked(continuation: String) {
        guard pipelineContinuation == continuation else { return }
        pipelineRunningInThisProcess = false
        pipelineContinuation = nil
        pipelineTask = nil
    }

    // MARK: - 存档与纸条

    private func snapshotLocked() -> CellularWorkflowSessionState? {
        if !didLoadSession {
            didLoadSession = true
            if let sessionFileURL,
               FileManager.default.fileExists(atPath: sessionFileURL.path) {
                do {
                    let data = try Data(contentsOf: sessionFileURL)
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    var saved = try decoder.decode(
                        CellularWorkflowSessionState.self, from: data)
                    // 旧统一续签存档不兼容：未结束旧会话
                    // 直接收尾 interrupted 并要求开数据，
                    // 不按新形态冒充推进。
                    if !saved.finished,
                       saved.purpose != "wifi", saved.purpose != "cellular" {
                        logger.warning(
                            "读到旧统一续签会话存档（purpose=\(saved.purpose)），不兼容收尾 interrupted",
                            category: .automation
                        )
                        markInterruptedLocked(&saved)
                        session = saved
                        persistLocked()
                    } else {
                        session = saved
                    }
                    logger.debug(
                        "续签会话读回落盘存档 \(saved.continuation.prefix(8))…（目的 \(saved.purpose)，阶段 \(saved.stage)，finished=\(saved.finished)）",
                        category: .automation
                    )
                } catch {
                    logger.error(
                        "续签会话存档读回失败，按无会话处理：\(error.localizedDescription)",
                        category: .automation
                    )
                }
            }
        }
        return session
    }

    private func persistLocked() {
        guard let sessionFileURL else {
            logger.warning(
                "续签会话存档路径不可用，状态未落盘",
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
                    "续签会话存档清理失败：\(error.localizedDescription)",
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
                "续签会话落盘失败：\(error.localizedDescription)",
                category: .automation
            )
        }
    }

    private func makeStep(
        from state: CellularWorkflowSessionState
    ) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: state.continuation,
            cellularEnabled: state.finished
                ? true : state.desiredCellularEnabled,
            finished: state.finished,
            state: state.stage,
            taskId: state.taskId,
            sequence: state.announcedSequence
        )
    }

    /// 陈旧纸条兜底：已结束 + 开数据，循环退出且不开关
    /// 数据，不干扰进行中的会话（97 版同款）。
    private static func staleFallbackStep(
        continuation: String
    ) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: continuation,
            cellularEnabled: true,
            finished: true,
            state: "interrupted",
            taskId: "",
            sequence: 0
        )
    }

    /// 另一入口会话进行中时的忙碌纸条：已结束失败，
    /// 不点火、不干扰现有会话。
    private static func busyStep() -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: UUID().uuidString,
            cellularEnabled: true,
            finished: true,
            state: "failed",
            taskId: "",
            sequence: 0
        )
    }
}

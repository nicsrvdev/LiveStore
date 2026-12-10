// CellularDataToggleManager.swift — LiveStore Phase 5 Wave 2
//
// 蜂窝数据开关执行方（`CellularDataToggling` 实现）。模式判定在
// `RefreshModeDecision`（纯函数）；本类只执行判定结果：
// - Wi-Fi 直刷：不开数据开关。
// - 四步工作流：向协调员登记期望并挂起等 Continue 确认；超时/取消
//   不回退打开 Shortcuts（锁屏打不开，只会藏起真原因）。
// - 快捷指令跳转：打开 TurnOffData / TurnOnData（名称从
//   Configuration 读并清洗）；内置 Cellular Refresh 经
//   shortcuts://run-shortcut 前台跳转，不能静默、不能锁屏可靠运行。
//   srv 2026-12-08 22:45 决定 LiveStore 先不做蜂窝数据直接刷新
//   （暂无好方案），应用内蜂窝刷新采取转跳方式——Silent / override
//   两条直刷绕过已移除，本类不再消费其开关或可达信号。
// - 持久化镜像 `cellularRefreshDataTurnedOff`：关数据时置位，恢复
//   成功才清；失败/取消/进程被杀都有恢复路径（回前台重试 + 启动
//   `restoreDataIfLeftOff`），绝不把蜂窝数据留在关闭状态。
// - 关数据确认以 Continue 调用 / TurnOffData 打开成功为准
//   （对齐一体版 LC 已真机验证的机制，srv 2026-12-10 21:12
//   两应用「未能确认蜂窝数据已关，未注入」后对齐）：确认后
//   只做一次接口探针记日志，探针不匹配只告警、管线继续，
//   真失败由回环探活 / 注入如实报出——接口存在性判据在
//   VPN 隧道保活 pdp_ip0 时会整窗口误杀，不得作整批门。
//   关数据未确认（打开失败 / 超时 / 取消 / 无会话）一律
//   返回 false，管线整批不注入。开数据仍轮询核实接口出现
//   才清镜像（恢复记账，不阻断注入；P8-039 前台重试保留）。
//   数据状态不明的失败（工作流超时 / 取消 / 无会话）
//   同样置镜像，使随后恢复真的发出开数据请求，不因镜像为假
//   直接返回。已关标记（内存 / 镜像）存在时先探测核实蜂窝
//   接口真消失才跳过开关，蜂窝仍在即标记陈旧、清标记走正常
//   关数据流程。
// - 本轮转跳批次进行中（已开始关数据、批次恢复未完成）时
//   回前台恢复不得抢先开数据：`restoreDataIfLeftOff` 延后到
//   批次 `turnOnDataIfNeeded` 完成之后（in-flight 守卫）。
//
// cache-first peer selection 与 excluded-peer-IP 在 vendored
// minimuxer fork 内部；本类不消费其同步 Wi-Fi 快照——环境结论
// 来自共享异步探测 `NetworkEnvironmentProbing`（等首个 path
// 更新 + availableInterfaces 接口判定，冷启动后台 / VPN 下
// 不误判，超时降级 unknown）。override 对端 IP 仍是回环端点
// 配置，不再参与刷新模式判定。

import Foundation
import UIKit

/// 蜂窝数据开关管理器。
public final class CellularDataToggleManager: CellularDataToggling, @unchecked Sendable {

    /// 打开快捷指令的执行方（生产走 UIApplication；测试注入替身）。
    public typealias ShortcutOpener = @Sendable (URL) async -> Bool

    private let configuration: Configuration
    private let provider: any LoopbackProvider
    private let networkProbe: any NetworkEnvironmentProbing
    private let coordinator: CellularWorkflowCoordinator
    private let shortcutOpener: ShortcutOpener
    private let logger: UnifiedLogger

    private let lock = NSLock()
    /// 本轮是否已关数据（欠一次恢复）。
    private var didTurnOffData = false
    /// 本轮转跳批次进行中：自关数据开始至批次恢复
    /// （`turnOnDataIfNeeded`）完成。期间回前台恢复延后，
    /// 不得在注入未完时抢先开数据。
    private var batchToggleInFlight = false
    /// 回前台恢复重试是否已挂起。
    private var foregroundRestorePending = false
    /// 本轮批次是否已用 TurnOffData 转跳关数据：只有这种
    /// 应用内用户确认批次的恢复才允许转跳 TurnOnData；
    /// 前台恢复 / intent 批次永不自动补转跳（srv
    /// 2026-12-10 打开 App 跳快捷指令）。恢复未完成
    /// （后台打开 TurnOnData 失败 / 开数据未核实）时本标记
    /// 保留到回前台重试完成为止（P8-039）：批次终局那次
    /// 转跳多半在后台发出、打不开，若随终局一并清标记，
    /// 回前台重试就被误判无授权，数据停在关闭。
    private var batchUsedShortcutJump = false
    /// 本轮恢复是否已尝试过 TurnOnData 转跳：重试前先探针
    /// 核实，数据已被手动打开则清镜像不惊跳。
    private var shortcutRestoreJumpAttempted = false
    /// 自动续签药丸确认的一次性转跳授权到期时刻。
    private var shortcutJumpAuthorizationExpiry: Date?
    private var didBecomeActiveObserver: NSObjectProtocol?

    /// 关/开数据后的基础等待（秒，与 base 一致）。
    private let turnOffBaseDelay: TimeInterval
    private let turnOnBaseDelay: TimeInterval
    /// 开关后核实蜂窝接口消失 / 出现的有界轮询总时长（秒）。
    private let toggleVerificationTimeout: TimeInterval
    /// 核实轮询间隔（秒）。
    private let toggleVerificationPollInterval: TimeInterval

    public init(
        configuration: Configuration,
        provider: any LoopbackProvider,
        coordinator: CellularWorkflowCoordinator,
        networkProbe: any NetworkEnvironmentProbing = NWPathNetworkEnvironmentProbe(),
        shortcutOpener: ShortcutOpener? = nil,
        turnOffBaseDelay: TimeInterval = 1.0,
        turnOnBaseDelay: TimeInterval = 1.0,
        toggleVerificationTimeout: TimeInterval = 10.0,
        toggleVerificationPollInterval: TimeInterval = 0.5,
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.provider = provider
        self.networkProbe = networkProbe
        self.coordinator = coordinator
        self.shortcutOpener = shortcutOpener ?? { url in
            // `UIApplication.open` 在新 SDK 里是 async 签名，不能塞进
            // MainActor.run 的同步闭包；用 completion 版 + continuation。
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    UIApplication.shared.open(url, options: [:]) { success in
                        continuation.resume(returning: success)
                    }
                }
            }
        }
        self.turnOffBaseDelay = turnOffBaseDelay
        self.turnOnBaseDelay = turnOnBaseDelay
        self.toggleVerificationTimeout = toggleVerificationTimeout
        self.toggleVerificationPollInterval = toggleVerificationPollInterval
        self.logger = logger
    }

    deinit {
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
    }

    public var hasActiveWorkflowSession: Bool {
        // 只认四步工作流会话：Wi-Fi / unknown 分段会话
        // （intent 超时分段）不算，否则分段管线模式会被
        // 误判 workflowToggle 去请求开关数据。
        coordinator.hasActiveWorkflowSession
    }

    public func armShortcutJumpAuthorization() {
        lock.withLock {
            shortcutJumpAuthorizationExpiry = Date().addingTimeInterval(180)
        }
        logger.info("转跳授权已武装（自动续签药丸确认，一次性，180 秒内有效）", category: .refresh)
    }

    public func consumeShortcutJumpAuthorization() -> Bool {
        lock.withLock {
            guard let expiry = shortcutJumpAuthorizationExpiry else {
                return false
            }
            shortcutJumpAuthorizationExpiry = nil
            return Date() < expiry
        }
    }

    /// 环境结论：共享异步探测等首个 path 更新判定（约 2 秒
    /// 超时降级 unknown 并记日志），不再同步读
    /// `NWPathMonitor.currentPath` 快照——冷启动后台进程里
    /// 那是默认 unsatisfied，Wi-Fi 也会误判蜂窝。
    public func environment() async -> RefreshEnvironment {
        let result = await networkProbe.probeNetworkEnvironment()
        return RefreshEnvironment(
            networkKind: result.kind,
            hasActiveWorkflowSession: coordinator.hasActiveWorkflowSession
        )
    }

    // MARK: - 关数据

    /// 按模式关数据。返回 true = 关数据已确认（Continue 确认 /
    /// TurnOffData 打开成功 / 已关标记核实属实）且欠一次恢复；
    /// 确认后接口探针不匹配只告警不改结论（对齐一体版 LC：
    /// verifyToggle mismatch 只记 WARNING，管线继续，回环
    /// 探活失败才如实失败）。false = 本模式不需要开关
    /// （Wi-Fi 直刷 / 环境不可知），或关数据未确认（打开
    /// 失败 / 工作流超时 / 取消 / 无会话）。管线对开关模式
    /// 收到 false 必须整批不注入、逐应用记失败，并仍调用
    /// `turnOnDataIfNeeded` 恢复。
    public func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool {
        switch mode {
        case .directWiFi:
            logger.debug("Wi-Fi 直刷：跳过数据开关", category: .refresh)
            return false
        case .unknownNetwork:
            // 环境不可知：绝不转跳 TurnOffData（后台 intent 里
            // 乱转跳大概率失败）。管线在模式判定处已整批诚实
            // 失败，本分支只作防御，不打开任何快捷指令。
            logger.warning("网络环境不可知：不转跳开关数据", category: .refresh)
            return false
        case .workflowToggle, .shortcutJumps:
            break
        }

        // 本轮转跳批次开始：回前台恢复在此期间延后（见
        // restoreDataIfLeftOff 的 in-flight 守卫），批次恢复
        // turnOnDataIfNeeded 完成才解除。
        lock.withLock { batchToggleInFlight = true }

        // 已关标记（内存 / 持久化镜像）存在：先探测核实蜂窝
        // 接口是否真消失，不无日志短路。真消失才跳过开关；
        // 蜂窝仍在说明标记陈旧（上一轮恢复其实成功 / 数据被
        // 手动打开），清标记继续正常关数据；探测不可知则不
        // 猜，同样走正常关数据（对已关数据再关一次无害）。
        let alreadyOff = lock.withLock { didTurnOffData }
            || configuration.cellularRefreshDataTurnedOff
        if alreadyOff {
            switch await probeCellularPresence() {
            case .absent:
                logger.info(
                    "已关数据标记核实属实（蜂窝接口已消失），跳过重复关数据",
                    category: .refresh
                )
                // 本批仍是应用内用户确认的转跳批次、仍欠一次
                // TurnOnData 恢复：早退也必须置转跳标记，
                // 否则终局恢复被误判无授权不转跳（P8-039）。
                if mode == .shortcutJumps {
                    lock.withLock { batchUsedShortcutJump = true }
                }
                markDataTurnedOff()
                return true
            case .present:
                logger.warning(
                    "已关数据标记陈旧（蜂窝接口仍在），清标记后重新关数据",
                    category: .refresh
                )
                markDataRestored()
            case .unknown:
                logger.warning(
                    "已关数据标记无法核实（探测不可知），走正常关数据流程",
                    category: .refresh
                )
            }
        }

        switch mode {
        case .directWiFi, .unknownNetwork:
            return false
        case .workflowToggle:
            let outcome = await coordinator.requestToggleAndWait(desired: false)
            switch outcome {
            case .confirmed:
                markDataTurnedOff()
                await sleep(turnOffBaseDelay)
                // Continue 调用本身即确认（快捷指令已按纸条
                // 原生关数据后才 Continue）：探针不匹配只
                // 告警，管线继续注入，回环探活 / 注入真
                // 失败才如实失败（对齐一体版 LC）。
                await logToggleProbeMismatch(
                    desiredPresent: false, context: "workflow-off"
                )
                _ = await provider.isLoopbackReady(timeout: 2.0)
                return true
            case .cancelled:
                // 数据状态不明（快捷指令可能已关）：置镜像，
                // 使随后恢复真的发出开数据请求，不因镜像为
                // 假直接返回把数据留在关闭状态。
                markDataTurnedOff()
                logger.warning(
                    "工作流关数据等待被取消，数据状态不明，置镜像待恢复，不假装关成功",
                    category: .refresh
                )
                return false
            case .timedOut:
                markDataTurnedOff()
                logger.warning(
                    "工作流关数据确认超时，数据状态不明，置镜像待恢复，不回退打开 Shortcuts",
                    category: .refresh
                )
                return false
            case .noSession:
                markDataTurnedOff()
                logger.warning(
                    "工作流会话已消失，关数据未确认，数据状态不明，置镜像待恢复",
                    category: .refresh
                )
                return false
            }
        case .shortcutJumps:
            lock.withLock { batchUsedShortcutJump = true }
            let success = await openShortcut(
                name: configuration.turnOffDataShortcutName, fallback: "TurnOffData"
            )
            guard success else {
                // 转跳失败不静默吞：日志标明失败点在打开
                // TurnOffData（快捷指令缺失 / 名称不符 / 应用
                // 不在前台），管线据 false 整批不注入。打开
                // 失败说明数据未被关，不置镜像。
                logger.warning(
                    "TurnOffData 打开失败，蜂窝数据未关闭（检查快捷指令是否存在及名称设置）",
                    category: .refresh
                )
                return false
            }
            markDataTurnedOff()
            await sleep(turnOffBaseDelay)
            // 打开成功即确认（对齐一体版 LC turnOffData
            // IfNeeded：open 成功后只等基础延迟 + 回环就绪
            // 探针，不以接口存在性整批否决）：探针不匹配
            // 只告警，真失败由回环探活 / 注入如实报出。
            await logToggleProbeMismatch(
                desiredPresent: false, context: "shortcut-off"
            )
            _ = await provider.isLoopbackReady(timeout: 2.0)
            return true
        }
    }

    // MARK: - 开数据 / 恢复

    /// 批次恢复执行方：恢复本轮关掉的数据，并解除 in-flight
    /// 守卫（完成后回前台恢复路径才允许运行）。成功、失败、
    /// 取消路径都必须调用；无欠恢复时无操作。
    public func turnOnDataIfNeeded() async {
        defer {
            // 转跳标记只在恢复真正完成（镜像已清）时才清：
            // 终局转跳在后台打开失败 / 未核实时保留标记，
            // 回前台重试仍可转跳 TurnOnData（P8-039）。
            // 标记只由应用内确认批次置位，前台恢复本身
            // 永不置位，隔离语义不变。
            let stillOwed = lock.withLock { () -> Bool in
                batchToggleInFlight = false
                let owed = didTurnOffData
                    || configuration.cellularRefreshDataTurnedOff
                if !owed {
                    batchUsedShortcutJump = false
                    shortcutRestoreJumpAttempted = false
                }
                return owed && batchUsedShortcutJump
            }
            if stillOwed {
                logger.warning(
                    "恢复数据未完成，转跳授权保留待回前台重试 TurnOnData",
                    category: .refresh
                )
            }
        }
        await performTurnOn()
    }

    private func performTurnOn() async {
        let needsRestore = lock.withLock { didTurnOffData }
            || configuration.cellularRefreshDataTurnedOff
        guard needsRestore else { return }

        // 工作流模式：登记期望（开）并挂起等确认。正在取消收尾时不
        // 挂起——直接走打开链接的老办法，尽快恢复数据，兜底优先。
        if coordinator.hasActiveSession, !Task.isCancelled {
            let outcome = await coordinator.requestToggleAndWait(desired: true)
            switch outcome {
            case .confirmed:
                await sleep(turnOnBaseDelay)
                // 确认后核实蜂窝接口出现；仍无蜂窝（或探测
                // 不可知无法核实）不清镜像、挂回前台恢复，
                // 不误报已恢复。
                let verification = await verifyCellularPresence(
                    desiredPresent: true, context: "workflow-on"
                )
                if verification == .verified {
                    markDataRestored()
                } else {
                    logger.warning(
                        "工作流已确认开数据但蜂窝接口未核实出现（\(verification.rawValue)），镜像保留，回前台重试恢复",
                        category: .refresh
                    )
                    scheduleForegroundRestore()
                }
                return
            case .timedOut:
                logger.warning("工作流开数据确认超时，不回退打开 Shortcuts；镜像保留待恢复", category: .refresh)
                scheduleForegroundRestore()
                return
            case .cancelled, .noSession:
                break
            }
        }

        // 打开 App / intent 批次不自动补转跳（srv
        // 2026-12-10）：只有本轮已转跳关数据的应用内确认
        // 批次才转跳 TurnOnData 恢复；其余（前台恢复、
        // 工作流会话已消失、陈旧镜像）先探针核实——蜂窝
        // 接口在列说明数据其实开着，清陈旧镜像不跳；真
        // 关着 / 不可知保留镜像记日志，等下一次用户确认
        // 路径（应用内转跳 / 快捷指令循环）恢复，绝不因
        // 打开 App 自动跳快捷指令。
        let mayJump = lock.withLock { batchUsedShortcutJump }
        logger.info(
            "恢复数据判别：欠恢复=true，转跳授权=\(mayJump)（授权只来自本轮应用内确认转跳批次）",
            category: .refresh
        )
        guard mayJump else {
            switch await probeCellularPresence() {
            case .present:
                markDataRestored()
                logger.info(
                    "恢复核实：蜂窝接口在列，数据其实开着，清陈旧关数据镜像，不转跳",
                    category: .refresh
                )
            case .absent, .unknown:
                logger.warning(
                    "恢复核实：蜂窝数据可能仍关着且无转跳授权，不自动跳快捷指令，镜像保留待下一次用户确认恢复",
                    category: .refresh
                )
            }
            return
        }

        // 重试转跳（终局后台打开失败后回前台）先探针核实：
        // 数据已被手动打开则清镜像、不惊跳；仍关着 / 不可知
        // 才再转跳。首次终局转跳不探针，照常发出。
        let isRetry = lock.withLock { shortcutRestoreJumpAttempted }
        if isRetry, await probeCellularPresence() == .present {
            markDataRestored()
            logger.info(
                "恢复重试核实：蜂窝接口已在列，数据已恢复，清镜像不转跳",
                category: .refresh
            )
            return
        }
        lock.withLock { shortcutRestoreJumpAttempted = true }
        logger.info(
            "恢复数据：转跳 TurnOnData（\(isRetry ? "回前台重试" : "批次终局")）",
            category: .refresh
        )
        let success = await openShortcut(
            name: configuration.turnOnDataShortcutName, fallback: "TurnOnData"
        )
        await sleep(turnOnBaseDelay)
        if success {
            // URL 打开成功不等于数据真开：核实蜂窝接口出现
            // 才清镜像；未核实（仍无蜂窝 / 探测不可知）保留
            // 镜像并挂回前台恢复。
            let verification = await verifyCellularPresence(
                desiredPresent: true, context: "shortcut-on"
            )
            if verification == .verified {
                markDataRestored()
            } else {
                logger.warning(
                    "TurnOnData 已打开但蜂窝接口未核实出现（\(verification.rawValue)），镜像保留，回前台重试恢复",
                    category: .refresh
                )
                scheduleForegroundRestore()
            }
        } else {
            // 打开失败多半是应用在后台（TurnOffData 后 Shortcuts 在
            // 前台）。不把数据留在关闭状态：回前台重试一次，镜像
            // 保留，启动恢复也能兜底。
            logger.warning("TurnOnData 打开失败，回前台重试恢复", category: .refresh)
            scheduleForegroundRestore()
        }
    }

    /// 崩溃 / 回前台恢复：上一轮留下数据关闭状态时恢复一次。
    /// 本轮转跳批次进行中（已关数据、注入未完）不得抢先开
    /// 数据：延后挂起，等批次恢复完成后的下一次回前台再试
    /// （批次自身的 turnOnDataIfNeeded 本就会恢复）。
    public func restoreDataIfLeftOff() async {
        let needsRestore = lock.withLock { didTurnOffData }
            || configuration.cellularRefreshDataTurnedOff
        guard needsRestore else { return }
        // 原子认领：批次进行中延后；空闲则占位防并发恢复
        // 重复转跳，turnOnDataIfNeeded 完成时解除。
        let claimed = lock.withLock { () -> Bool in
            if batchToggleInFlight { return false }
            batchToggleInFlight = true
            return true
        }
        guard claimed else {
            logger.info(
                "本轮转跳批次进行中，回前台恢复延后，避免注入未完抢先开数据",
                category: .refresh
            )
            scheduleForegroundRestore()
            return
        }
        logger.info("上一轮留下蜂窝数据关闭状态，恢复一次", category: .refresh)
        await turnOnDataIfNeeded()
    }

    // MARK: - 蜂窝接口核实

    /// 一次探测对蜂窝接口存在性的结论。只看可用接口集合里
    /// 是否有 cellular：Wi-Fi + 蜂窝待命时 kind 为 wifi 但
    /// cellular 接口仍在列，关数据后该接口消失；纯蜂窝关
    /// 数据后 kind 为 unknown 但接口集合已无 cellular——
    /// 两者都以接口集合为准。拿不到快照（探测超时）才是
    /// unknown，不猜。
    enum CellularPresence: String {
        case present
        case absent
        case unknown
    }

    /// 有界轮询核实的结果。
    private enum ToggleVerification: String {
        /// 核实到期望状态（关后消失 / 开后出现）。
        case verified
        /// 轮询到期最后已知状态仍与期望相反。
        case contradicted
        /// 全程拿不到探测快照，无法核实（降级，不误判失败）。
        case unknown
    }

    /// 蜂窝接口在列但 path 已不 satisfied（无 Wi-Fi 在列）=
    /// 数据已关、接口消失滞后（快捷指令原生关数据后 VPN
    /// 隧道保活 pdp_ip0 在列，纯接口判据满窗口误杀整批，
    /// srv 2026-12-10 19:24 真机）。status 缺失时退回纯
    /// 接口判据，不猜。
    static func classifyPresence(
        _ result: NetworkEnvironmentProbeResult
    ) -> CellularPresence {
        guard !result.timedOut, let interfaceKinds = result.interfaceKinds else {
            return .unknown
        }
        guard interfaceKinds.contains(.cellular) else { return .absent }
        if !interfaceKinds.contains(.wifi),
           let status = result.pathStatus, status != "satisfied" {
            return .absent
        }
        return .present
    }

    private func classify(_ result: NetworkEnvironmentProbeResult) -> CellularPresence {
        Self.classifyPresence(result)
    }

    private func probeCellularPresence() async -> CellularPresence {
        classify(await networkProbe.probeNetworkEnvironment(timeout: 2.0))
    }

    /// 关数据确认后的单次探针（只记日志）：接口状态与期望
    /// 不符只告警，绝不改确认结论——确认以 Continue /
    /// 打开成功为准，探针判据（接口存在性）在 VPN 保活
    /// 接口时会误报，真失败由回环探活 / 注入如实报出。
    private func logToggleProbeMismatch(
        desiredPresent: Bool, context: String
    ) async {
        let presence = await probeCellularPresence()
        if presence != .unknown,
           (presence == .present) != desiredPresent {
            logger.warning(
                "开关探针[\(context)]不匹配：蜂窝接口\(presence == .present ? "仍在" : "未出现")，确认以 Continue / 打开成功为准，管线继续，回环探活真失败才如实失败",
                category: .refresh
            )
        } else {
            logger.debug(
                "开关探针[\(context)]：蜂窝接口状态 \(presence.rawValue)，与期望一致或不可知",
                category: .refresh
            )
        }
    }

    /// 开关后有界轮询探测（开数据恢复记账用）：核实到期望
    /// 状态立即返回；到期仍
    /// 与期望相反为 contradicted；全程探测不可知为 unknown
    /// 并记日志降级（调用方决定放行还是保留镜像）。
    private func verifyCellularPresence(
        desiredPresent: Bool, context: String
    ) async -> ToggleVerification {
        let deadline = Date().addingTimeInterval(toggleVerificationTimeout)
        var lastKnown: CellularPresence?
        var attempts = 0
        while true {
            attempts += 1
            let remaining = deadline.timeIntervalSinceNow
            let result = await networkProbe.probeNetworkEnvironment(
                timeout: max(0.1, min(2.0, remaining))
            )
            let presence = classify(result)
            if presence != .unknown {
                lastKnown = presence
                if (presence == .present) == desiredPresent {
                    logger.debug(
                        "开关核实[\(context)]通过：蜂窝接口\(desiredPresent ? "已出现" : "已消失")（第 \(attempts) 次探测）",
                        category: .refresh
                    )
                    return .verified
                }
            }
            if Date() >= deadline || Task.isCancelled { break }
            await sleep(min(
                toggleVerificationPollInterval,
                max(0, deadline.timeIntervalSinceNow)
            ))
        }
        guard let lastKnown else {
            logger.warning(
                "开关核实[\(context)]降级：探测全程不可知（\(attempts) 次均无快照），不误判开关失败",
                category: .refresh
            )
            return .unknown
        }
        logger.warning(
            "开关核实[\(context)]未通过：蜂窝接口仍\(lastKnown == .present ? "在" : "未出现")（\(attempts) 次探测）",
            category: .refresh
        )
        return .contradicted
    }

    // MARK: - 镜像与恢复挂起

    private func markDataTurnedOff() {
        lock.withLock { didTurnOffData = true }
        configuration.cellularRefreshDataTurnedOff = true
    }

    private func markDataRestored() {
        lock.withLock { didTurnOffData = false }
        configuration.cellularRefreshDataTurnedOff = false
    }

    private func scheduleForegroundRestore() {
        let shouldInstall = lock.withLock { () -> Bool in
            if foregroundRestorePending { return false }
            foregroundRestorePending = true
            return didBecomeActiveObserver == nil
        }
        guard shouldInstall else { return }
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let pending = self.lock.withLock { () -> Bool in
                let value = self.foregroundRestorePending
                self.foregroundRestorePending = false
                return value
            }
            guard pending else { return }
            // 走恢复路径（带 in-flight 守卫）：批次进行中
            // 延后，不抢先开数据；批次恢复执行方才是
            // turnOnDataIfNeeded 本身，不经此入口自锁。
            Task { await self.restoreDataIfLeftOff() }
        }
    }

    // MARK: - 快捷指令跳转

    /// 清洗快捷指令名（去控制字符/换行；空则用兜底名）。
    public static func sanitizeShortcutName(_ name: String, fallback: String) -> String {
        var sanitized = name.components(separatedBy: .controlCharacters).joined()
        sanitized = sanitized.replacingOccurrences(of: "\n", with: "")
        sanitized = sanitized.replacingOccurrences(of: "\r", with: "")
        sanitized = sanitized.trimmingCharacters(in: .whitespaces)
        return sanitized.isEmpty ? fallback : sanitized
    }

    /// `shortcuts://run-shortcut?name=...` URL。
    public static func shortcutURL(name: String, fallback: String) -> URL {
        let sanitized = sanitizeShortcutName(name, fallback: fallback)
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: sanitized)]
        return components.url ?? URL(string: "shortcuts://run-shortcut?name=\(fallback)")!
    }

    private func openShortcut(name: String, fallback: String) async -> Bool {
        let url = Self.shortcutURL(name: name, fallback: fallback)
        logger.debug("打开快捷指令：\(url.absoluteString)", category: .refresh)
        return await shortcutOpener(url)
    }

    private func sleep(_ delay: TimeInterval) async {
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}

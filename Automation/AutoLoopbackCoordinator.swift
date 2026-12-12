// AutoLoopbackCoordinator.swift
//
// 自动回环协调器：健康结论为「黄色」（回环未开、但配对文件与
// 网络条件满足，判定见 `AutoLoopbackDecision`）时，侧载入口
// 操作（刷新 / 导入 / 更新安装）先经开前判断，再决定是否
// 提示用户跳转单指令回环控制（文本参数「开回环」）：
//
// - 不需要跳（开关关 / 已健康 / 条件不满足）：直接执行原
//   操作，与未接本协调器时行为一致。
// - 蜂窝：不单独跳回环、直接执行原操作——原管线数据分支
//   （单指令关 / 开蜂窝）顺带开关回环，不做收尾关。
// - Wi-Fi / 未知且接口快照有 10.7.* 地址：回环已开（手动
//   开的也算），直接执行、不接管、不关。黄色判定说未就绪
//   但接口说已就绪时以接口为准（日志记明）。
// - 无 10.7 地址但有 utun* 接口：真连验证（注入的
//   isLoopbackReady，2 秒封顶、单飞）通则同上直接执行；
//   不通才提示确认。
// - 都不行：挂起原操作并置 `pendingPrompt`，UI 弹确认窗；
//   取消则丢弃挂起操作，不执行、不反复弹。确认后跳单指令
//   「开回环」，等回前台并轮询接口确认（10.7 接口出现，或
//   utun 出现且真连通）15 秒封顶；超时 / 打开失败诚实报错
//   （`showOpenFailedAlert`）且不执行原操作。成功记录本次
//   自己开（内存 + 持久化标记，标记在自装进程被替换后
//   存活供补关提示），执行原操作，收尾只在自己开时跳
//   「关回环」（分支内含重启代理，指令侧行为）并清标记。
// - 需下载入口（源内安装 / 更新）：确认后不立即跳，先执行
//   原操作（下载在管线内），安装管线设备请求前挂点触发
//   跳转（arm 机制，见 `openLoopbackBeforeSideloadDeviceInstall`）；
//   挂点未被调用（下载失败等）时 arm 清理、不跳不关。
// - 单指令名为空：确认后置 `showNameEmptyAlert` 告知未
//   配置，不执行原操作（不拿空名乱跳）。
// - 自重装补关：新进程启动 / 回前台检查持久化标记，存在
//   且回环接口仍在则弹确认提示补关（同进程只弹一次），
//   不自动无确认跳转。
//
// 回前台检测：跳转前先装观察者，只有观察到应用离开前台
// （willResignActive / didEnterBackground）之后的
// didBecomeActive 才算「用户回来了」，避免打开快捷指令瞬间
// 的前台通知误判返回、原操作在后台抢跑；另加最小间隔防抖，
// 防抖窗口内回前台则窗口结束时复查应用状态再放行，不挂死。

import Foundation
import UIKit

/// 自动回环协调器（`@MainActor`，UI 经 environmentObject 读取
/// `pendingPrompt` 等呈现状态弹确认窗与提示窗）。
@MainActor
public final class AutoLoopbackCoordinator: ObservableObject {

    /// 打开快捷指令的执行方（生产走 UIApplication；测试注入
    /// 替身，与 `CellularDataToggleManager.ShortcutOpener` 同款）。
    public typealias ShortcutOpener = @Sendable (URL) async -> Bool
    /// 接口快照提供方（生产真读 getifaddrs；测试注入替身）。
    public typealias InterfaceSnapshotProvider =
        @Sendable () -> LoopbackInterfaceSnapshot
    /// 回环真连验证（生产走 provider.isLoopbackReady；参数为
    /// 超时秒数，测试注入替身）。
    public typealias LoopbackReadyProbe =
        @Sendable (TimeInterval) async -> Bool

    /// 是否等待用户确认跳转（UI 据此弹 autoLoopback 提示窗）。
    @Published public var pendingPrompt: Bool = false
    /// 单指令名为空的提示是否呈现（UI 弹空名窗）。
    @Published public var showNameEmptyAlert: Bool = false
    /// 开回环跳转失败（打开失败 / 轮询确认超时）的提示是否
    /// 呈现；呈现时原操作未执行（推迟路径下设备请求未发）。
    @Published public var showOpenFailedAlert: Bool = false
    /// 自重装后补关回环的确认提示是否呈现。
    @Published public var showLeftoverClosePrompt: Bool = false

    private let configuration: Configuration
    private let shortcutOpener: ShortcutOpener
    private let interfaceSnapshotProvider: InterfaceSnapshotProvider
    private let loopbackReadyProbe: LoopbackReadyProbe
    private let logger: UnifiedLogger

    /// 跳转打开后、回前台放行前的最小间隔（秒）：防打开瞬间
    /// 的前台通知误判返回；窗口内真回前台会在窗口结束复查
    /// 放行，不丢返回事件。
    private let foregroundReturnDebounce: TimeInterval
    /// 跳开回环后轮询接口确认的总时长封顶（秒）。
    private let openConfirmationTimeout: TimeInterval
    /// 轮询接口确认的间隔（秒）。
    private let openConfirmationPollInterval: TimeInterval
    /// 真连验证的超时封顶（秒）。
    private let readyProbeTimeout: TimeInterval
    /// 测试替身：非 nil 时以它替代真回前台等待（生产为 nil，
    /// 走 `ForegroundReturnWaiter`）。
    private let foregroundReturnWaiterOverride:
        (@Sendable () async -> Void)?

    /// 挂起等待确认 / 跳转执行的原操作；nil 表示无挂起。
    private var pendingAction: (() async -> Void)?
    /// 挂起操作对应的配置（执行入口传入，确认时读单指令名
    /// 以它为准；未挂起时用 init 注入的配置）。
    private var pendingConfiguration: Configuration?
    /// 挂起操作是否推迟开回环到安装管线设备请求前。
    private var pendingDeferOpen: Bool = false
    /// 一次跳转流程进行中（已确认、等回前台 / 执行原操作 /
    /// 收尾）：期间新的需要跳的操作不叠加挂起，避免两次跳转
    /// 与两份原操作交错。
    private var jumpInFlight: Bool = false
    /// 本次流程的回环是否由本应用跳开（收尾只关自己开的）。
    private var openedByAppThisFlow: Bool = false
    /// 推迟路径已确认、等安装管线挂点触发的配置；挂点消费
    /// 后或原操作完成（挂点未被调用）时清掉。
    private var armedDeferConfiguration: Configuration?
    /// 真连验证单飞任务：并发验证共用同一任务，不重复探活。
    private var readyProbeInFlight: Task<Bool, Never>?
    /// 补关提示本进程是否已弹过（取消后同进程不反复弹，
    /// 标记保留，下次启动 / 回前台新进程再提示）。
    private var leftoverPromptShownThisProcess: Bool = false

    public init(
        configuration: Configuration = Configuration(),
        shortcutOpener: ShortcutOpener? = nil,
        interfaceSnapshotProvider: InterfaceSnapshotProvider? = nil,
        loopbackReadyProbe: LoopbackReadyProbe? = nil,
        foregroundReturnDebounce: TimeInterval = 0.8,
        openConfirmationTimeout: TimeInterval = 15,
        openConfirmationPollInterval: TimeInterval = 0.5,
        readyProbeTimeout: TimeInterval = 2,
        foregroundReturnWaiterOverride:
            (@Sendable () async -> Void)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.shortcutOpener = shortcutOpener ?? { url in
            // 与 CellularDataToggleManager 同款：completion 版
            // UIApplication.open + continuation（async 版不能塞
            // 进 MainActor.run 的同步闭包）。
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    UIApplication.shared.open(url, options: [:]) { success in
                        continuation.resume(returning: success)
                    }
                }
            }
        }
        self.interfaceSnapshotProvider = interfaceSnapshotProvider ?? {
            LoopbackInterfaceProbe.currentSnapshot()
        }
        // 未注入真连验证时不假定就绪：utun 在列也走提示流程
        // （DependencyContainer 生产接线注入 provider 探活）。
        self.loopbackReadyProbe = loopbackReadyProbe ?? { _ in false }
        self.foregroundReturnDebounce = foregroundReturnDebounce
        self.openConfirmationTimeout = openConfirmationTimeout
        self.openConfirmationPollInterval = openConfirmationPollInterval
        self.readyProbeTimeout = readyProbeTimeout
        self.foregroundReturnWaiterOverride = foregroundReturnWaiterOverride
        self.logger = logger
    }

    /// 入口包裹：不需要跳直接执行原操作；需要跳先经开前
    /// 判断（蜂窝 / 接口已就绪直接执行不接管），都不行才
    /// 挂起并置 `pendingPrompt` 等 UI 确认（本函数随即返回，
    /// 原操作在用户确认、跳转确认后才执行）。
    /// `deferOpenUntilDeviceInstall` 为真（源内安装 / 更新等
    /// 需下载入口）时确认后不立即跳，先执行原操作，安装
    /// 管线设备请求前挂点再触发跳转。
    public func performWithLoopbackIfNeeded(
        enabled: Bool,
        inputs: AutoLoopbackInputs,
        configuration: Configuration,
        deferOpenUntilDeviceInstall: Bool = false,
        action: @escaping () async -> Void
    ) async {
        guard AutoLoopbackDecision.needsLoopbackJump(
            enabled: enabled, inputs: inputs
        ) else {
            await action()
            return
        }
        guard pendingAction == nil, !jumpInFlight else {
            // 已有确认窗挂起或跳转进行中：不叠加第二份挂起
            // 操作（确认窗本身模态，正常点不到第二个入口；
            // 此处防御重复触发把先挂起的操作冲掉）。
            logger.warning(
                "自动回环已有挂起操作，忽略重复触发",
                category: .refresh
            )
            return
        }
        // 开前判断：蜂窝不单独跳（数据分支顺带开关回环）。
        if inputs.networkKind == .cellular {
            logger.info(
                "自动回环：蜂窝网络，不单独跳回环，数据分支顺带开关，直接执行原操作",
                category: .refresh
            )
            await action()
            return
        }
        // Wi-Fi / 未知：接口快照判断。黄色判定说回环未就绪
        // 但接口 / 真连说已就绪时以接口 / 真连为准不跳，
        // 手动开的回环不接管、不关。
        switch LoopbackInterfaceProbe.classify(
            interfaceSnapshotProvider()
        ) {
        case .loopbackAddress:
            logger.info(
                "自动回环：黄色判定未就绪但接口已有 10.7 地址，以接口为准不跳、不接管，直接执行原操作",
                category: .refresh
            )
            await action()
            return
        case .tunnelOnly:
            if await verifyLoopbackReady() {
                logger.info(
                    "自动回环：黄色判定未就绪但 utun 接口真连验证通过，以真连为准不跳、不接管，直接执行原操作",
                    category: .refresh
                )
                await action()
                return
            }
            logger.info(
                "自动回环：utun 接口在列但真连验证未通过，走提示确认跳转",
                category: .refresh
            )
        case .none:
            break
        }
        pendingAction = action
        pendingConfiguration = configuration
        pendingDeferOpen = deferOpenUntilDeviceInstall
        pendingPrompt = true
        logger.info(
            "自动回环：黄色状态且回环接口未就绪，等待用户确认跳转开回环",
            category: .refresh
        )
    }

    /// 用户确认跳转：清提示，校验单指令名后跳开回环并轮询
    /// 确认，等回前台执行原操作，最后只在自己开时跳关回环
    /// 收尾。推迟路径确认后先执行原操作，挂点触发跳转。
    /// 无挂起操作时幂等无操作（弹窗收起回调可能重复触发）。
    public func confirmPrompt() async {
        guard pendingPrompt, let action = pendingAction else { return }
        let configuration = pendingConfiguration ?? self.configuration
        let deferOpen = pendingDeferOpen
        pendingPrompt = false
        pendingAction = nil
        pendingConfiguration = nil
        pendingDeferOpen = false

        guard LoopbackControlShortcut.sanitizedName(
            configuration.loopbackControlShortcutName
        ) != nil else {
            // 单指令名被清空：明确告知，不执行原操作
            //（执行了也会因回环未开失败，只会多一层误导）。
            logger.warning(
                "自动回环：单指令名为空，未跳转、未执行原操作",
                category: .refresh
            )
            showNameEmptyAlert = true
            return
        }

        jumpInFlight = true
        openedByAppThisFlow = false
        defer {
            jumpInFlight = false
            openedByAppThisFlow = false
            armedDeferConfiguration = nil
        }

        if deferOpen {
            // 需下载入口：先武装挂点再执行原操作（下载在
            // 管线内），设备请求前挂点触发跳开回环；挂点
            // 未被调用（下载失败等）则不跳不关，arm 随
            // defer 清理。
            armedDeferConfiguration = configuration
            logger.info(
                "自动回环：已确认，推迟开回环到安装管线设备请求前",
                category: .refresh
            )
            await action()
            if armedDeferConfiguration != nil {
                logger.info(
                    "自动回环：挂点未被调用（下载未走到设备请求），不跳不关",
                    category: .refresh
                )
            }
            await performFinishShortcut(configuration: configuration)
            return
        }

        guard await openLoopbackAndConfirm(
            configuration: configuration
        ) else {
            showOpenFailedAlert = true
            return
        }
        await action()
        await performFinishShortcut(configuration: configuration)
    }

    /// 用户取消确认（只认取消按钮）：清提示与挂起操作，
    /// 不执行。已确认进入跳转流程后（`pendingPrompt` 已清）
    /// 调用为无操作，不得误杀在途跳转。
    public func cancelPrompt() {
        guard pendingPrompt else { return }
        pendingPrompt = false
        pendingAction = nil
        pendingConfiguration = nil
        pendingDeferOpen = false
        logger.info(
            "自动回环：用户取消跳转，原操作未执行",
            category: .refresh
        )
    }

    // MARK: - 下载推迟挂点

    /// 安装管线设备请求前挂点（DependencyContainer 接到
    /// `InstallationServiceImpl.beforeSideloadDeviceInstall`）：
    /// 已 arm 时执行跳开回环 + 等回前台 + 轮询确认（确认窗
    /// 已在入口确认过，不再弹）；未 arm（非推迟入口 / 已
    /// 消费）无操作。跳转 / 确认失败抛错，管线诚实失败、
    /// 不发设备请求。
    public func openLoopbackBeforeSideloadDeviceInstall() async throws {
        guard let configuration = armedDeferConfiguration else {
            return
        }
        armedDeferConfiguration = nil
        guard await openLoopbackAndConfirm(
            configuration: configuration
        ) else {
            showOpenFailedAlert = true
            throw AppError.network(
                reason: LocalizedText.string(
                    "autoLoopback.open.failed.message"
                )
            )
        }
    }

    // MARK: - 自重装补关

    /// 新进程启动 / 回前台时检查补关：持久化标记存在（上次
    /// 由本应用开的回环未关，自装进程被替换后标记存活）且
    /// 回环接口仍在，弹确认提示补关；接口已不在说明回环
    /// 已关，清陈旧标记不弹。不自动无确认跳转；同进程只
    /// 弹一次（取消保留标记，下次新进程再提示）。
    public func checkLeftoverLoopbackOnForeground() {
        guard configuration.autoLoopbackOpenedByApp,
              !leftoverPromptShownThisProcess,
              !jumpInFlight, !pendingPrompt,
              armedDeferConfiguration == nil
        else { return }
        let presence = LoopbackInterfaceProbe.classify(
            interfaceSnapshotProvider()
        )
        guard presence != .none else {
            configuration.autoLoopbackOpenedByApp = false
            logger.info(
                "自动回环：补关标记存在但回环接口已不在，清陈旧标记",
                category: .refresh
            )
            return
        }
        leftoverPromptShownThisProcess = true
        showLeftoverClosePrompt = true
        logger.info(
            "自动回环：检测到上次由本应用开启未关的回环，提示补关",
            category: .refresh
        )
    }

    /// 用户确认补关：按设置「完成后」跳单指令「关回环」
    /// 或「关回环开代理」，打开成功清标记；
    /// 打开失败保留标记（下次新进程再提示），只记日志。
    public func confirmLeftoverClose() async {
        guard showLeftoverClosePrompt else { return }
        showLeftoverClosePrompt = false
        let finishAction = AutoLoopbackFinishAction.parse(
            rawValue: configuration.autoLoopbackFinishAction
        )
        let opened = await openControlShortcut(
            action: finishAction.controlAction,
            configuration: configuration
        )
        if opened {
            configuration.autoLoopbackOpenedByApp = false
            logger.info(
                "自动回环：已跳转单指令补关（\(finishAction.rawValue)），清标记",
                category: .refresh
            )
        } else {
            logger.warning(
                "自动回环：补关跳转打开失败，标记保留待下次提示",
                category: .refresh
            )
        }
    }

    /// 用户取消补关：保留标记，同进程不反复弹。
    public func cancelLeftoverClose() {
        guard showLeftoverClosePrompt else { return }
        showLeftoverClosePrompt = false
        logger.info(
            "自动回环：用户取消补关，标记保留",
            category: .refresh
        )
    }

    // MARK: - 开回环跳转与确认

    /// 跳单指令「开回环」、等回前台、轮询接口确认。成功
    /// 记录本次自己开（内存 + 持久化标记）返回 true；打开
    /// 失败 / 轮询超时返回 false（调用方诚实报错、不执行
    /// 原操作 / 不发设备请求）。
    private func openLoopbackAndConfirm(
        configuration: Configuration
    ) async -> Bool {
        // 先装回前台观察者再跳转：离开前台事件可能紧随打开
        // 到达，装晚了会错过、把真返回误判成未离开而挂死。
        let returnWaiter = foregroundReturnWaiterOverride == nil
            ? ForegroundReturnWaiter(debounce: foregroundReturnDebounce)
            : nil
        returnWaiter?.install()
        let openedAt = Date()
        let opened = await openControlShortcut(
            action: .openLoopback, configuration: configuration
        )
        guard opened else {
            returnWaiter?.cancel()
            logger.warning(
                "自动回环：单指令开回环打开失败，未执行原操作",
                category: .refresh
            )
            return false
        }
        logger.info(
            "自动回环：已跳转单指令开回环，等待回前台",
            category: .refresh
        )
        if let foregroundReturnWaiterOverride {
            await foregroundReturnWaiterOverride()
        } else if let returnWaiter {
            await returnWaiter.waitForReturn(openedAt: openedAt)
        }
        logger.info(
            "自动回环：已回前台，轮询接口确认回环开启",
            category: .refresh
        )
        guard await pollLoopbackOpen() else {
            logger.warning(
                "自动回环：轮询接口确认超时（\(Int(openConfirmationTimeout)) 秒），回环未确认开启，未执行原操作",
                category: .refresh
            )
            return false
        }
        openedByAppThisFlow = true
        configuration.autoLoopbackOpenedByApp = true
        logger.info(
            "自动回环：回环已确认开启（本次由本应用开启），执行原操作",
            category: .refresh
        )
        return true
    }

    /// 轮询接口确认回环开启：10.7 接口出现，或 utun 出现
    /// 且真连通，即成功；总时长封顶超时返回 false。
    private func pollLoopbackOpen() async -> Bool {
        let deadline = Date().addingTimeInterval(openConfirmationTimeout)
        while true {
            switch LoopbackInterfaceProbe.classify(
                interfaceSnapshotProvider()
            ) {
            case .loopbackAddress:
                return true
            case .tunnelOnly:
                if await verifyLoopbackReady() {
                    return true
                }
            case .none:
                break
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return false }
            try? await Task.sleep(
                nanoseconds: UInt64(
                    min(openConfirmationPollInterval, remaining)
                        * 1_000_000_000
                )
            )
        }
    }

    /// 真连验证（单飞、超时封顶）：并发调用共用同一探活
    /// 任务，不重复验证。
    private func verifyLoopbackReady() async -> Bool {
        if let readyProbeInFlight {
            return await readyProbeInFlight.value
        }
        let probe = loopbackReadyProbe
        let timeout = readyProbeTimeout
        let task = Task { await probe(timeout) }
        readyProbeInFlight = task
        let result = await task.value
        // 只有创建者清单飞引用（并发调用走上方早退共用
        // 同一任务）；MainActor 上此段同步执行，无竞态。
        readyProbeInFlight = nil
        return result
    }

    // MARK: - 收尾

    /// 原操作完成后的收尾跳转：只在本次由本应用开回环时
    /// 跳单指令收尾，按设置「完成后」发「关回环」或「关
    /// 回环开代理」（关回环后自动打开代理 VPN，指令侧
    /// 行为，App 只发参数），打开成功清持久化标记；打开
    /// 失败保留标记供补关提示。手动开的回环不接管、不关，
    /// 不发收尾。不等回前台——收尾跳转把用户带去快捷指令
    /// 即结束本流程。
    private func performFinishShortcut(
        configuration: Configuration
    ) async {
        guard openedByAppThisFlow else {
            logger.debug(
                "自动回环：本次回环非本应用开启，不做收尾关",
                category: .refresh
            )
            return
        }
        let finishAction = AutoLoopbackFinishAction.parse(
            rawValue: configuration.autoLoopbackFinishAction
        )
        let opened = await openControlShortcut(
            action: finishAction.controlAction,
            configuration: configuration
        )
        if opened {
            configuration.autoLoopbackOpenedByApp = false
            logger.info(
                "自动回环：已跳转单指令收尾（\(finishAction.rawValue)），清标记",
                category: .refresh
            )
        } else {
            logger.warning(
                "自动回环：单指令关回环打开失败，标记保留待补关提示",
                category: .refresh
            )
        }
    }

    private func openControlShortcut(
        action: LoopbackControlAction,
        configuration: Configuration
    ) async -> Bool {
        guard let url = LoopbackControlShortcut.url(
            shortcutName: configuration.loopbackControlShortcutName,
            action: action
        ) else {
            return false
        }
        logger.debug(
            "自动回环打开快捷指令：\(url.absoluteString)",
            category: .refresh
        )
        return await shortcutOpener(url)
    }
}

/// 等待「离开前台后又回前台」的一次性等待器。
///
/// 判据：先观察到 willResignActive / didEnterBackground（真
/// 离开），其后的 didBecomeActive 才放行——打开快捷指令瞬间
/// 若有前台通知（弹窗收起等）不会误判返回。另加防抖：距
/// 打开不足 `debounce` 秒的回前台先不放行，窗口结束时复查
/// 应用是否仍在前台，是则放行（真快速返回不挂死），否则
/// 继续等下一次 didBecomeActive。
@MainActor
private final class ForegroundReturnWaiter {
    private let debounce: TimeInterval
    private var observers: [NSObjectProtocol] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var leftForeground = false
    private var openedAt: Date?
    private var finished = false

    init(debounce: TimeInterval) {
        self.debounce = debounce
    }

    /// 跳转打开前安装观察者（离开事件可能紧随打开到达）。
    func install() {
        let center = NotificationCenter.default
        for name in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
        ] {
            observers.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.leftForeground = true
                }
            })
        }
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleBecomeActive()
            }
        })
    }

    /// 等待回前台；`openedAt` 为跳转打开时刻（防抖起算点）。
    func waitForReturn(openedAt: Date) async {
        self.openedAt = openedAt
        // 打开与等待之间用户可能已快速返回（离开 + 回前台都
        // 已发生）：此时应用在前台且离开标记已置，直接走
        // 防抖复查放行，不等一个不会再来的通知。
        if leftForeground,
           UIApplication.shared.applicationState == .active {
            await waitOutDebounce()
            finish()
            return
        }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            // continuation 装上前若已放行（finished），立即续上，
            // 不挂死。
            if finished {
                self.continuation = nil
                continuation.resume()
            }
        }
    }

    /// 打开失败等场景放弃等待：拆观察者、放行挂起等待。
    func cancel() {
        finish()
    }

    private func handleBecomeActive() {
        guard !finished, leftForeground else {
            // 未离开过前台的 didBecomeActive（打开瞬间 / 弹窗
            // 收起）不是返回，忽略。
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.waitOutDebounce()
            // 防抖窗口内若又离开前台（应用不在 active），
            // 这次不算返回，继续等下一次 didBecomeActive。
            guard UIApplication.shared.applicationState == .active
            else { return }
            self.finish()
        }
    }

    private func waitOutDebounce() async {
        guard let openedAt else { return }
        let remaining = debounce - Date().timeIntervalSince(openedAt)
        guard remaining > 0 else { return }
        try? await Task.sleep(
            nanoseconds: UInt64(remaining * 1_000_000_000)
        )
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        continuation?.resume()
        continuation = nil
    }
}

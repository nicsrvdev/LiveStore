// AutoLoopbackCoordinator.swift
//
// 自动回环协调器：健康结论为「黄色」（回环未开、但配对文件与
// 网络条件满足，判定见 `AutoLoopbackDecision`）时，侧载入口
// 操作（刷新 / 导入 / 更新安装）执行前先提示用户，确认后经
// shortcuts://run-shortcut 跳转用户配置的「开回环」快捷指令，
// 等用户回前台再执行原操作，完成后按收尾设置跳转「关回环」
// 或「开代理」快捷指令。
//
// - 不需要跳（开关关 / 已健康 / 条件不满足）：直接执行原操作，
//   与未接本协调器时行为一致。
// - 需要跳：挂起原操作并置 `pendingPrompt`，由 UI 弹确认窗；
//   取消则丢弃挂起操作，不执行、不反复弹。
// - 「开回环」快捷指令名为空：确认后置 `showNameEmptyAlert`
//   告知未配置，不执行原操作（不拿空名乱跳）。
// - 收尾快捷指令名为空：跳过并记日志，不弹阻塞窗——原操作
//   已经完成，收尾缺失不该把用户堵在弹窗前。
// - 蜂窝下原刷新管线自带 TurnOffData / TurnOnData 转跳，本
//   协调器只负责回环开/关与代理开的跳转，不另加数据开关。
//
// 回前台检测：跳转前先装观察者，只有观察到应用离开前台
// （willResignActive / didEnterBackground）之后的
// didBecomeActive 才算「用户回来了」，避免打开快捷指令瞬间
// 的前台通知误判返回、原操作在后台抢跑；另加最小间隔防抖，
// 防抖窗口内回前台则窗口结束时复查应用状态再放行，不挂死。

import Foundation
import UIKit

/// 自动回环协调器（`@MainActor`，UI 经 environmentObject 读取
/// `pendingPrompt` / `showNameEmptyAlert` 弹确认窗与空名提示）。
@MainActor
public final class AutoLoopbackCoordinator: ObservableObject {

    /// 打开快捷指令的执行方（生产走 UIApplication；测试注入
    /// 替身，与 `CellularDataToggleManager.ShortcutOpener` 同款）。
    public typealias ShortcutOpener = @Sendable (URL) async -> Bool

    /// 是否等待用户确认跳转（UI 据此弹 autoLoopback 提示窗）。
    @Published public var pendingPrompt: Bool = false
    /// 「开回环」快捷指令名为空的提示是否呈现（UI 弹空名窗）。
    @Published public var showNameEmptyAlert: Bool = false

    private let configuration: Configuration
    private let shortcutOpener: ShortcutOpener
    private let logger: UnifiedLogger

    /// 跳转打开后、回前台放行前的最小间隔（秒）：防打开瞬间
    /// 的前台通知误判返回；窗口内真回前台会在窗口结束复查
    /// 放行，不丢返回事件。
    private let foregroundReturnDebounce: TimeInterval

    /// 挂起等待确认 / 跳转执行的原操作；nil 表示无挂起。
    private var pendingAction: (() async -> Void)?
    /// 挂起操作对应的配置（执行入口传入，确认时读快捷指令名
    /// 与收尾设置以它为准；未挂起时用 init 注入的配置）。
    private var pendingConfiguration: Configuration?
    /// 一次跳转流程进行中（已确认、等回前台 / 执行原操作 /
    /// 收尾）：期间新的需要跳的操作不叠加挂起，避免两次跳转
    /// 与两份原操作交错。
    private var jumpInFlight: Bool = false

    public init(
        configuration: Configuration = Configuration(),
        shortcutOpener: ShortcutOpener? = nil,
        foregroundReturnDebounce: TimeInterval = 0.8,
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
        self.foregroundReturnDebounce = foregroundReturnDebounce
        self.logger = logger
    }

    /// 入口包裹：不需要跳直接执行原操作；需要跳则挂起并置
    /// `pendingPrompt` 等 UI 确认（本函数随即返回，原操作在
    /// 用户确认、跳转回前台后才执行）。
    public func performWithLoopbackIfNeeded(
        enabled: Bool,
        inputs: AutoLoopbackInputs,
        configuration: Configuration,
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
        pendingAction = action
        pendingConfiguration = configuration
        pendingPrompt = true
        logger.info(
            "自动回环：黄色状态，等待用户确认跳转开回环",
            category: .refresh
        )
    }

    /// 用户确认跳转：清提示，校验「开回环」名后跳转，等回
    /// 前台执行原操作，最后执行收尾快捷指令。无挂起操作时
    /// 幂等无操作（弹窗收起回调可能重复触发）。
    public func confirmPrompt() async {
        guard pendingPrompt, let action = pendingAction else { return }
        let configuration = pendingConfiguration ?? self.configuration
        pendingPrompt = false
        pendingAction = nil
        pendingConfiguration = nil

        let loopbackOnName = CellularDataToggleManager
            .sanitizeShortcutName(
                configuration.loopbackOnShortcutName, fallback: ""
            )
        guard !loopbackOnName.isEmpty else {
            // 未配置开回环快捷指令：明确告知，不执行原操作
            //（执行了也会因回环未开失败，只会多一层误导）。
            logger.warning(
                "自动回环：开回环快捷指令名为空，未跳转、未执行原操作",
                category: .refresh
            )
            showNameEmptyAlert = true
            return
        }

        jumpInFlight = true
        defer { jumpInFlight = false }

        // 先装回前台观察者再跳转：离开前台事件可能紧随打开
        // 到达，装晚了会错过、把真返回误判成未离开而挂死。
        let returnWaiter = ForegroundReturnWaiter(
            debounce: foregroundReturnDebounce
        )
        returnWaiter.install()
        let openedAt = Date()
        let opened = await openShortcut(name: loopbackOnName)
        if opened {
            logger.info(
                "自动回环：已跳转开回环快捷指令，等待回前台",
                category: .refresh
            )
            await returnWaiter.waitForReturn(openedAt: openedAt)
            logger.info(
                "自动回环：已回前台，执行原操作",
                category: .refresh
            )
        } else {
            // 打开失败（快捷指令应用不可达等）：不等一个不会
            // 发生的离开/返回，记日志后照常执行原操作——原
            // 管线会如实报回环不可达，不在此静默吞掉操作。
            returnWaiter.cancel()
            logger.warning(
                "自动回环：开回环快捷指令打开失败，直接执行原操作",
                category: .refresh
            )
        }

        await action()
        await performFinishShortcut(configuration: configuration)
    }

    /// 用户取消确认：清提示与挂起操作，不执行。已确认进入
    /// 跳转流程后（`pendingPrompt` 已清）调用为无操作——弹窗
    /// 收起时绑定回写 false 会走到这里，不得误杀在途跳转。
    public func cancelPrompt() {
        guard pendingPrompt else { return }
        pendingPrompt = false
        pendingAction = nil
        pendingConfiguration = nil
        logger.info(
            "自动回环：用户取消跳转，原操作未执行",
            category: .refresh
        )
    }

    // MARK: - 收尾

    /// 原操作完成后的收尾跳转：按 `autoLoopbackFinishAction`
    /// 选「关回环」或「开代理」快捷指令名；空名跳过记日志、
    /// 不弹阻塞窗；打开结果只记日志，不回滚已完成的原操作。
    /// 不等回前台——收尾跳转把用户带去快捷指令即结束本流程。
    private func performFinishShortcut(
        configuration: Configuration
    ) async {
        let finishAction = AutoLoopbackFinishAction.parse(
            rawValue: configuration.autoLoopbackFinishAction
        )
        let rawName: String
        switch finishAction {
        case .closeLoopback:
            rawName = configuration.loopbackOffShortcutName
        case .openProxy:
            rawName = configuration.proxyOnShortcutName
        }
        let name = CellularDataToggleManager.sanitizeShortcutName(
            rawName, fallback: ""
        )
        guard !name.isEmpty else {
            logger.info(
                "自动回环：收尾快捷指令名为空（\(finishAction.rawValue)），跳过收尾跳转",
                category: .refresh
            )
            return
        }
        let opened = await openShortcut(name: name)
        if opened {
            logger.info(
                "自动回环：已跳转收尾快捷指令（\(finishAction.rawValue)）",
                category: .refresh
            )
        } else {
            logger.warning(
                "自动回环：收尾快捷指令打开失败（\(finishAction.rawValue)）",
                category: .refresh
            )
        }
    }

    private func openShortcut(name: String) async -> Bool {
        // 名称已清洗且非空；fallback 传清洗后名称本身，
        // shortcutURL 内部再清洗一次结果不变。
        let url = CellularDataToggleManager.shortcutURL(
            name: name, fallback: name
        )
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

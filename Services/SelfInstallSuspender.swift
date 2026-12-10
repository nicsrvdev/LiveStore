// SelfInstallSuspender.swift — LiveStore P8-036
//
// 自装（用 LiveStore 更新 LiveStore 本身）挂起处理，对齐原版
// SideStore：安装请求发出前先停保活后台服务、beginBackgroundTask
// 保进程，再延时 0.5 秒把自己挂起到桌面（UIApplication 的
// suspend），让 minimuxer installIpa 的等待在后台等系统 Complete。
// 前台不挂起时系统安装会卡在安装阶段，直到用户手动上划回桌面
// 才继续（P8-036 真机报告）。
//
// 武装时机由 InstallationServiceImpl 控制：IPA 先经 AFC 上传到
// 设备（前台，耗时不可控），上传完成后才武装、再发安装请求，
// 与原版 sendApp 在前、武装只覆盖 install 等待一致；background
// task 的有限窗口不被上传耗时吃掉。
//
// 本层不硬引用 App / Runtime 类型：停 / 恢复保活经注入闭包由
// DI 接到 CZFHostKeepAlive；UIKit 挂起实现在本文件（同
// IdleTimeoutGuard 的 Services 层 UIKit 用法），可注入 fake 单测。

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 自装判定（纯函数，可单测）。
///
/// 证据（签名管线实际形态）：`installSideloaded` 收到的 bundleID
/// 是签名后 IPA 元数据的 CFBundleIdentifier——签名适配器签名前
/// 把主包 ID 改写为描述文件的重签 ID（原始 ID + "." + 团队 ID，
/// 或门户已注册时复用的原始 ID，见 ResignedAppIDResolver 与
/// rewriteBundleIdentifiersForSigning）。宿主 Bundle.main 的 ID
/// 同理，可能是原始 ID（com.livestore.app）或带团队后缀的重签
/// ID（com.livestore.app.ABCDE12345）。因此判定：相等（大小写
/// 不敏感）为自装；或一方是另一方加单个团队后缀组件（恰好
/// 10 位字母数字——Apple 团队 ID 形态）也算自装。
///
/// 扩展 ID 不得误判：.LiveProcess（11 位）/ .LiveStoreWidget
/// （15 位）等扩展后缀不是 10 位团队 ID 形态，且已知扩展后缀
/// 另有名单兜底；多段后缀（如 .TEAMID.widget）余段含点，
/// 不算。普通第三方应用与宿主 ID 无上述关系，绝不触发。
public enum SelfInstallDetection {

    /// 已知扩展后缀（小写）：即使形态接近团队 ID 也不算自装。
    private static let knownExtensionSuffixes: Set<String> = [
        "liveprocess", "livestorewidget", "widget", "widgets",
        "livewidget", "intents", "intent", "share",
        "shareextension", "notificationservice",
        "notificationcontent", "messages", "stickers",
        "watchkitapp", "watchapp", "complication",
        "fileprovider", "networkextension", "tunnel",
        "broadcast", "clip", "appclip", "tests", "uitests",
        "extension", "appex",
    ]

    /// 目标（签名后 IPA 的 bundleID）是否为宿主自身的更新安装。
    /// 任一为空 / 不合法时为 false（不猜测、不误挂起）。
    public static func isSelfInstall(
        targetBundleID: String,
        hostBundleID: String?
    ) -> Bool {
        let target = targetBundleID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let host = (hostBundleID ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard isWellFormed(target), isWellFormed(host) else {
            return false
        }
        if target == host { return true }
        return hasTeamSuffix(longer: target, shorter: host)
            || hasTeamSuffix(longer: host, shorter: target)
    }

    /// ID 基本形态：非空、含点、无空组件（无首尾点 / 双点）。
    private static func isWellFormed(_ bundleID: String) -> Bool {
        guard bundleID.contains(".") else { return false }
        return bundleID.split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty }
    }

    /// longer 是否恰为 shorter + "." + 单个团队后缀组件：
    /// 余段无点、恰好 10 位 ASCII 字母数字、非已知扩展后缀。
    private static func hasTeamSuffix(
        longer: String,
        shorter: String
    ) -> Bool {
        let prefix = shorter + "."
        guard longer.hasPrefix(prefix) else { return false }
        let suffix = String(longer.dropFirst(prefix.count))
        guard !suffix.contains("."),
              suffix.count == 10,
              !knownExtensionSuffixes.contains(suffix)
        else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }
}

/// 自装挂起武装结果。
public enum SelfInstallSuspensionOutcome: String, Sendable, Equatable {
    /// 已武装：background task 已开，0.5 秒后仍在前台则挂起。
    case armed
    /// 已在后台：跳过挂起（background task 仍开，保安装等待）。
    case alreadyBackground
    /// 挂起 selector 不可用：不挂起，靠步进卡文案提示用户
    /// 手动上划回桌面（background task 仍开，用户切后台后
    /// 保安装等待）。
    case unavailable
}

/// 自装挂起器协议（可注入 fake 供单测计数 / 顺序断言）。
public protocol SelfInstallSuspending: Sendable {
    /// 武装挂起：停保活 → beginBackgroundTask → 延时挂起。
    /// 在发出 installIpa 设备请求之前调用（IPA 上传之后）。
    func arm() async -> SelfInstallSuspensionOutcome
    /// 解除武装：取消未发的挂起、结束 background task、
    /// 恢复保活。安装完成 / 失败后调用；幂等。进程被系统
    /// 替换时新进程启动自恢复（保活 install() 照常），
    /// 本方法不被调用也无残留状态。
    func disarm() async
}

/// 真机挂起实现（UIKit；同 IdleTimeoutGuard 的 Services 层用法）。
public final class LiveSelfInstallSuspender:
    SelfInstallSuspending, @unchecked Sendable {

    /// 武装后延时多久挂起（原版 SideStore 0.5 秒：给安装
    /// 请求发出留出时间，又不让用户久等）。
    public static let suspendDelaySeconds: TimeInterval = 0.5

    private let stopKeepAlive: (@Sendable () async -> Void)?
    private let resumeKeepAlive: (@Sendable () async -> Void)?
    private let logger: UnifiedLogger

    private let lock = NSLock()
    #if canImport(UIKit)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    private var pendingSuspend: Task<Void, Never>?
    private var keepAliveStopped = false
    private var isArmed = false

    /// - Parameters:
    ///   - stopKeepAlive: 武装时停保活后台服务的闭包（DI 接
    ///     CZFHostKeepAlive.suspendForSelfInstall）；nil 时不
    ///     停保活（仅测试 / 无保活接线场景）。
    ///   - resumeKeepAlive: 解除武装时恢复保活的闭包。
    public init(
        stopKeepAlive: (@Sendable () async -> Void)? = nil,
        resumeKeepAlive: (@Sendable () async -> Void)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.stopKeepAlive = stopKeepAlive
        self.resumeKeepAlive = resumeKeepAlive
        self.logger = logger
    }

    public func arm() async -> SelfInstallSuspensionOutcome {
        let alreadyArmed = lock.withLock { () -> Bool in
            if isArmed { return true }
            isArmed = true
            return false
        }
        if alreadyArmed {
            logger.info(
                "自装挂起：重复武装，沿用已武装状态。",
                category: .core
            )
            return .armed
        }
        // 1) 停保活后台服务：静音音频 + 其 background task 会
        // 让进程挂不住 / 与系统替换打架，原版先停后台服务。
        if let stopKeepAlive {
            await stopKeepAlive()
            lock.withLock { keepAliveStopped = true }
            logger.info("自装挂起：保活后台服务已停。", category: .core)
        }
        #if canImport(UIKit)
        // 2) beginBackgroundTask 保进程：挂起后 installIpa 的
        // 等待在后台继续，直到系统 Complete 或任务过期。
        // 3) 仍在前台则延时 0.5 秒挂起；已在后台跳过；
        // selector 不可用则报 unavailable 走文案兜底。
        let outcome = await MainActor.run { () -> SelfInstallSuspensionOutcome in
            beginBackgroundTaskLocked()
            let state = UIApplication.shared.applicationState
            if state == .background {
                logger.info(
                    "自装挂起：已在后台，跳过挂起，background task 保安装等待。",
                    category: .core
                )
                return .alreadyBackground
            }
            let selector = #selector(NSXPCConnection.suspend)
            guard UIApplication.shared.responds(to: selector) else {
                logger.warning(
                    "自装挂起：suspend selector 不可用，无法自动挂起，提示用户手动上划回桌面。",
                    category: .core
                )
                return .unavailable
            }
            scheduleSuspend(selector: selector)
            logger.info(
                "自装挂起：已武装，\(Self.suspendDelaySeconds) 秒后仍在前台则挂起到桌面。",
                category: .core
            )
            return .armed
        }
        return outcome
        #else
        logger.warning(
            "自装挂起：当前平台无 UIKit，无法自动挂起。",
            category: .core
        )
        return .unavailable
        #endif
    }

    public func disarm() async {
        let (pending, shouldResume) = lock.withLock {
            () -> (Task<Void, Never>?, Bool) in
            let pending = pendingSuspend
            pendingSuspend = nil
            let shouldResume = keepAliveStopped
            keepAliveStopped = false
            isArmed = false
            return (pending, shouldResume)
        }
        pending?.cancel()
        #if canImport(UIKit)
        await MainActor.run { endBackgroundTaskLocked() }
        #endif
        if shouldResume, let resumeKeepAlive {
            await resumeKeepAlive()
            logger.info("自装挂起：保活后台服务已恢复。", category: .core)
        }
    }

    #if canImport(UIKit)
    /// 开 background task（主线程调用）。过期时结束任务并
    /// 留日志——过期意味着安装等待超出系统窗口，进程将被
    /// 挂起，用户打开应用后管线才继续 / 报错，不静默。
    @MainActor
    private func beginBackgroundTaskLocked() {
        let existing = lock.withLock { backgroundTask }
        guard existing == .invalid else { return }
        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "LiveStoreSelfInstall"
        ) { [weak self] in
            guard let self else { return }
            self.logger.warning(
                "自装挂起：background task 过期，结束任务（安装等待超出系统后台窗口）。",
                category: .core
            )
            self.endBackgroundTaskFromExpiration()
        }
        lock.withLock { backgroundTask = identifier }
        logger.info(
            "自装挂起：background task 已开（id=\(identifier.rawValue)）。",
            category: .core
        )
    }

    /// 结束 background task（主线程调用）；无任务时无操作。
    @MainActor
    private func endBackgroundTaskLocked() {
        let identifier = lock.withLock { () -> UIBackgroundTaskIdentifier in
            let current = backgroundTask
            backgroundTask = .invalid
            return current
        }
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        logger.info(
            "自装挂起：background task 已结束（id=\(identifier.rawValue)）。",
            category: .core
        )
    }

    /// 过期回调里结束任务（系统在主线程调过期 handler；
    /// 这里只做加锁取 id + end，不碰其它状态）。
    private func endBackgroundTaskFromExpiration() {
        let identifier = lock.withLock { () -> UIBackgroundTaskIdentifier in
            let current = backgroundTask
            backgroundTask = .invalid
            return current
        }
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    /// 延时挂起：0.5 秒后仍在前台（.active）才 perform
    /// suspend；期间用户已切后台 / 已解除武装则跳过并留日志。
    @MainActor
    private func scheduleSuspend(selector: Selector) {
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(
                    Self.suspendDelaySeconds * 1_000_000_000
                )
            )
            guard let self, !Task.isCancelled else { return }
            let state = UIApplication.shared.applicationState
            guard state == .active else {
                self.logger.info(
                    "自装挂起：延时到期时已不在前台（state=\(state.rawValue)），跳过挂起。",
                    category: .core
                )
                return
            }
            self.logger.info(
                "自装挂起：发出 suspend，挂起到桌面等待系统安装完成。",
                category: .core
            )
            _ = UIApplication.shared.perform(selector)
        }
        lock.withLock { pendingSuspend = task }
    }
    #endif
}

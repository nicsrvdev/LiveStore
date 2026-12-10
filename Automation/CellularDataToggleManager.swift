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
    /// 回前台恢复重试是否已挂起。
    private var foregroundRestorePending = false
    private var didBecomeActiveObserver: NSObjectProtocol?

    /// 关/开数据后的基础等待（秒，与 base 一致）。
    private let turnOffBaseDelay: TimeInterval
    private let turnOnBaseDelay: TimeInterval

    public init(
        configuration: Configuration,
        provider: any LoopbackProvider,
        coordinator: CellularWorkflowCoordinator,
        networkProbe: any NetworkEnvironmentProbing = NWPathNetworkEnvironmentProbe(),
        shortcutOpener: ShortcutOpener? = nil,
        turnOffBaseDelay: TimeInterval = 1.0,
        turnOnBaseDelay: TimeInterval = 1.0,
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
        self.logger = logger
    }

    deinit {
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
    }

    public var hasActiveWorkflowSession: Bool {
        coordinator.hasActiveSession
    }

    /// 环境结论：共享异步探测等首个 path 更新判定（约 2 秒
    /// 超时降级 unknown 并记日志），不再同步读
    /// `NWPathMonitor.currentPath` 快照——冷启动后台进程里
    /// 那是默认 unsatisfied，Wi-Fi 也会误判蜂窝。
    public func environment() async -> RefreshEnvironment {
        let result = await networkProbe.probeNetworkEnvironment()
        return RefreshEnvironment(
            networkKind: result.kind,
            hasActiveWorkflowSession: coordinator.hasActiveSession
        )
    }

    // MARK: - 关数据

    public func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool {
        let alreadyOff = lock.withLock { didTurnOffData }
        guard !alreadyOff else { return false }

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
        case .workflowToggle:
            let outcome = await coordinator.requestToggleAndWait(desired: false)
            switch outcome {
            case .confirmed:
                markDataTurnedOff()
                await sleep(turnOffBaseDelay)
                _ = await provider.isLoopbackReady(timeout: 2.0)
                return true
            case .cancelled:
                logger.debug("工作流关数据等待被取消，不假装关成功", category: .refresh)
                return false
            case .timedOut:
                logger.warning("工作流关数据确认超时，不回退打开 Shortcuts", category: .refresh)
                return false
            case .noSession:
                logger.warning("工作流会话已消失，关数据未执行", category: .refresh)
                return false
            }
        case .shortcutJumps:
            let success = await openShortcut(
                name: configuration.turnOffDataShortcutName, fallback: "TurnOffData"
            )
            if success {
                markDataTurnedOff()
                await sleep(turnOffBaseDelay)
                _ = await provider.isLoopbackReady(timeout: 2.0)
            } else {
                // 转跳失败不静默吞：管线靠回环探针如实报错，
                // 日志先标明失败点在打开 TurnOffData（快捷
                // 指令缺失 / 名称不符 / 应用不在前台），与
                // TurnOnData 失败的 warning 口径一致。
                logger.warning(
                    "TurnOffData 打开失败，蜂窝数据未关闭（检查快捷指令是否存在及名称设置）",
                    category: .refresh
                )
            }
            return success
        }
    }

    // MARK: - 开数据 / 恢复

    public func turnOnDataIfNeeded() async {
        let needsRestore = lock.withLock { didTurnOffData }
            || configuration.cellularRefreshDataTurnedOff
        guard needsRestore else { return }

        // 工作流模式：登记期望（开）并挂起等确认。正在取消收尾时不
        // 挂起——直接走打开链接的老办法，尽快恢复数据，兜底优先。
        if coordinator.hasActiveSession, !Task.isCancelled {
            let outcome = await coordinator.requestToggleAndWait(desired: true)
            switch outcome {
            case .confirmed:
                markDataRestored()
                await sleep(turnOnBaseDelay)
                return
            case .timedOut:
                logger.warning("工作流开数据确认超时，不回退打开 Shortcuts；镜像保留待恢复", category: .refresh)
                scheduleForegroundRestore()
                return
            case .cancelled, .noSession:
                break
            }
        }

        let success = await openShortcut(
            name: configuration.turnOnDataShortcutName, fallback: "TurnOnData"
        )
        if success {
            markDataRestored()
        } else {
            // 打开失败多半是应用在后台（TurnOffData 后 Shortcuts 在
            // 前台）。不把数据留在关闭状态：回前台重试一次，镜像
            // 保留，启动恢复也能兜底。
            logger.warning("TurnOnData 打开失败，回前台重试恢复", category: .refresh)
            scheduleForegroundRestore()
        }
        await sleep(turnOnBaseDelay)
    }

    public func restoreDataIfLeftOff() async {
        guard configuration.cellularRefreshDataTurnedOff else { return }
        logger.info("上一轮留下蜂窝数据关闭状态，恢复一次", category: .refresh)
        await turnOnDataIfNeeded()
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
            Task { await self.turnOnDataIfNeeded() }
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

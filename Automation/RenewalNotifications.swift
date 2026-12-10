// RenewalNotifications.swift — LiveStore Phase 5 Wave 3
//
// 续签通知：完成通知（蜂窝分支由程序在管线完成时发送）、到期警告
// 调度（过期前 24 h / 6 h）、通知设置（开关 + 方式 all /
// failuresOnly，与 base 一致）、前台展示、点按路由到应用内界面。
// 文案走 Localizable.xcstrings（D-13），不硬编码用户文案。

import Foundation
import UserNotifications

/// 续签通知方式。
public enum RenewalNotificationMode: String, Sendable, Equatable, CaseIterable {
    /// 成功和失败都通知。
    case all
    /// 仅失败时通知。
    case failuresOnly
}

/// 续签通知服务。
public final class RenewalNotificationService: NSObject, @unchecked Sendable {

    /// 完成通知标识前缀。
    public static let completionIdentifierPrefix = "livestore.renewal.completion"
    /// 到期警告标识前缀。
    public static let expiryIdentifierPrefix = "livestore.renewal.expiry"
    /// 安装完成通知标识前缀。
    public static let installIdentifierPrefix = "livestore.install.completion"
    /// 点按通知打开的目标深链（我的应用页，路由 .apps）。
    public static let tapDeepLink = "livestore://apps"

    private let configuration: Configuration
    private let center: UNUserNotificationCenter
    private let logger: UnifiedLogger
    private let lock = NSLock()
    /// 点按路由回调（DI 接线到 AppRouter）。
    private var tapHandler: (@Sendable (URL) -> Void)?

    public init(
        configuration: Configuration,
        center: UNUserNotificationCenter = .current(),
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.center = center
        self.logger = logger
        super.init()
    }

    /// 接线点按路由，并成为通知中心代理（前台展示 + 点按）。
    public func install(tapHandler: @escaping @Sendable (URL) -> Void) {
        lock.withLock { self.tapHandler = tapHandler }
        center.delegate = self
    }

    /// 是否应请求通知权限（纯决策，可单测）：仅开关开且系统
    /// 状态未决定时请求一次。已授权无需再请；已拒绝时系统
    /// 不再弹窗、反复调用也无用，只记 debug 诚实说明，不骚扰
    /// 用户（恢复授权只能去系统设置）。
    public static func shouldRequestAuthorization(
        enabled: Bool,
        authorizationStatus: UNAuthorizationStatus
    ) -> Bool {
        enabled && authorizationStatus == .notDetermined
    }

    /// 当前系统通知授权状态（权限中心状态检测用，只读不弹窗）。
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// 按需请求通知权限：用户在设置里打开续签通知开关时调用；
    /// 首启引导 / 设置「权限」区经 PermissionCenter 以
    /// `force: true` 调用（用户显式点按授权，不受续签通知
    /// 开关门控，仍是同一请求路径不重复弹窗）。未决定才弹
    /// 系统框；已拒绝 / 开关关且非显式请求时静默返回当前
    /// 授权态，绝不反复弹窗。
    /// 返回是否已授权（authorized / provisional / ephemeral）。
    @discardableResult
    public func requestAuthorizationIfNeeded(force: Bool = false) async -> Bool {
        let settings = await center.notificationSettings()
        guard Self.shouldRequestAuthorization(
            enabled: force || configuration.isRenewalNotificationEnabled,
            authorizationStatus: settings.authorizationStatus
        ) else {
            if configuration.isRenewalNotificationEnabled,
               settings.authorizationStatus == .denied {
                logger.debug(
                    "通知权限已被拒绝，不再弹窗；需在系统设置中恢复",
                    category: .automation
                )
            }
            return Self.isAuthorized(settings.authorizationStatus)
        }
        do {
            let granted = try await center.requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            logger.info(
                granted ? "通知权限已授予" : "通知权限被用户拒绝",
                category: .automation
            )
            return granted
        } catch {
            logger.warning("通知权限请求失败：\(error.localizedDescription)", category: .automation)
            return false
        }
    }

    // MARK: - 完成通知

    /// 是否应为本次批次发完成通知（纯决策，可单测）。
    public static func shouldNotifyCompletion(
        enabled: Bool,
        mode: RenewalNotificationMode,
        summary: RefreshAllResult
    ) -> Bool {
        guard enabled, !summary.results.isEmpty else { return false }
        switch mode {
        case .all:
            return true
        case .failuresOnly:
            return summary.failureCount > 0
        }
    }

    /// 完成通知标题/正文（本地化）。
    public static func completionContent(
        summary: RefreshAllResult
    ) -> (title: String, body: String) {
        if summary.failureCount == 0 {
            return (
                NSLocalizedString("notification.renewal.success.title", comment: ""),
                String(
                    format: NSLocalizedString("notification.renewal.success.body", comment: ""),
                    summary.successCount
                )
            )
        }
        let firstFailure = summary.results.first(where: { !$0.isSuccess })?.errorDescription ?? ""
        return (
            NSLocalizedString("notification.renewal.failure.title", comment: ""),
            String(
                format: NSLocalizedString("notification.renewal.failure.body", comment: ""),
                summary.successCount, summary.failureCount,
                Self.truncatedReason(firstFailure)
            )
        )
    }

    /// 失败原因截断（通知正文不塞长错误）。
    public static func truncatedReason(_ reason: String, limit: Int = 120) -> String {
        guard reason.count > limit else { return reason }
        return String(reason.prefix(limit)) + "…"
    }

    /// 管线完成回调入口（接 `RefreshServiceImpl.setCompletionHandler`）。
    public func handleBatchCompletion(summary: RefreshAllResult, method: RefreshMethod) async {
        let mode = RenewalNotificationMode(
            rawValue: configuration.renewalNotificationMode
        ) ?? .all
        guard Self.shouldNotifyCompletion(
            enabled: configuration.isRenewalNotificationEnabled,
            mode: mode,
            summary: summary
        ) else { return }
        let content = Self.completionContent(summary: summary)
        await post(
            identifier: "\(Self.completionIdentifierPrefix).\(UUID().uuidString)",
            title: content.title,
            body: content.body
        )
    }

    // MARK: - 安装完成通知

    /// 是否应为本次安装发通知（纯决策，可单测）：与续签同
    /// 口径——总开关关全不发；方式 all 成功失败都发；
    /// failuresOnly 只发失败（失败必达，不被方式吞掉）。
    /// 用户主动取消不走此入口（管线不报结果），不发噪音。
    public static func shouldNotifyInstall(
        enabled: Bool,
        mode: RenewalNotificationMode,
        isSuccess: Bool
    ) -> Bool {
        guard enabled else { return false }
        switch mode {
        case .all:
            return true
        case .failuresOnly:
            return !isSuccess
        }
    }

    /// 安装通知标题/正文（本地化；新键待补 xcstrings，
    /// 见汇报清单：notification.install.*）。
    public static func installContent(
        appName: String?,
        errorMessage: String?
    ) -> (title: String, body: String) {
        let name = appName ?? ""
        if let errorMessage {
            return (
                NSLocalizedString("notification.install.failure.title", comment: ""),
                String(
                    format: NSLocalizedString("notification.install.failure.body", comment: ""),
                    name, Self.truncatedReason(errorMessage)
                )
            )
        }
        return (
            NSLocalizedString("notification.install.success.title", comment: ""),
            String(
                format: NSLocalizedString("notification.install.success.body", comment: ""),
                name
            )
        )
    }

    /// 安装管线结果入口（接
    /// `InstallationServiceImpl.setInstallOutcomeHandler`；
    /// 下载与安装是同一条管线，只在整条完成 / 失败时发一次，
    /// 下载单独完成不发，避免双响）。
    public func handleInstallOutcome(appName: String?, errorMessage: String?) async {
        let mode = RenewalNotificationMode(
            rawValue: configuration.renewalNotificationMode
        ) ?? .all
        guard Self.shouldNotifyInstall(
            enabled: configuration.isRenewalNotificationEnabled,
            mode: mode,
            isSuccess: errorMessage == nil
        ) else { return }
        let content = Self.installContent(appName: appName, errorMessage: errorMessage)
        await post(
            identifier: "\(Self.installIdentifierPrefix).\(UUID().uuidString)",
            title: content.title,
            body: content.body
        )
    }

    // MARK: - 到期警告

    /// 是否应调度到期警告（纯决策，可单测）：开关开、有过期日，
    /// 且通知已授权（authorized / provisional / ephemeral）。
    /// 未授权 / 未决定 / 已拒绝时静默跳过——调度必然失败，
    /// 记 warning 只会刷屏错误日志页（P8-023，真机
    /// "Source is not authorized" ×6）。
    public static func shouldScheduleExpiryWarnings(
        authorizationStatus: UNAuthorizationStatus,
        isEnabled: Bool,
        hasExpiry: Bool
    ) -> Bool {
        guard isEnabled, hasExpiry else { return false }
        return isAuthorized(authorizationStatus)
    }

    /// 通知是否已授权（可调度 / 可发送）。
    public static func isAuthorized(
        _ authorizationStatus: UNAuthorizationStatus
    ) -> Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            return false
        }
    }

    /// 是否为「通知未授权」类错误（调度 / 发送时权限被撤的
    /// 竞态兜底）：静默降噪，不记 warning（P8-023）。
    public static func isNotAuthorizedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == UNErrorDomain
            && nsError.code == UNError.Code.notificationsNotAllowed.rawValue
    }

    /// 按最近证书过期日调度 24 h / 6 h 警告（先清旧的再排新的）。
    /// 通知未授权时静默跳过（不调度、不记 warning，P8-023）。
    public func scheduleExpiryWarnings(nextExpiry: Date?) async {
        let settings = await center.notificationSettings()
        guard Self.shouldScheduleExpiryWarnings(
            authorizationStatus: settings.authorizationStatus,
            isEnabled: configuration.isRenewalNotificationEnabled,
            hasExpiry: nextExpiry != nil
        ), let nextExpiry else {
            if configuration.isRenewalNotificationEnabled, nextExpiry != nil {
                logger.debug(
                    "通知未授权（\(settings.authorizationStatus.rawValue)），到期警告调度静默跳过",
                    category: .automation
                )
            }
            // 未授权时也清掉旧的待发警告，避免授权恢复后误发过期警告。
            await removePendingExpiryWarnings()
            return
        }
        await removePendingExpiryWarnings()
        let milestones: [(id: String, before: TimeInterval, titleKey: String, bodyKey: String)] = [
            ("24h", 24 * 3600, "notification.expiry.24h.title", "notification.expiry.24h.body"),
            ("6h", 6 * 3600, "notification.expiry.6h.title", "notification.expiry.6h.body"),
        ]
        for milestone in milestones {
            let fireDate = nextExpiry.addingTimeInterval(-milestone.before)
            guard fireDate > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString(milestone.titleKey, comment: "")
            content.body = NSLocalizedString(milestone.bodyKey, comment: "")
            content.sound = .default
            content.userInfo = ["deepLink": Self.tapDeepLink]
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second], from: fireDate
            )
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: components, repeats: false
            )
            let request = UNNotificationRequest(
                identifier: "\(Self.expiryIdentifierPrefix).\(milestone.id)",
                content: content,
                trigger: trigger
            )
            do {
                try await center.add(request)
            } catch {
                // 权限在调度中途被撤：与未授权同口径静默跳过；
                // 其余失败记 warning（相同文案由日志层去重限频）。
                if Self.isNotAuthorizedError(error) {
                    logger.debug("通知未授权，到期警告调度静默跳过", category: .automation)
                    return
                }
                logger.warning("到期警告调度失败：\(error.localizedDescription)", category: .automation)
            }
        }
    }

    /// 清掉已排的到期警告（重排 / 未授权跳过时共用）。
    private func removePendingExpiryWarnings() async {
        let pending = await center.pendingNotificationRequests()
        let stale = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.expiryIdentifierPrefix) }
        if !stale.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }
    }

    private func post(identifier: String, title: String, body: String) async {
        // 未授权时完成通知同样必然失败，静默跳过不刷 warning
        // （与到期警告调度同口径，P8-023）。
        let settings = await center.notificationSettings()
        guard Self.isAuthorized(settings.authorizationStatus) else {
            logger.debug("通知未授权，续签通知静默跳过", category: .automation)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["deepLink": Self.tapDeepLink]
        let request = UNNotificationRequest(
            identifier: identifier, content: content, trigger: nil
        )
        do {
            try await center.add(request)
        } catch {
            if Self.isNotAuthorizedError(error) {
                logger.debug("通知未授权，续签通知静默跳过", category: .automation)
                return
            }
            logger.warning("续签通知发送失败：\(error.localizedDescription)", category: .automation)
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension RenewalNotificationService: UNUserNotificationCenterDelegate {
    /// 在主线程执行系统 completion handler（纯调度，可单测）。
    ///
    /// 必须用 completion-handler 版代理方法并显式切主线程，
    /// 不能用 `async` 版：本类非 `@MainActor` 隔离，`async`
    /// 版经 ObjC 桥接后在协作线程池上恢复，编译器生成的桥接
    /// 在恢复线程上调用 UIKit 的 completion block，UIKit 随即
    /// 抛 `NSInternalInconsistencyException: Call must be made
    /// on main thread`（1.0 (18) 真机：快捷指令续签完成通知
    /// 点按进 App 后崩溃，调用栈顶帧即 didReceive 的 async
    /// 续体里对 completion block 的调用）。在 async 方法体内
    /// `await MainActor.run` 也救不了——桥接调用 completion
    /// 的线程由方法恢复线程决定，不由体内代码决定。
    /// 已在主线程时同步执行，避免无谓的异步延迟改变
    /// willPresent 的展示时序。
    static func runOnMainThread(_ work: @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            Task { @MainActor in work() }
        }
    }

    /// 前台展示：横幅 + 声音（base 策略）。
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        nonisolated(unsafe) let finish = completionHandler
        Self.runOnMainThread { finish([.banner, .sound]) }
    }

    /// 点按通知：打开应用内界面（我的应用/刷新记录入口）。
    /// 路由先于 completion 执行且同在主线程，UIKit 做快照 /
    /// 状态恢复时路由已落定；completion 在每条路径上恰好
    /// 调用一次（深链解析失败也必须调用，否则系统一直等）。
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let deepLink = response.notification.request.content.userInfo["deepLink"] as? String
            ?? Self.tapDeepLink
        let handler = lock.withLock { tapHandler }
        nonisolated(unsafe) let finish = completionHandler
        Self.runOnMainThread {
            if let url = URL(string: deepLink) {
                handler?(url)
            }
            finish()
        }
    }
}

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
    /// 点按通知打开的目标深链（刷新记录页）。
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

    /// 请求通知权限（未决定时系统弹窗；已拒绝返回 false）。
    @discardableResult
    public func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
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

    // MARK: - 到期警告

    /// 按最近证书过期日调度 24 h / 6 h 警告（先清旧的再排新的）。
    public func scheduleExpiryWarnings(nextExpiry: Date?) async {
        let pending = await center.pendingNotificationRequests()
        let stale = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.expiryIdentifierPrefix) }
        if !stale.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }
        guard configuration.isRenewalNotificationEnabled, let nextExpiry else { return }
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
                logger.warning("到期警告调度失败：\(error.localizedDescription)", category: .automation)
            }
        }
    }

    private func post(identifier: String, title: String, body: String) async {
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
            logger.warning("续签通知发送失败：\(error.localizedDescription)", category: .automation)
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension RenewalNotificationService: UNUserNotificationCenterDelegate {
    /// 前台展示：横幅 + 声音（base 策略）。
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// 点按通知：打开应用内界面（我的应用/刷新记录入口）。
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let deepLink = response.notification.request.content.userInfo["deepLink"] as? String
            ?? Self.tapDeepLink
        guard let url = URL(string: deepLink) else { return }
        let handler = lock.withLock { tapHandler }
        handler?(url)
    }
}

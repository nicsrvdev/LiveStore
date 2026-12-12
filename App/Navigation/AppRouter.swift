import Foundation
import SwiftUI

/// 导航路由：`NavigationStack` 的唯一路由表。
///
/// 10 个逻辑屏：
/// home / apps / settings / cat-detail / about / health / sources / install /
/// history / account。视图本身由 Phase 2 的各 Features 模块提供；
/// 本文件只定义路由与 URL 分发，不持有任何视图。
@MainActor
public final class AppRouter: ObservableObject {

    public enum Route: Hashable, Sendable {
        case home
        case apps
        case settings
        /// 分类详情，关联值为分类标识。
        case categoryDetail(String)
        case about
        case health
        case sources
        case install
        case history
        case account
    }

    @Published public var path = NavigationPath()

    private let automationService: any AutomationService
    private let logger = UnifiedLogger.shared
    /// 同一 URL 短窗去重：onOpenURL 与 AppDelegate
    /// application:open: 可能对同一打开各投递一次，
    /// 安装 / 刷新不能跑两遍。
    private var lastHandledURL: (url: URL, at: Date)?

    public init(automationService: any AutomationService) {
        self.automationService = automationService
    }

    public func navigate(to route: Route) {
        path.append(route)
    }

    public func pop() {
        if !path.isEmpty {
            path.removeLast()
        }
    }

    public func popToRoot() {
        path.removeLast(path.count)
    }

    /// 分发外部 URL。接受多宿主 scheme：`livestore` / `livestore2` /
    /// `livestore3`（生产者按正在运行容器的宿主改写 launch URL 的
    /// scheme，见 `LiveStoreAutomationService` 文件头）。
    /// 未知 scheme 返回 `false`；已知 scheme 的内部处理交给 deep link 处理器。
    @discardableResult
    public func handleURL(_ url: URL) async -> Bool {
        if let last = lastHandledURL, last.url == url,
           Date().timeIntervalSince(last.at) < 2 {
            logger.debug("忽略重复投递的 URL：\(url.lastPathComponent)", category: .app)
            return true
        }
        lastHandledURL = (url, Date())
        // 文件 URL（.ipa / .plist 经文档类型打开）不走 scheme 门，
        // 由自动化服务按扩展名分发。
        if url.isFileURL {
            return await automationService.handleDeepLink(url)
        }
        guard let scheme = url.scheme, Self.isKnownScheme(scheme) else {
            logger.warning("忽略未知 scheme 的 URL：\(url.scheme ?? "(none)")", category: .app)
            return false
        }
        return await automationService.handleDeepLink(url)
    }

    private static func isKnownScheme(_ scheme: String) -> Bool {
        scheme == "livestore" || scheme == "livestore2" || scheme == "livestore3"
    }
}

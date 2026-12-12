import Foundation

/// 自动化服务协议：深链分发入口。
/// 快捷指令动作由 AppIntents 直接调用各服务，不经此协议。
public protocol AutomationService: AnyObject, Sendable {
    /// 处理一个深链 URL（install / source / pairing / enable-jit 等）。
    ///
    /// - Parameter url: 深链 URL。
    /// - Returns: 已处理为 true，未识别为 false。
    func handleDeepLink(_ url: URL) async -> Bool
}

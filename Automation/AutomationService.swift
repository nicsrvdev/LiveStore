// AutomationService.swift — LiveStore Phase 1 接口层
//
// 自动化服务接口。对应 FEATURE_INVENTORY §8 Automation · 快捷指令 /
// App Shortcuts 暴露 / Legacy Intent，以及 §10 Shell · URL scheme 处理。
// 本文件只定义枚举与协议；AppIntents 实体留到 Phase 5。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 快捷指令动作。
///
/// 与 App Shortcuts 暴露的动作一一对应；Phase 5 再把每个动作包成 AppIntent 实体。
public enum ShortcutAction: String, Sendable, Equatable, CaseIterable {
    /// 刷新全部应用。
    case refreshAll
    /// 刷新选中的应用。
    case refreshSelected
    /// 刷新主应用（LiveStore 自身）。
    case refreshMain
    /// 安装 IPA。
    case installIPA
    /// 下载 IPA。
    case downloadIPA
    /// 查询刷新状态。
    case getRefreshStatus
    /// 查询网络状态。
    case getNetworkStatus
    /// 查询证书状态。
    case getCertificateStatus
    /// 取消任务。
    case cancelTask
}

/// URL Scheme 处理器协议。
///
/// 处理 `livestore://` 等 scheme 的深链；返回 true 表示已处理。
public protocol URLSchemeHandler: AnyObject, Sendable {
    /// 处理一个深链 URL。
    ///
    /// - Parameter url: 深链 URL。
    /// - Returns: 已处理为 true，未识别为 false。
    func handleDeepLink(_ url: URL) async -> Bool
}

/// 自动化服务协议。
public protocol AutomationService: AnyObject, Sendable {
    /// 处理一个深链 URL（install / source / pairing / certificate 等）。
    ///
    /// - Parameter url: 深链 URL。
    /// - Returns: 已处理为 true，未识别为 false。
    func handleDeepLink(_ url: URL) async -> Bool

    /// 执行一个快捷指令动作。
    ///
    /// - Parameters:
    ///   - action: 快捷指令动作。
    ///   - bundleID: 动作涉及的应用 Bundle ID（与动作无关时为 nil）。
    /// - Throws: 执行失败时抛出 Core 的 `AppError`。
    /// - Note: AppIntents 实体留到 Phase 5；本方法只定义服务侧入口。
    func performShortcutAction(_ action: ShortcutAction, bundleID: String?) async throws

    /// 注册一个 URL Scheme 处理器。
    ///
    /// - Parameter handler: 待注册的处理器。
    func registerSchemeHandler(_ handler: any URLSchemeHandler)
}

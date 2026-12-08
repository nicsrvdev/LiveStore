// RuntimeService.swift — LiveStore Phase 1 接口层
//
// 容器运行时服务接口。对应 FEATURE_INVENTORY §5 Runtime · Guest 启动 /
// dyld 绕过验证 / LiveProcess 宿主，以及 §4 Container · Guest 模型。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// Guest 应用。
///
/// 容器内运行的应用的只读模型；与 `Container/ContainerService.swift` 的
/// 容器模型配合使用（应用归属容器，容器承载数据隔离）。
public struct GuestApp: Sendable, Equatable, Identifiable {
    /// 应用标识（Bundle ID）。
    public var id: String
    /// 显示名称。
    public var displayName: String?
    /// 当前运行状态。
    public var state: ContainerState
    /// 是否已签名。
    public var isSigned: Bool
    /// 是否隐藏。
    public var isHidden: Bool
    /// 是否锁定。
    public var isLocked: Bool
    /// 所属容器标识。
    public var containerIdentifier: String?
    /// 经典启动模式（base `LCAppInfo.defaultClassicMode`，见
    /// `GuestAppRecord.defaultClassicMode`）：0 除非应用是 classic-only
    /// 且 `LCAppInfo.plist` 里有当前 iOS 主版本号的有效缓存。
    public var defaultClassicMode: UInt

    /// 创建一个 Guest 应用。
    public init(
        id: String,
        displayName: String? = nil,
        state: ContainerState = .notRunning,
        isSigned: Bool = false,
        isHidden: Bool = false,
        isLocked: Bool = false,
        containerIdentifier: String? = nil,
        defaultClassicMode: UInt = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.state = state
        self.isSigned = isSigned
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.containerIdentifier = containerIdentifier
        self.defaultClassicMode = defaultClassicMode
    }
}

/// 容器运行状态。
public enum ContainerState: String, Sendable, Equatable, CaseIterable {
    /// 未运行。
    case notRunning
    /// 正在启动。
    case launching
    /// 运行中。
    case running
    /// 已暂停（多任务挂起）。
    case suspended
    /// 已终止。
    case terminated
}

/// 容器运行时服务协议。
///
/// 封装 Guest 的启动 / 退出 / 状态查询；启动方式（经典单任务 dlopen 跳入 main、
/// JIT-less 启动）由实现方按运行状态决定，本协议不暴露启动实现细节。
public protocol RuntimeService: AnyObject, Sendable {
    /// 启动一个 Guest 应用。
    ///
    /// - Parameter bundleID: 待启动应用的 Bundle ID。
    /// - Throws: 启动失败时抛出 Core 的 `AppError`。
    func launchGuest(bundleID: String) async throws

    /// 退出一个正在运行的 Guest 应用。
    ///
    /// - Parameter bundleID: 待退出应用的 Bundle ID。
    /// - Throws: 退出失败时抛出 Core 的 `AppError`。
    func terminateGuest(bundleID: String) async throws

    /// 查询一个 Guest 应用的当前运行状态。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Returns: 当前运行状态。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func guestState(bundleID: String) async throws -> ContainerState

    /// 列出当前全部 Guest 应用及其运行状态。
    ///
    /// - Returns: Guest 应用列表。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func listGuests() async throws -> [GuestApp]
}

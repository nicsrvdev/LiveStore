// JITService.swift — LiveStore Phase 1 接口层
//
// JIT 服务接口。对应 FEATURE_INVENTORY §5 Runtime · JIT 启用方式选择 /
// JIT-less 启动 / JIT-less 诊断页，以及 §7 Settings · SideJITServer 配置页。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// JIT 工具。
///
/// 占位枚举：只区分接入形态，不含任何具体工具实现；
/// 具体工具的绑定（地址、配置、启用流程）由 Phase 2 实现时落实。
public enum JITTool: String, Sendable, Equatable, CaseIterable {
    /// 未指定（由设置页的当前选择决定）。
    case unspecified
    /// 远端 JIT 服务器（需配置服务器地址）。
    case remoteServer
    /// 设备本地 JIT 工具。
    case onDevice
    /// 内置 JIT。
    case builtIn
    /// 不启用 JIT。
    case disabled
}

/// JIT 状态。
public struct JITStatus: Sendable, Equatable {
    /// JIT 是否已启用。
    public var isEnabled: Bool
    /// 当前使用的 JIT 工具形态。
    public var tool: JITTool
    /// 远端服务器地址（使用远端工具时有值）。
    public var serverAddress: String?

    /// 创建一个 JIT 状态。
    public init(isEnabled: Bool, tool: JITTool, serverAddress: String? = nil) {
        self.isEnabled = isEnabled
        self.tool = tool
        self.serverAddress = serverAddress
    }
}

/// JIT 服务协议。
public protocol JITService: AnyObject, Sendable {
    /// 为一个应用启用 JIT。
    ///
    /// - Parameters:
    ///   - bundleID: 应用的 Bundle ID。
    ///   - tool: 使用的 JIT 工具形态。
    /// - Throws: 启用失败时抛出 Core 的 `AppError`。
    func enableJIT(bundleID: String, tool: JITTool) async throws

    /// 查询 JIT 当前状态。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Returns: JIT 状态。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func jitStatus(bundleID: String) async throws -> JITStatus

    /// 关闭一个应用的 JIT。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 关闭失败时抛出 Core 的 `AppError`。
    func disableJIT(bundleID: String) async throws
}

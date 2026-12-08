// NetworkProvider.swift — LiveStore Phase 1 接口层
//
// 通用网络 Provider 接口。对应 FEATURE_INVENTORY §3 Network，
// 以及 §2 Refresh · 健康检查页的网络侧输入。
// 决策：网络只走回环（通用回环接口）；不建 Native Provider。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 设备请求。
///
/// 发往设备的通用请求 envelope；具体命令语义由实现方按 Lockdown / AFC 等协议解释。
public struct DeviceRequest: Sendable, Equatable {
    /// 命令名（如 "fetchUDID"、"installProvisioningProfile"）。
    public var command: String
    /// 命令参数（JSON 兼容值）。
    public var parameters: [String: String]
    /// 超时时间（秒）；nil 表示使用实现方默认值。
    public var timeoutSeconds: TimeInterval?

    /// 创建一个设备请求。
    public init(command: String, parameters: [String: String] = [:], timeoutSeconds: TimeInterval? = nil) {
        self.command = command
        self.parameters = parameters
        self.timeoutSeconds = timeoutSeconds
    }
}

/// 设备响应。
///
/// 与 `DeviceRequest` 配对的通用响应 envelope。
public struct DeviceResponse: Sendable, Equatable {
    /// 是否成功。
    public var isSuccess: Bool
    /// 响应载荷（JSON 兼容值）。
    public var payload: [String: String]
    /// 失败时的错误描述（成功时为 nil）。
    public var errorDescription: String?

    /// 创建一个设备响应。
    public init(isSuccess: Bool, payload: [String: String] = [:], errorDescription: String? = nil) {
        self.isSuccess = isSuccess
        self.payload = payload
        self.errorDescription = errorDescription
    }
}

/// 网络状态。
public enum NetworkStatus: String, Sendable, Equatable, CaseIterable {
    /// 未连接。
    case disconnected
    /// 正在连接。
    case connecting
    /// 已连接且可用。
    case connected
    /// 已连接但设备不可达（需进一步诊断）。
    case unreachable
}

/// 网络错误。
///
/// 传输层错误与业务错误分开：传输失败用本枚举，业务失败由 `DeviceResponse` 承载。
public enum NetworkError: Error, Sendable, Equatable {
    /// 连接被拒绝或超时。
    case connectionFailed(reason: String)
    /// 回环端点不可达（探针超时/路径不通）。
    case loopbackUnreachable
    /// 路径通但守护进程未在回环端口监听（探针被拒绝且重新发现 +
    /// 等待重试后仍被拒绝；蜂窝冷启动典型态）。文案含可操作提示，
    /// 不得用误导性的 ProfileInstall 错误代替。
    case daemonNotListening
    /// 请求超时。
    case requestTimedOut
    /// 响应无法解析。
    case invalidResponse(reason: String)
    /// Provider 未连接。
    case notConnected
}

extension NetworkError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .daemonNotListening:
            return NSLocalizedString("error.network.daemonNotListening", comment: "")
        case .loopbackUnreachable:
            return NSLocalizedString("error.network.loopbackUnreachable", comment: "")
        case .connectionFailed(let reason), .invalidResponse(let reason):
            return reason
        case .requestTimedOut, .notConnected:
            return nil
        }
    }
}

/// 通用网络 Provider 协议。
///
/// 所有设备传输都经过本接口；具体走哪条回环通道由实现方（`LoopbackProvider`）
/// 决定，业务逻辑只依赖本协议，不依赖任何具体回环工具。
public protocol NetworkProvider: AnyObject, Sendable {
    /// Provider 唯一标识（如 "loopback"）。
    var identifier: String { get }

    /// 建立与设备的连接。
    ///
    /// - Throws: 连接失败时抛出 `NetworkError` 或 Core 的 `AppError`。
    func connect() async throws

    /// 断开与设备的连接。
    ///
    /// - Throws: 断开失败时抛出 `NetworkError` 或 Core 的 `AppError`。
    func disconnect() async throws

    /// 检查当前网络健康状态。
    ///
    /// - Returns: 当前网络状态。
    func healthCheck() async -> NetworkStatus

    /// 执行一次设备请求并返回响应。
    ///
    /// - Parameter request: 设备请求。
    /// - Returns: 设备响应。
    /// - Throws: 传输失败时抛出 `NetworkError` 或 Core 的 `AppError`。
    func execute(request: DeviceRequest) async throws -> DeviceResponse
}

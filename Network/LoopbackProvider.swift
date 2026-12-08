// LoopbackProvider.swift — LiveStore Phase 1 接口层
//
// 通用回环 Provider 接口。对应 FEATURE_INVENTORY §3 Network · 连接配置页 /
// 设备端点探测，以及 §2 Refresh · override 直连刷新 / 缓存优先对端选择 /
// 排除对端 IP 列表。
// 决策：回环通用接口，不硬编码任何具体回环工具；回环地址可配置，默认 10.7.0.1，
// 但不得硬编码进业务逻辑。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 回环端点。
///
/// 可配置的回环地址；默认 host 为 10.7.0.1，仅作为默认值存在于配置层，
/// 业务逻辑一律从配置读取，不得在代码里写死该地址。
public struct LoopbackEndpoint: Sendable, Equatable {
    /// 回环主机地址（默认 10.7.0.1）。
    public var host: String
    /// 回环端口。
    public var port: Int

    /// 默认回环端点（host 10.7.0.1）。
    public static let `default` = LoopbackEndpoint(host: "10.7.0.1", port: 49152)

    /// 创建一个回环端点。
    public init(host: String = "10.7.0.1", port: Int = 49152) {
        self.host = host
        self.port = port
    }
}

/// 回环 Provider 描述符。
///
/// 供以后接入具体回环工具时注册用：只描述身份与配置结构，不含任何
/// 具体回环工具的专属逻辑。
public struct LoopbackProviderDescriptor: Sendable, Equatable {
    /// Provider 唯一标识。
    public var identifier: String
    /// 展示名称。
    public var displayName: String
    /// 配置字段 schema（字段名 → 默认值），供设置页动态渲染。
    public var configurationSchema: [String: String]

    /// 创建一个回环 Provider 描述符。
    public init(identifier: String, displayName: String, configurationSchema: [String: String] = [:]) {
        self.identifier = identifier
        self.displayName = displayName
        self.configurationSchema = configurationSchema
    }
}

/// 通用回环 Provider 协议。
///
/// 继承 `NetworkProvider`，另加回环端点配置与就绪探针。
/// 注意：本文件全文不得出现任何具体回环工具的专属逻辑；具体工具只是
/// 可替换的当前选择（D-01），不进入接口与实现约定。
public protocol LoopbackProvider: NetworkProvider {
    /// 当前回环端点（可配置）。
    var loopbackEndpoint: LoopbackEndpoint { get set }

    /// 覆盖的对端 IP（连接配置中的可编辑项；未设置时为 nil，走自动发现）。
    var overridePeerIP: String? { get set }

    /// 排除的对端 IP 列表（单个 IP + CIDR，仅 IPv4；自动发现时跳过，不影响 override）。
    var excludedPeerIPs: [String] { get set }

    /// 回环就绪探针：探测回环端点是否可达。
    ///
    /// - Parameter timeout: 探测超时时间（秒）。
    /// - Returns: 可达为 true，不可达为 false（不可达不是错误，只返回 false）。
    func isLoopbackReady(timeout: TimeInterval) async -> Bool

    /// 更新回环端点配置。
    ///
    /// - Parameter endpoint: 新的回环端点。
    /// - Throws: 配置非法时抛出 Core 的 `AppError`。
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws
}

/// 回环环境状态报告（Phase 5 刷新模式判定用）。
///
/// 与 `LoopbackProvider` 分开定义：判定只需要这两个只读结论，
/// 不把模式逻辑塞进 Provider 协议。结论来自回环实现内部的网络
/// 观察与对端探针（cache-first / excluded 逻辑仍在实现内部）。
public protocol LoopbackEnvironmentReporting: AnyObject, Sendable {
    /// Wi-Fi 路径当前可用。
    var isWiFiSatisfied: Bool { get }
    /// override 对端已设置且当前可达（未设置时为 false）。
    var isOverridePeerReachable: Bool { get }
}

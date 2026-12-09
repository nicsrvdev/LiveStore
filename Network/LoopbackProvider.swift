// LoopbackProvider.swift — LiveStore Phase 1 接口层
//
// 通用回环 Provider 接口。对应 FEATURE_INVENTORY §3 Network · 连接配置页 /
// 设备端点探测，以及 §2 Refresh · 缓存优先对端选择 / 排除对端 IP
// 列表。override 对端 IP 是端点配置（见下）；srv 2026-12-08 决定
// 后刷新不再据其可达性直刷，override 直连刷新已取消。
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

/// 回环端点 TCP 探针三态。
///
/// `refused`（RST）只证明路径通、该端口无人监听——蜂窝冷启动时
/// 守护进程尚未监听的正是这一态（2026-12-08 真机日志定性）。旧语义
/// 把 refused 也算就绪，注入门假通后真连接连死端口失败。安装/注入
/// 前的就绪判定只认 `reachable`（真连上）；refused 触发一次端口
/// 重新发现 + 等待重试，仍 refused 如实报守护进程未监听。
public enum LoopbackProbeResult: Sendable, Equatable {
    /// 真连上：守护进程在该端口监听。
    case reachable
    /// 被拒绝（RST）：路径通，端口无人监听。
    case refused
    /// 不可达：超时或路径不通。
    case unreachable

    /// 是否可放行安装/注入（只有真连上才算就绪）。
    public var isReady: Bool { self == .reachable }
}

/// 回环自动发现状态（srv 2026-12-10：回环页默认自动发现并显示
/// 发现结果，自定义地址/端口保留为手动覆盖）。
///
/// 发现复用既有对端推导（接口扫描 / 缓存优先 / 排除列表）与
/// Bonjour 守护进程端口发现；`found` 只表示发现到端点，是否就绪
/// 仍由三态探针判定——被拒绝（守护进程未监听）与不可达都不算
/// 就绪，不因「发现到了」就报通。
public enum LoopbackDiscoveryState: Sendable, Equatable {
    /// 自动发现已关闭，生效端点为自定义手动覆盖。
    case disabled
    /// 尚未运行发现（自动发现开启、页面未触发）。
    case idle
    /// 发现进行中。
    case discovering
    /// 发现到端点；探针结果区分就绪 / 未监听 / 不可达。
    case found(endpoint: LoopbackEndpoint, probe: LoopbackProbeResult)
    /// 未发现到对端或守护进程端口；生效端点保持不变。
    case notFound
    /// 发现本身失败（如连接绑定失败）；生效端点保持不变。
    case failed(message: String)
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

    /// 回环就绪探针：探测回环端点是否真连上。
    ///
    /// 只有真连上（`LoopbackProbeResult.reachable`）才返回 true；
    /// 被拒绝（端口无人监听）与不可达都返回 false（不是错误）。
    ///
    /// - Parameter timeout: 探测超时时间（秒）。
    /// - Returns: 真连上为 true，否则 false。
    func isLoopbackReady(timeout: TimeInterval) async -> Bool

    /// 回环端点三态探针（reachable / refused / unreachable）。
    ///
    /// - Parameter timeout: 单次探测超时时间（秒）。
    func probeLoopback(timeout: TimeInterval) async -> LoopbackProbeResult

    /// 安装/注入前就绪门：真连上才放行；被拒绝或不可达时先做一次
    /// 端口重新发现 + 等待重试（冷启动守护进程可能还没开始监听），
    /// 仍被拒绝抛 `NetworkError.daemonNotListening`（含可操作提示），
    /// 仍不可达抛 `NetworkError.loopbackUnreachable`。
    /// 并发调用合并为一次恢复，不循环重新发现。
    func ensureLoopbackReadyForInstall() async throws

    /// 更新回环端点配置（手动覆盖）：保存即关闭自动发现，
    /// 自定义端点成为生效端点。
    ///
    /// - Parameter endpoint: 新的回环端点。
    /// - Throws: 配置非法时抛出 Core 的 `AppError`。
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws

    /// 自动发现是否开启（默认开启，持久化）。
    var isAutoDiscoveryEnabled: Bool { get }

    /// 自定义回环端点（手动覆盖值；自动发现时保留不丢，
    /// 关闭自动发现后重新生效）。
    var customLoopbackEndpoint: LoopbackEndpoint { get }

    /// 最近一次自动发现状态（未运行过为 `idle` / `disabled`）。
    var loopbackDiscoveryState: LoopbackDiscoveryState { get }

    /// 开关自动发现并持久化。开启时清除手动覆盖的对端/端口
    /// 固定，生效端点改由发现决定（发现本身由调用方随后触发）；
    /// 关闭时生效端点回落到自定义端点。
    func setAutoDiscoveryEnabled(_ enabled: Bool)

    /// 运行一次自动发现：对端推导 + Bonjour 端口发现 + 三态
    /// 真探活。发现到才更新生效端点；未发现 / 失败保持原端点
    /// 并如实返回状态，不伪造结果。并发调用合并为一次。
    func discoverLoopbackEndpoint() async -> LoopbackDiscoveryState
}

public extension LoopbackProvider {
    /// 默认三态探针：由就绪探针推导（无 refused 分辨能力；真实现
    /// 覆盖本方法提供三态）。测试替身走此默认即可。
    func probeLoopback(timeout: TimeInterval) async -> LoopbackProbeResult {
        await isLoopbackReady(timeout: timeout) ? .reachable : .unreachable
    }

    /// 默认就绪门：就绪探针不通即抛不可达（无重新发现能力；真实现
    /// 覆盖本方法做重新发现 + 等待重试 + 未监听诚实报错）。
    func ensureLoopbackReadyForInstall() async throws {
        guard await isLoopbackReady(timeout: 2.0) else {
            throw NetworkError.loopbackUnreachable
        }
    }

    /// 默认自动发现状态（无发现能力的实现 / 测试替身；真实现
    /// 覆盖全部自动发现成员）。
    var isAutoDiscoveryEnabled: Bool { true }
    var customLoopbackEndpoint: LoopbackEndpoint { loopbackEndpoint }
    var loopbackDiscoveryState: LoopbackDiscoveryState { .idle }
    func setAutoDiscoveryEnabled(_ enabled: Bool) {}
    func discoverLoopbackEndpoint() async -> LoopbackDiscoveryState { .notFound }
}

/// 回环环境状态报告（Phase 5 刷新模式判定用）。
///
/// 与 `LoopbackProvider` 分开定义：判定只需要这个只读结论，
/// 不把模式逻辑塞进 Provider 协议。结论来自回环实现内部的网络
/// 观察（cache-first / excluded 逻辑仍在实现内部）。override 对端
/// 可达信号已随 srv 2026-12-08 决定移除——不再据此直刷。
public protocol LoopbackEnvironmentReporting: AnyObject, Sendable {
    /// Wi-Fi 路径当前可用。
    var isWiFiSatisfied: Bool { get }
}

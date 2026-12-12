// HealthCheck.swift
//
// 健康检查页，以及 §10 Shell · 单页壳的健康 pill。
// 与原型健康屏一致：核心检查项 net / vpn / ipsec / ping / pairing，
// DDI / JIT 为展示项，不计入结论。
// 本文件只定义协议与轻量值类型，不含实现；实现见
// `MinimuxerHealthCheckService`。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 实现：MinimuxerHealthCheckService。

import Foundation

/// 健康检查项。
///
/// 核心项计入结论；DDI 与 JIT 只展示，不计入结论。
public enum HealthCheckItem: String, Sendable, Equatable, CaseIterable {
    /// 网络可达。
    case net
    /// 回环通道可用。
    case vpn
    /// IPSec / 安全通道（仅在适用时计入结论；不适用时为 unknown，不拉低结论）。
    case ipsec
    /// 设备可 ping 通。
    case ping
    /// 配对有效。
    case pairing
    /// 开发者磁盘映像已挂载（展示项，不计入结论）。
    case ddi
    /// JIT 可用（展示项，不计入结论）。
    case jit

    /// 该检查项是否计入健康结论。
    public var countsTowardVerdict: Bool {
        switch self {
        case .net, .vpn, .ping, .pairing:
            return true
        case .ipsec:
            // ipsec 是核心项；是否实际计入由检查结果的 `isApplicable` 决定
            //（见 `HealthCheckItemResult.countsTowardVerdict`）——本属性只表达
            //“该项属于核心项”，不含适用性判断（P3-3）。
            return true
        case .ddi, .jit:
            return false
        }
    }
}

/// 单项检查结果。
public struct HealthCheckItemResult: Sendable, Equatable {
    /// 检查项。
    public var item: HealthCheckItem
    /// 是否通过。
    public var isPassing: Bool
    /// 是否未知（未测出 / 不适用）。
    public var isUnknown: Bool
    /// 该项是否适用于当前环境（不适用时不计入结论，如远程配对下的 ipsec）。
    public var isApplicable: Bool
    /// 人类可读的状态说明。
    public var detail: String?
    /// 配对文件是否已加载（仅 pairing 项有意义）：已应用
    /// 到 minimuxer core 即为 true——含握手失败 / 对端
    /// 不可达；未加载 / 应用失败为 false。自动开启回环
    /// 判定以此区分「配对在、通道没开」与「根本没配对」，
    /// 不能用 `isPassing` 代替（已加载但不可达时
    /// `isPassing` 为 false）。非 pairing 项恒 false。
    public var isPairingFileLoaded: Bool

    /// 该项结果是否计入健康结论：项本身是核心项，且适用于当前环境
    ///（P3-3：只看项的 `countsTowardVerdict` 会把不适用的 ipsec 也算进去，
    /// 使结论被一个不该计入的项拉低；结论评估必须用这一结果级判定）。
    public var countsTowardVerdict: Bool {
        item.countsTowardVerdict && isApplicable
    }

    /// 创建一个单项检查结果。
    public init(
        item: HealthCheckItem,
        isPassing: Bool,
        isUnknown: Bool = false,
        isApplicable: Bool = true,
        detail: String? = nil,
        isPairingFileLoaded: Bool = false
    ) {
        self.item = item
        self.isPassing = isPassing
        self.isUnknown = isUnknown
        self.isApplicable = isApplicable
        self.detail = detail
        self.isPairingFileLoaded = isPairingFileLoaded
    }
}

/// 健康横幅结论（显示用：绿 / 红 / 橙 / 灰）。
/// 与 `Core/AppState.swift` 的语义 verdict `HealthVerdict`（unknown / healthy /
/// degraded / unhealthy）是两个不同的类型：前者是横幅颜色，后者是四核评估
/// 的语义结论；Phase 2 由真实探针把语义结论映射到横幅颜色。
public enum HealthBannerVerdict: String, Sendable, Equatable, CaseIterable {
    /// 全绿：核心项全部通过。
    case green
    /// 红：有核心项明确失败。
    case red
    /// 橙：有核心项未知（未测出 / 不适用导致无法判定）。
    case orange
    /// 灰：尚未检查。
    case grey
}

/// 健康检查汇总结果。
public struct HealthCheckResult: Sendable, Equatable {
    /// 健康结论。
    public var verdict: HealthBannerVerdict
    /// 各检查项结果。
    public var items: [HealthCheckItemResult]
    /// 检查时间。
    public var checkedAt: Date
    /// 本次检查同一次网络环境探测的结论（Wi-Fi / 蜂窝 /
    /// 未知）；未探测（如构造的替身结果）为 nil。自动
    /// 开启回环判定用它区分 Wi-Fi 放宽与蜂窝不放宽，
    /// 不再为此重复探测。
    public var networkKind: NetworkEnvironmentKind?

    /// 创建一个健康检查汇总结果。
    public init(
        verdict: HealthBannerVerdict,
        items: [HealthCheckItemResult],
        checkedAt: Date,
        networkKind: NetworkEnvironmentKind? = nil
    ) {
        self.verdict = verdict
        self.items = items
        self.checkedAt = checkedAt
        self.networkKind = networkKind
    }
}

/// 健康检查服务协议。
public protocol HealthCheckService: AnyObject, Sendable {
    /// 执行一次完整健康检查。
    ///
    /// - Returns: 健康检查汇总结果（含结论与各检查项）。
    /// - Throws: 检查过程出错时抛出 Core 的 `AppError`。
    func runHealthCheck() async throws -> HealthCheckResult

    /// 只检查单个检查项。
    ///
    /// - Parameter item: 待检查的检查项。
    /// - Returns: 该项的检查结果。
    /// - Throws: 检查过程出错时抛出 Core 的 `AppError`。
    func checkItem(_ item: HealthCheckItem) async throws -> HealthCheckItemResult

    /// 按四核规则评估健康结论（net / vpn / ping / pairing 为核心，
    /// ipsec 仅在适用时计入，DDI / JIT 不计入）。
    ///
    /// - Parameter items: 各检查项结果。
    /// - Returns: 评估出的健康结论。
    func evaluateOverallHealth(items: [HealthCheckItemResult]) -> HealthBannerVerdict
}

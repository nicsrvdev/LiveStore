// NetworkEnvironmentProbe.swift — LiveStore 网络环境探测
//
// 刷新模式判定（Wi-Fi 直刷 / 蜂窝转跳 / 四步工作流）的网络环境
// 唯一结论源。续签全部应用（统一入口分流）、应用内
// 刷新、自动续签、健康检查共用本探测，不再各读同步快照。
//
// 为什么不用旧的同步快照（vendored minimuxer 的
// `network.isWifiSatisfied` = `NWPathMonitor.currentPath` +
// `usesInterfaceType(.wifi)`）：
// - 快捷指令冷启动后台进程时，monitor 可能还没 start / 没收到
//   首个 path 更新，`currentPath` 是默认 unsatisfied 快照，
//   Wi-Fi 下也会误判成蜂窝，继而在后台 intent 里试图转跳
//   TurnOffData（大概率失败 / 乱跳）。
// - VPN 的 utun 隧道接口会遮蔽 `usesInterfaceType(.wifi)`
//   （路径走隧道接口），Wi-Fi 底下开 VPN 也可能判 false。
//
// 本探测的做法：每次判定新建 `NWPathMonitor`，等首个 path 更新
// （带超时，写法同 `CellularWorkflowCoordinator.verifyToggle`），
// 以 `availableInterfaces` 是否含 wifi / cellular 接口判定——
// 隧道在上层，底层 wifi 接口仍在可用接口列表里，不被遮蔽。
// 超时 / 无可识别接口时诚实降级为 `.unknown` 并记日志，绝不
// 默认误判蜂窝；unknown 的管线语义见 `RefreshMode.unknownNetwork`
// （不转跳、不直刷、诚实失败）与 `AutoRenewService`（不执行、
// 不置蜂窝提醒，下次复查再判）。
//
// 判定对齐一体版 fork 已验证判据（minimuxer
// isWifiSatisfied = status == .satisfied &&
// usesInterfaceType(.wifi)），再以 availableInterfaces 兜
// VPN 隧道遮蔽：status satisfied 且（路径用 Wi-Fi，或
// Wi-Fi 接口在列且路径不用蜂窝）才判 Wi-Fi——Wi-Fi 接口
// 在列但路径实际走蜂窝（Wi-Fi 已连无网 / 未关联）时判
// 蜂窝，不再误走 Wi-Fi 直刷（srv 2026-12-11 蜂窝快捷
// 指令 2 秒无记录判别）；status 非 satisfied（数据已关 /
// 无网络）判 unknown 诚实拦截，不猜。status 缺失（测试
// 替身）时退回纯接口存在性旧口径。

import Foundation
import Network

/// 网络环境种类（刷新模式判定输入）。
public enum NetworkEnvironmentKind: String, Sendable, Equatable, CaseIterable {
    /// 底层有 Wi-Fi 接口（VPN / utun 隧道下亦然）。
    case wifi
    /// 无 Wi-Fi 接口、有蜂窝接口。
    case cellular
    /// 探测超时，或可用接口里既无 Wi-Fi 也无蜂窝（如仅 utun、
    /// 无接口、飞行模式）：环境不可知，不猜。
    case unknown
}

extension NetworkEnvironmentKind {
    /// 呈现给快捷指令「续签步骤」实体的网络类型文案
    /// （Wi-Fi / 蜂窝 / 未知，随界面语言）。分支判断请用
    /// 已结束 / 开启蜂窝，本字段只作告知与结果判断。
    public var localizedName: String {
        switch self {
        case .wifi:
            return LocalizedText.string("intent.step.networkType.wifi")
        case .cellular:
            return LocalizedText.string("intent.step.networkType.cellular")
        case .unknown:
            return LocalizedText.string("settings.common.unknown")
        }
    }
}

/// 可用接口类型（`NWInterface.InterfaceType` 的可构造镜像，
/// 使判定纯函数可单测——`NWPath` / `NWInterface` 不可构造）。
public enum NetworkInterfaceKind: String, Sendable, Equatable, CaseIterable {
    case wifi
    case cellular
    case wiredEthernet
    /// utun / ipsec 等隧道与其它接口：只证明有隧道，
    /// 不证明底层是 Wi-Fi 还是蜂窝。
    case other

    public init(_ type: NWInterface.InterfaceType) {
        switch type {
        case .wifi:
            self = .wifi
        case .cellular:
            self = .cellular
        case .wiredEthernet:
            self = .wiredEthernet
        default:
            self = .other
        }
    }
}

/// 一次探测的结论（含排查用原始证据）。
public struct NetworkEnvironmentProbeResult: Sendable, Equatable {
    public var kind: NetworkEnvironmentKind
    /// 首个 path 更新的可用接口类型集合；超时为 nil。
    public var interfaceKinds: Set<NetworkInterfaceKind>?
    /// 可用接口名（如 en0 / pdp_ip0 / utun3）；超时为空。
    public var interfaceNames: [String]
    /// path.status 描述（参与判定：非 satisfied 不判
    /// Wi-Fi / 蜂窝）；超时 / 测试替身为 nil。
    public var pathStatus: String?
    /// 路径实际使用的接口类型集合（usesInterfaceType）；
    /// 超时 / 测试替身为 nil。
    public var usesInterfaceKinds: Set<NetworkInterfaceKind>?
    /// 是否因等不到首个 path 更新而超时降级。
    public var timedOut: Bool

    public init(
        kind: NetworkEnvironmentKind,
        interfaceKinds: Set<NetworkInterfaceKind>? = nil,
        interfaceNames: [String] = [],
        pathStatus: String? = nil,
        usesInterfaceKinds: Set<NetworkInterfaceKind>? = nil,
        timedOut: Bool = false
    ) {
        self.kind = kind
        self.interfaceKinds = interfaceKinds
        self.interfaceNames = interfaceNames
        self.pathStatus = pathStatus
        self.usesInterfaceKinds = usesInterfaceKinds
        self.timedOut = timedOut
    }

    /// 由可用接口类型集合构造结论（纯函数，单测入口）。
    /// `interfaceKinds == nil` 表示超时未拿到 path 快照。
    public static func classify(
        interfaceKinds: Set<NetworkInterfaceKind>?,
        interfaceNames: [String] = [],
        pathStatus: String? = nil,
        usesInterfaceKinds: Set<NetworkInterfaceKind>? = nil
    ) -> NetworkEnvironmentProbeResult {
        guard let interfaceKinds else {
            return NetworkEnvironmentProbeResult(
                kind: .unknown,
                interfaceKinds: nil,
                interfaceNames: interfaceNames,
                pathStatus: pathStatus,
                timedOut: true
            )
        }
        let kind: NetworkEnvironmentKind
        if let pathStatus, pathStatus != "satisfied" {
            // 数据已关 / 无网络：接口在列不证明路径可用，
            // 诚实 unknown（管线整批拦截写历史 + 通知），
            // 不误判 Wi-Fi 直刷、也不误判蜂窝转跳。
            kind = .unknown
        } else if usesInterfaceKinds?.contains(.cellular) == true,
                  usesInterfaceKinds?.contains(.wifi) != true {
            // 路径实际走蜂窝（Wi-Fi 接口在列但已连无网 /
            // 未关联时系统改走蜂窝）：判蜂窝走四步 / 转跳，
            // 不因 en0 在列误判 Wi-Fi 直刷后注入失败。
            kind = .cellular
        } else if interfaceKinds.contains(.wifi) {
            // Wi-Fi 优先：Wi-Fi + 蜂窝接口同时在列是常态
            // （蜂窝待命），底层实际走 Wi-Fi，不开关数据；
            // VPN 隧道遮蔽 usesInterfaceType(.wifi) 时靠
            // 接口在列兜底（路径不用蜂窝已在上一分支排除）。
            kind = .wifi
        } else if interfaceKinds.contains(.cellular) {
            kind = .cellular
        } else {
            // 无接口 / 仅 utun 等隧道 / 仅有线：不可知，不猜蜂窝。
            // 有线不冒充 Wi-Fi——旧同步判定对有线亦判非 Wi-Fi，
            // 本次不扩大直刷范围，诚实降级。
            kind = .unknown
        }
        return NetworkEnvironmentProbeResult(
            kind: kind,
            interfaceKinds: interfaceKinds,
            interfaceNames: interfaceNames,
            pathStatus: pathStatus,
            usesInterfaceKinds: usesInterfaceKinds,
            timedOut: false
        )
    }
}

/// 网络环境探测接缝：生产用 `NWPathNetworkEnvironmentProbe`，
/// 测试注入替身，不真联网也能钉死判定与降级语义。
public protocol NetworkEnvironmentProbing: Sendable {
    /// 等首个 path 更新判定环境；超时返回 `.unknown`，不抛错。
    func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult
}

extension NetworkEnvironmentProbing {
    /// 默认超时 2 秒（同 verifyToggle）：首个 path 更新通常
    /// 毫秒级到达，2 秒只兜冷启动 / 系统迟迟不回调的极端情况，
    /// 不让后台 intent 久等。
    public func probeNetworkEnvironment() async -> NetworkEnvironmentProbeResult {
        await probeNetworkEnvironment(timeout: 2.0)
    }
}

/// 生产探测：每次新建 `NWPathMonitor` 等首个 path 更新。
/// 不复用长驻 monitor——冷启动后台进程里长驻 monitor 的
/// `currentPath` 正是不可信的默认快照；新建 monitor 的首个
/// 回调才是系统给出的真实路径。
public struct NWPathNetworkEnvironmentProbe: NetworkEnvironmentProbing {
    private let logger: UnifiedLogger

    public init(logger: UnifiedLogger = .shared) {
        self.logger = logger
    }

    public func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult {
        let probeStarted = Date()
        let monitor = NWPathMonitor()
        let path = await withCheckedContinuation {
            (continuation: CheckedContinuation<NWPath?, Never>) in
            let box = ResumeOnceBox()
            monitor.pathUpdateHandler = { path in
                if box.claim() {
                    continuation.resume(returning: path)
                }
            }
            monitor.start(
                queue: DispatchQueue(label: "livestore.network.environment-probe")
            )
            DispatchQueue.global().asyncAfter(
                deadline: .now() + max(0, timeout)
            ) {
                if box.claim() {
                    continuation.resume(returning: nil)
                }
            }
        }
        monitor.cancel()

        guard let path else {
            logger.warning(
                "网络环境探测超时（\(timeout)s 未收到首个 path 更新），"
                    + "降级 unknown，不默认判蜂窝",
                category: .network
            )
            return NetworkEnvironmentProbeResult.classify(interfaceKinds: nil)
        }
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: Set(path.availableInterfaces.map {
                NetworkInterfaceKind($0.type)
            }),
            interfaceNames: path.availableInterfaces.map(\.name).sorted(),
            pathStatus: String(describing: path.status),
            usesInterfaceKinds: Set(
                NetworkInterfaceKind.allCases.filter { kind in
                    switch kind {
                    case .wifi: return path.usesInterfaceType(.wifi)
                    case .cellular: return path.usesInterfaceType(.cellular)
                    case .wiredEthernet:
                        return path.usesInterfaceType(.wiredEthernet)
                    case .other: return path.usesInterfaceType(.other)
                    }
                }
            )
        )
        if result.kind == .unknown {
            logger.warning(
                "网络环境探测无可识别接口（interfaces="
                    + "\(result.interfaceNames.joined(separator: ","))，"
                    + "status=\(result.pathStatus ?? "?")），降级 unknown",
                category: .network
            )
        } else {
            logger.info(
                "网络环境探测：\(result.kind.rawValue)"
                    + "（interfaces="
                    + "\(result.interfaceNames.joined(separator: ","))，"
                    + "uses=\((result.usesInterfaceKinds ?? []).map(\.rawValue).sorted().joined(separator: ","))，"
                    + "status=\(result.pathStatus ?? "?")，"
                    + "耗时 \(String(format: "%.2fs", Date().timeIntervalSince(probeStarted)))）",
                category: .network
            )
        }
        return result
    }

    private final class ResumeOnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.withLock {
                if claimed { return false }
                claimed = true
                return true
            }
        }
    }
}

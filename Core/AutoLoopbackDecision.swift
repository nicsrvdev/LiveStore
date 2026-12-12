// AutoLoopbackDecision.swift
//
// 自动开启回环的判定层（纯函数，无 UI 依赖）：
// - 开关关：旧判定不变（健康结论原样呈现，导入 / 源按钮
//   按原门控）。
// - 开关开 + 健康全绿（.healthy）：绿色线优先，不转跳。
// - 开关开 + 不绿 + 配对文件已加载 + 网络可达：黄色
//   （.degraded）呈现，需要时经转跳自动开启回环；
//   导入 / 源按钮仅 Wi-Fi 下按放宽条件可点，蜂窝下仍灰。
// - 结论未知（.unknown，尚未完成一次完整评估）不放宽：
//   没测过就不假定可转跳。
//
// 本文件只做判定，不读配置、不探测、不转跳；开关与单
// 指令名的持久化由 Configuration 负责，输入由健康管线
// （AppState 的 pairingFileLoaded / networkReachable /
// networkKind）供给。

import Foundation

/// 自动开启回环判定输入（健康管线供给的快照）。
public struct AutoLoopbackInputs: Sendable, Equatable {
    /// 健康语义结论（四核评估结果，未放宽的原始结论）。
    public var verdict: HealthVerdict
    /// 配对文件是否已加载（已应用到 minimuxer core；
    /// 握手失败 / 对端不可达也算已加载，未加载 / 应用
    /// 失败为 false）。
    public var pairingFileLoaded: Bool
    /// 网络是否可达（健康检查 net 项通过）。
    public var networkReachable: Bool
    /// 网络环境种类（Wi-Fi / 蜂窝 / 未知）。
    public var networkKind: NetworkEnvironmentKind

    public init(
        verdict: HealthVerdict,
        pairingFileLoaded: Bool = false,
        networkReachable: Bool = false,
        networkKind: NetworkEnvironmentKind = .unknown
    ) {
        self.verdict = verdict
        self.pairingFileLoaded = pairingFileLoaded
        self.networkReachable = networkReachable
        self.networkKind = networkKind
    }
}

/// 自动开启回环判定（纯函数）。
public enum AutoLoopbackDecision {

    /// 呈现用健康结论：开关关、全绿（.healthy，绿色线
    /// 优先）或未评估（.unknown）时原样返回；开关开且
    /// 配对文件已加载、网络可达时放宽为黄色（.degraded）；
    /// 其余原样返回（不满足转跳前提就不假黄）。
    public static func displayVerdict(
        enabled: Bool,
        inputs: AutoLoopbackInputs
    ) -> HealthVerdict {
        guard enabled,
              inputs.verdict != .healthy,
              inputs.verdict != .unknown,
              inputs.pairingFileLoaded,
              inputs.networkReachable
        else {
            return inputs.verdict
        }
        return .degraded
    }

    /// 是否需要经转跳自动开启回环：开关开、结论不绿且
    /// 已评估（非 .unknown）、配对文件已加载、网络可达。
    public static func needsLoopbackJump(
        enabled: Bool,
        inputs: AutoLoopbackInputs
    ) -> Bool {
        enabled
            && inputs.verdict != .healthy
            && inputs.verdict != .unknown
            && inputs.pairingFileLoaded
            && inputs.networkReachable
    }

    /// 导入 / 源按钮是否按放宽条件可点：满足转跳条件
    /// 且当前为 Wi-Fi；蜂窝下不放宽（仍灰）。
    public static func importSourceRelaxed(
        enabled: Bool,
        inputs: AutoLoopbackInputs
    ) -> Bool {
        needsLoopbackJump(enabled: enabled, inputs: inputs)
            && inputs.networkKind == .wifi
    }
}

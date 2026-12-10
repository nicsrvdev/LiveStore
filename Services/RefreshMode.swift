// RefreshMode.swift — LiveStore Phase 5
//
// 刷新网络模式判定（纯值类型，无副作用，可单测）。
//
// srv 决定（2026-12-08 22:45）：「LiveStore先不做蜂窝数据直接刷新
// 目前还没找个好的方案。如果在应用内用蜂窝数据刷新我们还是采取转跳
// 的方式」。据此 Silent 直刷与 override 直连两条绕过已移除，蜂窝
// 应用内刷新一律经 TurnOffData / TurnOnData 转跳；此前「必须保留
// Silent / override 直刷」的要求对 LiveStore 不再适用（replycore
// fork 不受影响）。判定顺序：
//
// 1. Wi-Fi 可用（且无蜂窝会话）→ 直刷，不开关数据。
// 2. 快捷指令蜂窝会话进行中（Begin/Continue/Finish）→
//    workflowToggle：自动续签让路、应用内批次整批拦截
//    （开关数据由快捷指令原生动作负责，管线不再挂起等
//    Continue 确认；分段管线由协调员驱动）。
// 3. 蜂窝（应用内）→ TurnOffData / TurnOnData 快捷指令跳转
//    开关数据（6 步）。不再有「直接尝试」回退：非 Wi-Fi 直连尝试
//    即蜂窝直刷，与上述决定冲突。
// 4. 网络环境不可知（探测超时 / 无可识别接口）→ 不转跳、不直刷，
//    管线诚实失败。旧同步快照在冷启动后台 / VPN 下会把 Wi-Fi
//    误判蜂窝并在后台 intent 里乱转跳；不可知时宁可明确失败、
//    等下次触发重探，也不猜。工作流会话优先于不可知：四步关
//    数据期间本就可能无任何接口，不能因此误杀锁屏续签。
//
// 环境结论来自共享异步探测 `NetworkEnvironmentProbing`
// （等首个 path 更新 + availableInterfaces 接口判定），不再读
// vendored minimuxer 的同步 `currentPath` 快照。
//
// override 对端 IP 配置本身保留——它仍是回环端点配置（连接配置），
// 只是刷新模式不再据其可达性直刷。cache-first peer selection 与
// excluded-peer-IP 列表在 vendored minimuxer fork 内部（Phase 4），
// 本层只消费 Wi-Fi 结论，不重复实现对端选择。

import Foundation

/// 模式判定输入快照（判定时刻的探测结论）。
public struct RefreshEnvironment: Sendable, Equatable {
    /// 网络环境种类（共享探测结论，含不可知降级）。
    public var networkKind: NetworkEnvironmentKind
    /// 快捷指令蜂窝续签会话进行中。
    public var hasActiveWorkflowSession: Bool

    /// 底层有 Wi-Fi 接口。
    public var isWiFiSatisfied: Bool { networkKind == .wifi }

    public init(
        networkKind: NetworkEnvironmentKind = .cellular,
        hasActiveWorkflowSession: Bool = false
    ) {
        self.networkKind = networkKind
        self.hasActiveWorkflowSession = hasActiveWorkflowSession
    }

    /// 旧布尔口径的兼容入口（测试替身等）：true = Wi-Fi，
    /// false = 蜂窝。生产路径一律用探测结论构造，
    /// 不可知必须显式传 `.unknown`，不经此入口猜测。
    public init(
        isWiFiSatisfied: Bool,
        hasActiveWorkflowSession: Bool = false
    ) {
        self.init(
            networkKind: isWiFiSatisfied ? .wifi : .cellular,
            hasActiveWorkflowSession: hasActiveWorkflowSession
        )
    }
}

/// 一次刷新实际走的网络模式。
public enum RefreshMode: String, Sendable, Equatable, CaseIterable {
    /// Wi-Fi 直刷。
    case directWiFi
    /// 快捷指令蜂窝会话进行中（开关由快捷指令负责；
    /// 应用内批次拦截、自动续签让路）。
    case workflowToggle
    /// TurnOffData / TurnOnData 快捷指令跳转开关数据。
    case shortcutJumps
    /// 网络环境不可知：不转跳（后台 intent 里乱转跳 TurnOffData
    /// 大概率失败）、不直刷（可能是蜂窝，与 srv 决定冲突），
    /// 管线整批诚实失败并写历史，等下次触发重新探测。
    case unknownNetwork

    /// 本模式是否真的会开关蜂窝数据（决定进度卡是否显示开关步，
    /// 以及 auto-renew 是否整轮跳过）。
    public var requiresDataToggle: Bool {
        self == .workflowToggle || self == .shortcutJumps
    }

    /// 写入刷新历史的方法：如实保留触发来源，不按网络模式
    /// 改写。应用内手动蜂窝转跳仍是应用内（.inAppManual），
    /// 不冒充快捷指令蜂窝（.intentCellular——该口径只属于
    /// 快捷指令四步工作流入口，调用方显式传入）；环境不可知
    /// 被整批拦截时同样保留来源口径，拦截原因由失败文案
    /// 说明，不靠改写方式标签。通知方式行与历史共用
    /// refresh.method.* 文案键，来源如实即标签如实。
    public func historyMethod(callerMethod: RefreshMethod) -> RefreshMethod {
        callerMethod
    }
}

/// 模式判定（纯函数）。
public enum RefreshModeDecision {
    /// 蜂窝会话 > Wi-Fi 直刷 > 蜂窝转跳 > 不可知诚实失败。
    /// 会话优先于一切：三步进行中应用内批次不得借 Wi-Fi
    /// 直刷与会话重复刷同一批，自动续签同样让路；关数据
    /// 期间可能无任何接口，探测 unknown 是预期状态。
    /// 见文件头注释与 srv 决定。
    public static func decide(_ environment: RefreshEnvironment) -> RefreshMode {
        if environment.hasActiveWorkflowSession {
            return .workflowToggle
        }
        if environment.networkKind == .wifi {
            return .directWiFi
        }
        if environment.networkKind == .cellular {
            return .shortcutJumps
        }
        return .unknownNetwork
    }
}

/// 应用内手动刷新执行前的提示决策（纯值，可单测）。
///
/// srv 2026-12-10 真机报告：应用内蜂窝刷新没有提示跳转快捷
/// 指令关数据——此前确认弹窗只挂在自动续签黄色药丸上，
/// ID 签页手动刷新（全部 / 单应用）直达管线，管线取完描述
/// 文件后才静默打开 TurnOffData；取描述文件全失败时连转跳
/// 都不会发生，用户只看到失败弹窗。据此手动入口执行前先按
/// 本决策提示：蜂窝转跳必先确认（取消不执行），总开关关 /
/// 网络不可知诚实告知且不执行（不转跳、不直刷）。
public enum ManualRefreshPromptDecision: Sendable, Equatable {
    /// 直接执行：Wi-Fi 直刷、蜂窝会话进行中（管线整批
    /// 拦截并如实报错，不在此弹窗）、或非手动触发（自动
    /// 指令 / 后台不经应用内入口；管线自身的拦截仍生效）。
    case proceed
    /// 蜂窝转跳：执行前弹确认，确认才转跳，取消不执行。
    case confirmCellularJump
    /// 蜂窝但转跳总开关关：诚实告知，不转跳、不直刷。
    case blockedCellularJumpDisabled
    /// 网络环境不可知：诚实告知，不转跳、不直刷。
    case blockedUnknownNetwork

    /// 是否需要向用户弹窗（确认或告知）。
    public var requiresPrompt: Bool { self != .proceed }
}

/// 手动刷新提示判定（纯函数）。
public enum ManualRefreshPromptGate {
    /// 只拦应用内手动触发；其余触发来源的确认 / 拦截语义
    /// 已在各自入口（药丸确认、四步工作流、管线拦截）定死，
    /// 不在此重复弹窗。
    public static func decide(
        mode: RefreshMode,
        method: RefreshMethod,
        isCellularJumpEnabled: Bool
    ) -> ManualRefreshPromptDecision {
        guard method == .inAppManual else { return .proceed }
        switch mode {
        case .directWiFi, .workflowToggle:
            return .proceed
        case .shortcutJumps:
            return isCellularJumpEnabled
                ? .confirmCellularJump
                : .blockedCellularJumpDisabled
        case .unknownNetwork:
            return .blockedUnknownNetwork
        }
    }
}

/// TurnOffData / TurnOnData 转跳隔离门（纯函数，可单测；
/// srv 2026-12-10 18:11 真机：快捷指令蜂窝续签误走应用内
/// 转跳管线，历史报「关闭蜂窝数据失败…请检查 TurnOffData」）。
/// 转跳只属于应用内用户确认路径：手动确认（inAppManual）
/// 或自动续签药丸确认（autoRefresh + 一次性授权）。快捷
/// 指令入口（intentWiFi / intentCellular）、后台与未确认
/// 自动续签永不转跳——蜂窝 intent 应走原生开关循环纸条，
/// 会话失效时诚实拦截，绝不降级成应用内转跳。
public enum ShortcutJumpGate {
    public static func isJumpAllowed(
        method: RefreshMethod,
        hasConfirmedAuthorization: Bool
    ) -> Bool {
        switch method {
        case .inAppManual:
            return true
        case .autoRefresh:
            return hasConfirmedAuthorization
        case .intentWiFi:
            return false
        case .intentCellular:
            return false
        case .background:
            return false
        case .silentCellular:
            return false
        case .directLoopback:
            return false
        case .autoRenewSkipped:
            return false
        }
    }
}

/// 蜂窝数据开关执行方（快捷指令跳转 + 持久化镜像恢复；
/// 快捷指令蜂窝会话的开关由工头原生动作负责，不经本协议）。
/// 刷新管线只依赖本协议，不直接碰 Shortcuts URL。
public protocol CellularDataToggling: AnyObject, Sendable {
    /// 是否有进行中的快捷指令蜂窝续签会话。
    var hasActiveWorkflowSession: Bool { get }

    /// 判定时刻的环境结论（共享异步探测 + 蜂窝会话）。
    func environment() async -> RefreshEnvironment

    /// 按模式在注入前关数据。
    ///
    /// - Returns: 数据确已被关（核实蜂窝接口消失、已关标记
    ///   核实属实、或探测不可知降级放行）且欠一次恢复时为
    ///   true；Wi-Fi 直刷 / 环境不可知（不需要开关）、或关
    ///   数据未确认（打开失败 / 超时 / 取消 / 无会话 / 核实
    ///   蜂窝接口仍在）时为 false。开关模式收到 false 时
    ///   管线必须整批不注入、逐应用记失败历史，并仍调用
    ///   `turnOnDataIfNeeded` 尝试恢复——不得丢弃返回值
    ///   无条件注入（P8-038）。
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool

    /// 恢复本轮关掉的数据（成功、失败、取消路径都必须调用）。
    /// 本方法是批次恢复执行方，完成后解除 in-flight 守卫，
    /// 回前台恢复路径此后才允许运行。
    func turnOnDataIfNeeded() async

    /// 崩溃恢复：上一轮进程死在数据关闭状态时恢复一次（启动/回前台）。
    /// 本轮转跳批次进行中时延后，不抢先开数据。打开 App
    /// 不得自动跳快捷指令（srv 2026-12-10）：前台恢复只
    /// 探针核实——数据其实开着清陈旧镜像，真关着记日志
    /// 保留镜像等下一次用户确认路径恢复，不补转跳。
    func restoreDataIfLeftOff() async

    /// 自动续签药丸确认后武装一次性转跳授权（autoRefresh
    /// 管线消费；未确认的自动续签翻蜂窝不得转跳）。
    func armShortcutJumpAuthorization()

    /// 消费一次性转跳授权（管线模式判定处调用）。
    func consumeShortcutJumpAuthorization() -> Bool
}

extension CellularDataToggling {
    public func armShortcutJumpAuthorization() {}
    public func consumeShortcutJumpAuthorization() -> Bool { false }
}

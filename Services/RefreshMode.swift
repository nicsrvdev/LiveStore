// RefreshMode.swift — LiveStore Phase 5
//
// 刷新网络模式判定（纯值类型，无副作用，可单测）。判定顺序与 base
// `CellularRefreshManager.turnOffDataIfNeeded` / `currentRefreshKind`
// 逐条一致，功能零退化：
//
// 1. Silent 开 → 应用内直刷，绝不开关数据、绝不跳 Shortcuts；压过一切，
//    包括进行中的四步工作流会话（会话会被告知直刷，Step 不等开关）。
// 2. Wi-Fi 可用 → 直刷，不开关数据。
// 3. 蜂窝刷新开 + 四步工作流会话进行中 → 快捷指令负责开关数据，管线在
//    开关点挂起等 Continue 确认（锁屏续签靠它）。
// 4. override 对端已设且可达 → 应用内直刷（与 Silent 是两条独立绕过，
//    检查顺序 Silent 在先；override 只探覆盖 IP，不可达不回退自动发现）。
// 5. 蜂窝刷新开 → TurnOffData / TurnOnData 快捷指令跳转开关数据。
// 6. 其余（蜂窝刷新关、无可用直连条件）→ 直接尝试，注入前回环探针
//    不通则快速失败，不假装成功。
//
// cache-first peer selection 与 excluded-peer-IP 列表在 vendored
// minimuxer fork 内部（Phase 4），本层只消费其结论（override 可达性、
// Wi-Fi 状态），不重复实现对端选择。

import Foundation

/// 模式判定输入快照（判定时刻的实时状态）。
public struct RefreshEnvironment: Sendable, Equatable {
    /// Silent Cellular Refresh 开关。
    public var isSilent: Bool
    /// Wi-Fi 路径可用。
    public var isWiFiSatisfied: Bool
    /// 四步蜂窝工作流会话进行中。
    public var hasActiveWorkflowSession: Bool
    /// override 对端 IP 已设置（非空）。
    public var isOverridePeerSet: Bool
    /// override 对端当前可达（仅在已设置时有意义）。
    public var isOverridePeerReachable: Bool
    /// 内置 Cellular Refresh（数据开关）总开关。
    public var isCellularRefreshEnabled: Bool

    public init(
        isSilent: Bool = false,
        isWiFiSatisfied: Bool = false,
        hasActiveWorkflowSession: Bool = false,
        isOverridePeerSet: Bool = false,
        isOverridePeerReachable: Bool = false,
        isCellularRefreshEnabled: Bool = false
    ) {
        self.isSilent = isSilent
        self.isWiFiSatisfied = isWiFiSatisfied
        self.hasActiveWorkflowSession = hasActiveWorkflowSession
        self.isOverridePeerSet = isOverridePeerSet
        self.isOverridePeerReachable = isOverridePeerReachable
        self.isCellularRefreshEnabled = isCellularRefreshEnabled
    }
}

/// 一次刷新实际走的网络模式。
public enum RefreshMode: String, Sendable, Equatable, CaseIterable {
    /// Silent 直刷（不开关数据、不跳转）。
    case directSilent
    /// Wi-Fi 直刷。
    case directWiFi
    /// override 直连刷新。
    case directOverride
    /// 四步工作流开关数据（快捷指令负责，管线挂起等确认）。
    case workflowToggle
    /// TurnOffData / TurnOnData 快捷指令跳转开关数据。
    case shortcutJumps
    /// 无开关条件，直接尝试（探针不通快速失败）。
    case direct

    /// 本模式是否真的会开关蜂窝数据（决定进度卡是否显示开关步）。
    public var requiresDataToggle: Bool {
        self == .workflowToggle || self == .shortcutJumps
    }

    /// 写入刷新历史的方法：调用方已明确标注来源（快捷指令/后台/自动）
    /// 时不改写；应用内手动触发时按实际模式细化。
    public func historyMethod(callerMethod: RefreshMethod) -> RefreshMethod {
        guard callerMethod == .inAppManual else { return callerMethod }
        switch self {
        case .directSilent:
            return .silentCellular
        case .directOverride:
            return .directLoopback
        case .workflowToggle, .shortcutJumps:
            return .intentCellular
        case .directWiFi, .direct:
            return .inAppManual
        }
    }
}

/// 模式判定（纯函数）。
public enum RefreshModeDecision {
    /// 按 base 顺序判定模式。见文件头注释的六条顺序。
    public static func decide(_ environment: RefreshEnvironment) -> RefreshMode {
        if environment.isSilent {
            return .directSilent
        }
        if environment.isWiFiSatisfied {
            return .directWiFi
        }
        if environment.isCellularRefreshEnabled, environment.hasActiveWorkflowSession {
            return .workflowToggle
        }
        if environment.isOverridePeerSet, environment.isOverridePeerReachable {
            return .directOverride
        }
        if environment.isCellularRefreshEnabled {
            return .shortcutJumps
        }
        return .direct
    }
}

/// 蜂窝数据开关执行方（Phase 5 Wave 2 实现：快捷指令跳转 + 四步工作流
/// 挂起确认 + 持久化镜像恢复）。刷新管线只依赖本协议，不直接碰
/// Shortcuts URL 或工作流会话。
public protocol CellularDataToggling: AnyObject, Sendable {
    /// 是否有进行中的四步工作流会话。
    var hasActiveWorkflowSession: Bool { get }

    /// 判定时刻的环境快照（Silent / Wi-Fi / 会话 / override / 总开关）。
    func environment() async -> RefreshEnvironment

    /// 按模式在注入前关数据。
    ///
    /// - Returns: 数据确已被关（或工作流已确认关）且欠一次恢复时为
    ///   true；直刷模式、或开关失败时为 false。开关失败不抛错——
    ///   管线靠注入前回环探针快速失败并如实报错（base 行为）。
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool

    /// 恢复本轮关掉的数据（成功、失败、取消路径都必须调用）。
    func turnOnDataIfNeeded() async

    /// 崩溃恢复：上一轮进程死在数据关闭状态时恢复一次（启动/回前台）。
    func restoreDataIfLeftOff() async
}

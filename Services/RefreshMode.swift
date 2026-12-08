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
// 1. Wi-Fi 可用 → 直刷，不开关数据（4 步）。
// 2. 四步工作流会话进行中 → 快捷指令负责开关数据，管线在开关点
//    挂起等 Continue 确认（锁屏续签靠它；srv 未说动，保留原样）。
// 3. 其余（蜂窝应用内）→ TurnOffData / TurnOnData 快捷指令跳转
//    开关数据（6 步）。不再有「直接尝试」回退：非 Wi-Fi 直连尝试
//    即蜂窝直刷，与上述决定冲突。
//
// override 对端 IP 配置本身保留——它仍是回环端点配置（连接配置），
// 只是刷新模式不再据其可达性直刷。cache-first peer selection 与
// excluded-peer-IP 列表在 vendored minimuxer fork 内部（Phase 4），
// 本层只消费 Wi-Fi 结论，不重复实现对端选择。

import Foundation

/// 模式判定输入快照（判定时刻的实时状态）。
public struct RefreshEnvironment: Sendable, Equatable {
    /// Wi-Fi 路径可用。
    public var isWiFiSatisfied: Bool
    /// 四步蜂窝工作流会话进行中。
    public var hasActiveWorkflowSession: Bool

    public init(
        isWiFiSatisfied: Bool = false,
        hasActiveWorkflowSession: Bool = false
    ) {
        self.isWiFiSatisfied = isWiFiSatisfied
        self.hasActiveWorkflowSession = hasActiveWorkflowSession
    }
}

/// 一次刷新实际走的网络模式。
public enum RefreshMode: String, Sendable, Equatable, CaseIterable {
    /// Wi-Fi 直刷。
    case directWiFi
    /// 四步工作流开关数据（快捷指令负责，管线挂起等确认）。
    case workflowToggle
    /// TurnOffData / TurnOnData 快捷指令跳转开关数据。
    case shortcutJumps

    /// 本模式是否真的会开关蜂窝数据（决定进度卡是否显示开关步，
    /// 以及 auto-renew 是否整轮跳过）。
    public var requiresDataToggle: Bool {
        self == .workflowToggle || self == .shortcutJumps
    }

    /// 写入刷新历史的方法：调用方已明确标注来源（快捷指令/后台/自动）
    /// 时不改写；应用内手动触发时按实际模式细化。
    public func historyMethod(callerMethod: RefreshMethod) -> RefreshMethod {
        guard callerMethod == .inAppManual else { return callerMethod }
        switch self {
        case .workflowToggle, .shortcutJumps:
            return .intentCellular
        case .directWiFi:
            return .inAppManual
        }
    }
}

/// 模式判定（纯函数）。
public enum RefreshModeDecision {
    /// Wi-Fi 直刷 > 工作流会话 > 转跳。见文件头注释与 srv 决定。
    public static func decide(_ environment: RefreshEnvironment) -> RefreshMode {
        if environment.isWiFiSatisfied {
            return .directWiFi
        }
        if environment.hasActiveWorkflowSession {
            return .workflowToggle
        }
        return .shortcutJumps
    }
}

/// 蜂窝数据开关执行方（Phase 5 Wave 2 实现：快捷指令跳转 + 四步工作流
/// 挂起确认 + 持久化镜像恢复）。刷新管线只依赖本协议，不直接碰
/// Shortcuts URL 或工作流会话。
public protocol CellularDataToggling: AnyObject, Sendable {
    /// 是否有进行中的四步工作流会话。
    var hasActiveWorkflowSession: Bool { get }

    /// 判定时刻的环境快照（Wi-Fi / 工作流会话）。
    func environment() async -> RefreshEnvironment

    /// 按模式在注入前关数据。
    ///
    /// - Returns: 数据确已被关（或工作流已确认关）且欠一次恢复时为
    ///   true；Wi-Fi 直刷模式、或开关失败时为 false。开关失败不抛错——
    ///   管线靠注入前回环探针快速失败并如实报错（base 行为）。
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool

    /// 恢复本轮关掉的数据（成功、失败、取消路径都必须调用）。
    func turnOnDataIfNeeded() async

    /// 崩溃恢复：上一轮进程死在数据关闭状态时恢复一次（启动/回前台）。
    func restoreDataIfLeftOff() async
}

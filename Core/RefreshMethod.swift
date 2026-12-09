// RefreshMethod.swift — LiveStore Phase 5
//
// 刷新方式。原定义在 `Services/RefreshService.swift`；Phase 5 数据层
// （Core DatabaseStack 刷新历史）也要用它，按依赖方向（Core 不引用
// Services）移到 Core，类型名与取值不变。
// 与刷新历史（`RefreshAttempt.method`）的取值保持一致；新增方式时两边同步加。

import Foundation

/// 刷新方式。
public enum RefreshMethod: String, Sendable, Equatable, CaseIterable {
    /// 应用内手动刷新。
    case inAppManual
    /// 快捷指令经 WiFi 刷新。
    case intentWiFi
    /// 快捷指令经蜂窝刷新。
    case intentCellular
    /// 静默蜂窝刷新。srv 2026-12-08 决定 LiveStore 先不做蜂窝直刷，
    /// 不再产生新记录；保留取值仅为读回旧刷新历史并正确显示。
    case silentCellular
    /// override 直连刷新。同上：不再产生新记录，仅兼容旧历史。
    case directLoopback
    /// 后台刷新。
    case background
    /// 打开应用时自动刷新。
    case autoRefresh
    /// 自动续签已跳过：满间隔检查时全部应用剩余均大于设定
    /// 剩余天数，未执行续签（srv 2026-12-10）。不是一次刷新
    /// 尝试：不推进任何应用的刷新/过期日，历史行以中性
    /// 「跳过」形态呈现，不算成功也不算失败。
    case autoRenewSkipped
}

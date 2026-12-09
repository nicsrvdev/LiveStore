// RefreshCenterStore.swift — LiveStore Phase 1 接口层
//
// 刷新中心（RefreshCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §2 Refresh · 单应用刷新（重签 + 重装）
// - FEATURE_INVENTORY §2 Refresh · 全部应用刷新
// - FEATURE_INVENTORY §2 Refresh · 后台刷新（Background Fetch / 后台任务内刷新全部应用）
// - FEATURE_INVENTORY §2 Refresh · 后台刷新开关 / 禁用空闲超时
// - FEATURE_INVENTORY §2 Refresh · [FORK] 刷新记录（每次刷新记方法/结果/时间，Core Data）
// - FEATURE_INVENTORY §2 Refresh · [FORK] My Apps 顶部刷新历史头（上次刷新 · 方式 · 时间，可点开历史）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 单步进卡片（每任务一张嵌入式进度卡，下载 4 步 / 刷新 4 步 / 跳转 6 步）
// - FEATURE_INVENTORY §2 Refresh · 刷新状态机（prepare → network → download → sign → install → verify → done，含超时）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 四核健康 verdict（net / vpn / ping / pairing 为核心，ipsec 仅在适用时计入，DDI/JIT 不计入）
// - FEATURE_INVENTORY §2 Refresh · 健康检查页（网络/VPN/IPSec/Ping/配对/DDI 六项状态 + isReady 带重试的 UDID 握手）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 静默蜂窝刷新 — Cancelled
//   （srv 2026-12-08 决定：暂无好方案先不做，应用内蜂窝刷新走转跳）
// - FEATURE_INVENTORY §2 Refresh · [FORK] override 直连刷新 — Cancelled
//   （同上；override 对端 IP 保留为回环端点配置，不再据此直刷）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 缓存优先对端选择（有缓存先探缓存 IP，冷启动/模式变化才全量推导）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 排除对端 IP 列表（单个 IP + CIDR，仅 IPv4，自动发现时跳过，override 端点不受影响）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 内置 Cellular Refresh（经 TurnOffData / TurnOnData 快捷指令开关蜂窝数据）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 四步蜂窝续签工作流（Begin / Continue / Finish + Step，锁屏可用）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 06:00 自动化（锁屏定时自动续签）
// - FEATURE_INVENTORY §2 Refresh · 续签通知设置（开关 + 通知方式选择）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 通知点按（点续签通知打开应用内 SideStore 界面）
// - FEATURE_INVENTORY §2 Refresh · 刷新进度查询 / 取消 / 任务分组
// - FEATURE_INVENTORY §2 Refresh · 安装描述文件有界重试（仅 device socket io failed，最多 3 次）
// - FEATURE_INVENTORY §2 Refresh · 刷新失败处理 / 错误映射与日志
// - FEATURE_INVENTORY §2 Refresh · [FORK] LC 自动续签（打开时剩余小于设定天数自动刷新，蜂窝黄色提醒点按确认转跳）

import Combine
import Foundation

/// 刷新中心状态快照（只读）。
public struct RefreshCenterSnapshot: Sendable, Equatable {
    /// 健康检查汇总结果（nil 表示尚未检查）。
    public var healthResult: HealthCheckResult?
    /// 最近一次全部刷新汇总结果（nil 表示无记录）。
    public var lastRefreshAllResult: RefreshAllResult?
    /// 是否正在刷新。
    public var isRefreshing: Bool

    /// 创建一个刷新中心状态快照。
    public init(
        healthResult: HealthCheckResult? = nil,
        lastRefreshAllResult: RefreshAllResult? = nil,
        isRefreshing: Bool = false
    ) {
        self.healthResult = healthResult
        self.lastRefreshAllResult = lastRefreshAllResult
        self.isRefreshing = isRefreshing
    }
}

/// 刷新中心 Store 协议。
@MainActor
public protocol RefreshCenterStore: AnyObject, ObservableObject {
    /// 当前刷新中心状态快照（只读）。
    var snapshot: RefreshCenterSnapshot { get }

    /// 刷新单个应用。
    ///
    /// - Parameter bundleID: 待刷新应用的 Bundle ID。
    /// - Returns: 本次刷新的结果。
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refresh(bundleID: String) async throws -> RefreshResult

    /// 刷新全部应用。
    ///
    /// - Returns: 全部应用刷新的汇总结果。
    /// - Throws: 整体无法启动时抛出 Core 的 `AppError`。
    func refreshAll(
        method: RefreshMethod
    ) async throws -> RefreshAllResult

    /// 取消一个正在进行的刷新任务。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 取消失败时抛出 Core 的 `AppError`。
    func cancelRefresh(bundleID: String) async throws

    /// 执行一次完整健康检查。
    ///
    /// - Throws: 检查过程出错时抛出 Core 的 `AppError`。
    func runHealthCheck() async throws
}

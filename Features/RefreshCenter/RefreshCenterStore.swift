// RefreshCenterStore.swift
//
// 刷新中心（RefreshCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
//
//   （srv 2026-12-08 决定：暂无好方案先不做，应用内蜂窝刷新走转跳）
//   （同上；override 对端 IP 保留为回环端点配置，不再据此直刷）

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

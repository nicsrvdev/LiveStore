// RefreshService.swift — LiveStore Phase 1 接口层
//
// 刷新 / 续签服务接口。对应 FEATURE_INVENTORY §2 Refresh。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 刷新方式。
///
/// 与刷新历史（`RefreshAttempt.method`）的取值保持一致；新增方式时两边同步加。
public enum RefreshMethod: String, Sendable, Equatable, CaseIterable {
    /// 应用内手动刷新。
    case inAppManual
    /// 快捷指令经 WiFi 刷新。
    case intentWiFi
    /// 快捷指令经蜂窝刷新。
    case intentCellular
    /// 静默蜂窝刷新（不经 Shortcuts 跳转，应用内直刷）。
    case silentCellular
    /// override 直连刷新（回环可达时跳过数据开关）。
    case directLoopback
    /// 后台刷新。
    case background
    /// 打开应用时自动刷新。
    case autoRefresh
}

/// 单个应用的刷新结果。
public struct RefreshResult: Sendable, Equatable {
    /// 被刷新应用的 Bundle ID。
    public var bundleIdentifier: String
    /// 是否成功。
    public var isSuccess: Bool
    /// 本次刷新使用的方式。
    public var method: RefreshMethod
    /// 刷新完成时间。
    public var finishedAt: Date
    /// 失败时的错误描述（成功时为 nil）。
    public var errorDescription: String?
    /// 刷新后证书剩余天数（成功时有值）。
    public var daysRemaining: Int?

    /// 创建一个刷新结果。
    public init(
        bundleIdentifier: String,
        isSuccess: Bool,
        method: RefreshMethod,
        finishedAt: Date,
        errorDescription: String? = nil,
        daysRemaining: Int? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isSuccess = isSuccess
        self.method = method
        self.finishedAt = finishedAt
        self.errorDescription = errorDescription
        self.daysRemaining = daysRemaining
    }
}

/// 全部应用刷新的汇总结果。
public struct RefreshAllResult: Sendable, Equatable {
    /// 每个应用的刷新结果。
    public var results: [RefreshResult]
    /// 成功的应用数。
    public var successCount: Int
    /// 失败的应用数。
    public var failureCount: Int
    /// 汇总完成时间。
    public var finishedAt: Date

    /// 创建一个汇总结果。
    public init(results: [RefreshResult], finishedAt: Date) {
        self.results = results
        self.successCount = results.filter { $0.isSuccess }.count
        self.failureCount = results.filter { !$0.isSuccess }.count
        self.finishedAt = finishedAt
    }
}

/// 刷新服务协议。
///
/// 覆盖单应用刷新、全部应用刷新与刷新状态查询；刷新历史的读写由 Core 的
/// DatabaseStack 承载，本协议只返回当次结果，不直接操作历史表。
public protocol RefreshService: AnyObject, Sendable {
    /// 刷新单个应用（重签 + 重装）。
    ///
    /// - Parameter bundleID: 待刷新应用的 Bundle ID。
    /// - Returns: 本次刷新的结果。
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refresh(bundleID: String) async throws -> RefreshResult

    /// 刷新全部应用。
    ///
    /// - Returns: 全部应用刷新的汇总结果（单个应用失败不中断其余应用）。
    /// - Throws: 整体无法启动（如无配对、无网络）时抛出 Core 的 `AppError`。
    func refreshAll() async throws -> RefreshAllResult

    /// 查询一个应用的当前刷新状态。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Returns: 该应用正在运行的刷新任务；无进行中任务时为 nil。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    /// - Note: 任务类型为 Core 的 `UnifiedTask`，本文件不重定义。
    func refreshStatus(bundleID: String) async throws -> UnifiedTask?

    /// 取消一个正在进行的刷新任务。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 取消失败时抛出 Core 的 `AppError`。
    func cancelRefresh(bundleID: String) async throws
}

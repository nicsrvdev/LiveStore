// RefreshService.swift — LiveStore Phase 1 接口层 / Phase 5 实现
//
// 刷新 / 续签服务接口。对应 FEATURE_INVENTORY §2 Refresh。
// 本文件只定义协议与轻量值类型；实现在 `RefreshServiceImpl.swift`
//（Phase 5）。`RefreshMethod` 已移到 Core（数据层刷新历史要用）。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Implemented（未真机验收）。

import Foundation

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
    /// 刷新后描述文件剩余天数（成功时有值；按新描述
    /// 文件 ExpirationDate 算，不按证书到期日）。
    public var daysRemaining: Int?
    /// 应用显示名（通知详情行用；未知为 nil，通知退化
    /// 显示 Bundle ID）。
    public var displayName: String?
    /// 刷新后描述文件到期时刻（成功且实读到新描述文件
    /// 时有值；通知据此报「几天几小时」剩余时长。客人
    /// 重签不填——其口径是证书到期日，不冒充描述文件）。
    public var expirationDate: Date?

    /// 创建一个刷新结果。
    public init(
        bundleIdentifier: String,
        isSuccess: Bool,
        method: RefreshMethod,
        finishedAt: Date,
        errorDescription: String? = nil,
        daysRemaining: Int? = nil,
        displayName: String? = nil,
        expirationDate: Date? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isSuccess = isSuccess
        self.method = method
        self.finishedAt = finishedAt
        self.errorDescription = errorDescription
        self.daysRemaining = daysRemaining
        self.displayName = displayName
        self.expirationDate = expirationDate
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
/// 覆盖单应用刷新、全部应用刷新与刷新状态查询。刷新语义（Phase 5
/// 计划 §1–§2）：侧载应用 = 取新描述文件 + 回环注入 + 落盘，不重装、
/// 不本地重签冒充；客人应用 = 就地重签。每次尝试都写刷新历史。
/// 单应用失败不抛错，结果里 `isSuccess == false` 并带原因；只有
/// 基础设施不可用（数据库读不出等）才抛 `AppError`。
public protocol RefreshService: AnyObject, Sendable {
    /// 刷新单个应用。
    ///
    /// - Parameters:
    ///   - bundleID: 待刷新应用的 Bundle ID。
    ///   - method: 触发来源（写入刷新历史；应用内手动时按实际网络
    ///     模式细化，见 `RefreshMode.historyMethod`）。
    /// - Returns: 本次刷新的结果（失败也在结果里，不抛错）。
    func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult

    /// 刷新全部活动侧载应用（过期日升序，数据开关整批只开关一次）。
    ///
    /// - Parameter method: 触发来源。
    /// - Returns: 汇总结果（单个应用失败不中断其余应用）。
    func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult

    /// 是否有刷新批次正在运行（auto-renew 让路判断用）。
    var isRefreshing: Bool { get async }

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

// MARK: - 应用内手动触发的无 method 重载（既有调用方）

public extension RefreshService {
    /// 应用内手动刷新单个应用。
    func refresh(bundleID: String) async throws -> RefreshResult {
        try await refresh(bundleID: bundleID, method: .inAppManual)
    }

    /// 应用内手动刷新全部应用。
    func refreshAll() async throws -> RefreshAllResult {
        try await refreshAll(method: .inAppManual)
    }
}

// BackgroundTaskService.swift — LiveStore Phase 1 接口层
//
// 后台任务服务接口。对应 FEATURE_INVENTORY §8 Automation · 后台音频保活服务 /
// 后台定位服务 / 扩展后台任务，以及 §2 Refresh · 后台刷新。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 接口级约束：状态持久化 / 恢复 / 幂等——后台任务被系统杀死后重启时，
// 必须能从持久化状态恢复且不重复执行已完成步骤。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 后台任务状态。
///
/// 持久化用的任务快照；系统杀死进程后重启时凭此恢复。
public struct BackgroundTaskState: Sendable, Equatable, Codable {
    /// 任务标识（与 Core `UnifiedTask` 的标识一致）。
    public var taskIdentifier: String
    /// 任务类型（如 "refreshAll"、"backgroundRefresh"）。
    public var taskKind: String
    /// 已完成的步骤数（用于恢复后跳过已完成步骤，保证幂等）。
    public var completedSteps: Int
    /// 总步骤数。
    public var totalSteps: Int
    /// 最后更新时间。
    public var updatedAt: Date

    /// 创建一个后台任务状态。
    public init(
        taskIdentifier: String,
        taskKind: String,
        completedSteps: Int,
        totalSteps: Int,
        updatedAt: Date
    ) {
        self.taskIdentifier = taskIdentifier
        self.taskKind = taskKind
        self.completedSteps = completedSteps
        self.totalSteps = totalSteps
        self.updatedAt = updatedAt
    }
}

/// 后台任务服务协议。
///
/// 约束：
///
/// 1. 状态持久化——任务每完成一步即持久化 `BackgroundTaskState`；
/// 2. 恢复——进程重启后调用 `restoreTasks()` 取回未完成任务；
/// 3. 幂等——恢复后的任务从 `completedSteps` 继续执行，已完成步骤不得重复执行
///    （如已注入的描述文件不得重复注入、已签名的包不得重复签名）。
public protocol BackgroundTaskService: AnyObject, Sendable {
    /// 持久化一个后台任务的状态。
    ///
    /// - Parameter state: 待持久化的任务状态。
    /// - Throws: 持久化失败时抛出 Core 的 `AppError`。
    func persistTaskState(_ state: BackgroundTaskState) async throws

    /// 恢复全部未完成的后台任务状态。
    ///
    /// - Returns: 未完成任务的状态列表。
    /// - Throws: 恢复失败时抛出 Core 的 `AppError`。
    func restoreTasks() async throws -> [BackgroundTaskState]

    /// 标记一个后台任务已完成（持久化状态可清除）。
    ///
    /// - Parameter taskIdentifier: 任务标识。
    /// - Throws: 标记失败时抛出 Core 的 `AppError`。
    func markTaskCompleted(taskIdentifier: String) async throws

    /// 开始一个扩展后台任务（延长刷新窗口）。
    ///
    /// - Parameter taskIdentifier: 任务标识。
    /// - Throws: 启动失败时抛出 Core 的 `AppError`。
    func beginExtendedBackgroundTask(taskIdentifier: String) async throws

    /// 结束一个扩展后台任务。
    ///
    /// - Parameter taskIdentifier: 任务标识。
    func endExtendedBackgroundTask(taskIdentifier: String) async
}

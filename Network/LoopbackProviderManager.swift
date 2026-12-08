// LoopbackProviderManager.swift — LiveStore Phase 1 接口层
//
// 回环 Provider 管理器接口。对应 FEATURE_INVENTORY §3 Network · 连接配置页 /
// 连接模式判定，以及 §2 Refresh · 缓存优先对端选择。
// 本文件只定义协议，不含实现；实现见
// `MinimuxerLoopbackProviderManager`（Phase 4）。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Implemented（MinimuxerLoopbackProviderManager，Phase 4）。

import Foundation

/// 回环 Provider 管理器协议。
///
/// 管理当前生效的回环 Provider，并约束切换行为：
///
/// 1. 切换时保留任务状态——切换不得丢弃 Core `TaskManager` 中进行中的任务，
///    切换后任务继续归属同一任务记录；
/// 2. 不在任务执行中切断连接——若存在进行中的刷新 / 安装任务，切换必须
///    等待任务结束或由调用方显式取消任务后进行，管理器本身不得在任务
///    执行中途断开底层连接；
/// 3. 切换失败时保持旧 Provider 继续工作，不得留下“无 Provider” 的空档。
public protocol LoopbackProviderManager: AnyObject, Sendable {
    /// 当前生效的回环 Provider；未配置时为 nil。
    var currentProvider: (any LoopbackProvider)? { get }

    /// 已注册的回环 Provider 描述符列表。
    var availableProviders: [LoopbackProviderDescriptor] { get }

    /// 注册一个回环 Provider 描述符（供 Phase 4 接入具体回环工具时调用）。
    ///
    /// - Parameter descriptor: 待注册的描述符。
    /// - Throws: 描述符非法或标识重复时抛出 Core 的 `AppError`。
    func registerProvider(_ descriptor: LoopbackProviderDescriptor) async throws

    /// 切换当前回环 Provider。
    ///
    /// 切换时保留任务状态；若存在进行中的任务，切换必须等待任务结束，
    /// 不得在任务执行中切断连接。
    /// - Parameter identifier: 目标 Provider 的标识。
    /// - Throws: 目标不存在或切换失败时抛出 Core 的 `AppError`；
    ///   失败时旧 Provider 保持生效。
    func switchProvider(to identifier: String) async throws

    /// 查询当前是否存在进行中的任务（供切换前判断）。
    ///
    /// - Returns: 存在进行中任务为 true。
    func hasRunningTasks() async -> Bool
}

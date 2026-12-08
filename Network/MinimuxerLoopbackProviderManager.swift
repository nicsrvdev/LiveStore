// MinimuxerLoopbackProviderManager.swift — LiveStore Phase 4 网络实现
//
// 回环 Provider 管理器（D-17）：当前只管理一个回环 Provider
//（`MinimuxerLoopbackProvider`，标识 "loopback"）；回环工具可替换
//（D-01）——替换时换实现，不在运行时挂多个。
//
// 切换约束（接口约定）：
// - 切换不丢任务：切换前后任务仍归属同一 `TaskManager` 记录；
// - 不在任务执行中切断连接：切到同一 Provider 是无操作成功，
//   不触碰连接；切到未知标识直接抛错，不动现行 Provider；
// - 切换失败保持旧 Provider：未知标识抛错后现行 Provider 不变，
//   不留下“无 Provider”的空档。
//
// 状态：Implemented（未真机验收）。

import Foundation

/// 单回环 Provider 的管理器。
public final class MinimuxerLoopbackProviderManager: LoopbackProviderManager, @unchecked Sendable {

    private let provider: MinimuxerLoopbackProvider
    private let taskManager: any TaskManager
    private let logger = UnifiedLogger.shared

    private let lock = NSLock()
    private var _descriptors: [LoopbackProviderDescriptor]
    private var _currentIdentifier: String?

    /// 创建一个回环 Provider 管理器。
    ///
    /// 构造时即注册回环描述符并生效（管理器只持有这一个 Provider 实例；
    /// `registerProvider` 留给以后接入更多回环工具时用）。
    ///
    /// - Parameters:
    ///   - provider: 唯一回环 Provider 实例。
    ///   - taskManager: 任务管理器（切换前查进行中任务用）。
    public init(provider: MinimuxerLoopbackProvider, taskManager: any TaskManager) {
        self.provider = provider
        self.taskManager = taskManager
        self._descriptors = [
            LoopbackProviderDescriptor(
                identifier: provider.identifier,
                displayName: LocalizedText.string("loopback.provider.displayName"),
                configurationSchema: [
                    "remoteServerIp": LoopbackEndpoint.default.host,
                    "tunnelOverridePeerIp": "",
                ]
            )
        ]
        self._currentIdentifier = provider.identifier
    }

    /// 当前生效的回环 Provider；未注册时为 nil。
    public var currentProvider: (any LoopbackProvider)? {
        lock.withLock { _currentIdentifier == nil ? nil : provider }
    }

    /// 已注册的回环 Provider 描述符列表。
    public var availableProviders: [LoopbackProviderDescriptor] {
        lock.withLock { _descriptors }
    }

    /// 注册一个回环 Provider 描述符。
    ///
    /// 只接受标识为 "loopback" 的描述符（管理器只持有这一个 Provider 实例，
    /// 无法提供其它标识的 Provider）；回环描述符在构造时已注册，
    /// 再次注册同一标识抛错。
    public func registerProvider(_ descriptor: LoopbackProviderDescriptor) async throws {
        guard descriptor.identifier == provider.identifier else {
            throw AppError.validation(
                reason: LocalizedText.string("loopback.error.onlyLoopbackSupported", descriptor.identifier))
        }
        let becameCurrent = try lock.withLock {
            guard !_descriptors.contains(where: { $0.identifier == descriptor.identifier }) else {
                throw AppError.validation(reason: LocalizedText.string("loopback.error.providerAlreadyRegistered", descriptor.identifier))
            }
            _descriptors.append(descriptor)
            if _currentIdentifier == nil {
                _currentIdentifier = descriptor.identifier
                return true
            }
            return false
        }
        if becameCurrent {
            logger.info("回环 Provider 已注册并生效：\(descriptor.identifier)", category: .network)
        }
    }

    /// 切换当前回环 Provider。
    ///
    /// 切到 "loopback" 是无操作成功（同一实例，不触碰连接、不丢任务）；
    /// 切到其它标识抛错，现行 Provider 保持不变。
    public func switchProvider(to identifier: String) async throws {
        guard identifier == provider.identifier else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.unknownProvider", identifier))
        }
        lock.withLock {
            if _currentIdentifier != identifier {
                _currentIdentifier = identifier
            }
        }
    }

    /// 查询当前是否存在进行中的任务（pending / running / waiting 算进行中）。
    public func hasRunningTasks() async -> Bool {
        let tasks = await taskManager.allTasks()
        return tasks.contains { task in
            task.status == .pending || task.status == .running || task.status == .waiting
        }
    }
}

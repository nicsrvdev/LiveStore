// BackgroundTaskServiceImpl.swift — LiveStore Phase 5 Wave 4
//
// 后台任务服务实现：
// - 持久化任务状态（App Group JSON）：每步落盘，进程被杀后
//   `restoreTasks` 取回未完成任务，幂等续跑由调用方按
//   completedSteps 跳过已完成步骤。
// - 扩展后台任务：`beginBackgroundTask` 延长刷新窗口，过期自动
//   结束并记录。
// - BGAppRefreshTask：注册 + 调度后台刷新全部应用。iOS 决定实际
//   执行时机，本层不承诺 iOS 不保证的定时；锁屏定时续签靠
//   Shortcuts 06:00 自动化 + 四步工作流。
// 后台音频/定位保活已由 CZFHostKeepAlive 承载，不在此重复。

import BackgroundTasks
import Foundation
import UIKit

/// 后台任务服务实现。
public final class BackgroundTaskServiceImpl: BackgroundTaskService, @unchecked Sendable {

    /// BGAppRefreshTask 标识（Info.plist BGTaskSchedulerPermittedIdentifiers
    /// 已含 com.livestore.app.bgtask.*）。
    public static let refreshTaskIdentifier = "com.livestore.app.bgtask.refresh"

    private let stateFileURL: URL?
    private let configuration: Configuration
    private let logger: UnifiedLogger
    private let lock = NSLock()
    private var states: [String: BackgroundTaskState] = [:]
    private var didLoadStates = false
    private var extendedTasks: [String: UIBackgroundTaskIdentifier] = [:]
    private var refreshHandler: (@Sendable () async -> Void)?

    public init(
        configuration: Configuration,
        stateFileURL: URL? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.stateFileURL = stateFileURL ?? Self.defaultStateFileURL()
        self.logger = logger
    }

    private static func defaultStateFileURL() -> URL? {
        let directory = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return directory?.appendingPathComponent("BackgroundTaskStates.json")
    }

    // MARK: - 状态持久化 / 恢复 / 幂等

    public func persistTaskState(_ state: BackgroundTaskState) async throws {
        lock.withLock {
            loadStatesLocked()
            states[state.taskIdentifier] = state
            persistStatesLocked()
        }
    }

    public func restoreTasks() async throws -> [BackgroundTaskState] {
        lock.withLock {
            loadStatesLocked()
            return states.values
                .filter { $0.completedSteps < $0.totalSteps }
                .sorted { $0.updatedAt < $1.updatedAt }
        }
    }

    public func markTaskCompleted(taskIdentifier: String) async throws {
        lock.withLock {
            loadStatesLocked()
            states.removeValue(forKey: taskIdentifier)
            persistStatesLocked()
        }
    }

    private func loadStatesLocked() {
        guard !didLoadStates else { return }
        didLoadStates = true
        guard let stateFileURL,
              let data = try? Data(contentsOf: stateFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let saved = try? decoder.decode([BackgroundTaskState].self, from: data) {
            states = Dictionary(uniqueKeysWithValues: saved.map { ($0.taskIdentifier, $0) })
        }
    }

    private func persistStatesLocked() {
        guard let stateFileURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(Array(states.values)) {
            try? data.write(to: stateFileURL, options: [.atomic])
        }
    }

    // MARK: - 扩展后台任务

    public func beginExtendedBackgroundTask(taskIdentifier: String) async throws {
        let identifier = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: taskIdentifier) { [weak self] in
                self?.logger.warning(
                    "扩展后台任务过期：\(taskIdentifier)", category: .automation
                )
                Task { await self?.endExtendedBackgroundTask(taskIdentifier: taskIdentifier) }
            }
        }
        guard identifier != .invalid else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.extendedBackgroundTaskStartFailed", taskIdentifier))
        }
        lock.withLock { extendedTasks[taskIdentifier] = identifier }
    }

    public func endExtendedBackgroundTask(taskIdentifier: String) async {
        let identifier = lock.withLock { extendedTasks.removeValue(forKey: taskIdentifier) }
        guard let identifier, identifier != .invalid else { return }
        await MainActor.run {
            UIApplication.shared.endBackgroundTask(identifier)
        }
    }

    // MARK: - BGAppRefreshTask

    /// 注册后台刷新任务（启动时调用一次）并接线刷新入口。
    public func registerBackgroundRefresh(
        handler: @escaping @Sendable () async -> Void
    ) {
        lock.withLock { refreshHandler = handler }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.refreshTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let self, let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundRefresh(refreshTask)
        }
    }

    /// 是否为「后台任务未注册 / 不可用」类调度错误
    /// （`BGTaskSchedulerErrorDomain` 错误 3 = notPermitted、
    /// 错误 1 = unavailable）：当前环境本就不能调度（如未注册、
    /// 系统不允许），重试无意义，静默降噪不记 warning
    /// （P8-023，真机错误 3 ×3 刷屏）。其余错误（如待处理
    /// 请求过多）仍记 warning，相同文案由日志层去重限频。
    public static func isBenignSchedulingError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == BGTaskScheduler.errorDomain else {
            return false
        }
        // BGTaskSchedulerErrorCode: unavailable = 1, notPermitted = 3
        // (Swift overlay has no ErrorCode type in this SDK).
        return nsError.code == 3 || nsError.code == 1
    }

    /// 调度下一次后台刷新（开关关时不调度）。实际时机由 iOS 决定。
    public func scheduleBackgroundRefresh() {
        guard configuration.isBackgroundRefreshEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            if Self.isBenignSchedulingError(error) {
                logger.debug(
                    "后台刷新不可调度（未注册/不可用），静默跳过：\(error.localizedDescription)",
                    category: .automation
                )
                return
            }
            logger.warning("后台刷新调度失败：\(error.localizedDescription)", category: .automation)
        }
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleBackgroundRefresh()
        let handler = lock.withLock { refreshHandler }
        guard configuration.isBackgroundRefreshEnabled, let handler else {
            task.setTaskCompleted(success: true)
            return
        }
        let work = Task {
            await handler()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }
}

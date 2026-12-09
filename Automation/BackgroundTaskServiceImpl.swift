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

    /// BGAppRefreshTask 标识：由实际 Bundle ID 派生
    /// （`<bundleID>.bgtask.refresh`）。
    ///
    /// Info.plist 的 `BGTaskSchedulerPermittedIdentifiers`
    /// 必须逐字列出该标识——系统不支持通配符条目，此前写
    /// `com.livestore.app.bgtask.*` 使注册 / 调度恒被拒
    /// （错误 3 notPermitted）。自签安装时 Bundle ID 被改写为
    /// 重签 ID，签名管线按同一前缀规则同步改写 plist 中的
    /// BGTask 条目（见 `BundleIdentifierRewrite`），故代码侧
    /// 也必须按运行时 Bundle ID 派生，不能硬编码原始 ID，
    /// 否则重签后标识与 plist 条目对不上、同样错误 3。
    public static var refreshTaskIdentifier: String {
        refreshTaskIdentifier(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// 标识派生的纯逻辑（可测）：Bundle ID 缺失 / 为空时
    /// 回落原始 ID，与未重签包内 plist 条目一致。
    public static func refreshTaskIdentifier(
        bundleIdentifier: String?
    ) -> String {
        let base = bundleIdentifier.flatMap {
            $0.isEmpty ? nil : $0
        } ?? "com.livestore.app"
        return base + ".bgtask.refresh"
    }

    /// 本进程注册状态（注册只能在启动完成前做一次）：
    /// 重复调用不重复注册；注册被拒则调度直接
    /// 跳过，不再每次 submit 换一个错误 3。
    private enum RegistrationState {
        case notAttempted
        case registered
        case failed
    }

    private static let registrationLock = NSLock()
    private nonisolated(unsafe) static var registrationState: RegistrationState = .notAttempted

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

    /// 注册后台刷新任务（启动完成前调用一次，容器组装期即
    /// 调用）并接线刷新入口。注册结果必须看：此前丢弃返回值，
    /// 注册被拒时仍照常 submit，只换来错误 3 刷日志。
    public func registerBackgroundRefresh(
        handler: @escaping @Sendable () async -> Void
    ) {
        lock.withLock { refreshHandler = handler }
        let alreadyAttempted = Self.registrationLock.withLock {
            Self.registrationState != .notAttempted
        }
        // 同进程重复组装容器时不重复注册（系统对同一标识
        // 第二次 register 返回 false，会误判为注册失败）；
        // 首个实例注册的系统回调继续生效。
        guard !alreadyAttempted else { return }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.refreshTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let self, let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundRefresh(refreshTask)
        }
        Self.registrationLock.withLock {
            Self.registrationState = registered ? .registered : .failed
        }
        if !registered {
            // 注册被拒是配置问题（标识与 plist 不一致 / 调用
            // 太晚），留一条 debug 供排查（默认级别不可见）；
            // 此后调度直接跳过，不再反复 submit。
            logger.debug(
                "后台刷新任务注册未成功（标识 \(Self.refreshTaskIdentifier)），本进程不再调度后台刷新",
                category: .automation
            )
        }
    }

    /// 是否为「后台任务未注册 / 不可用」类调度错误
    /// （`BGTaskSchedulerErrorDomain` 错误 3 = notPermitted、
    /// 错误 1 = unavailable）：当前环境本就不能调度（如系统
    /// 后台刷新不可用），重试无意义，真正静默——不记任何
    /// 级别的日志（此前记 debug 却自称静默，开调试
    /// 级别时仍刷屏，文案与行为不一致）。注册被拒的情形已
    /// 在注册时留 debug 且调度前置跳过，不靠这里掩盖。其余
    /// 错误（如待处理请求过多）仍记 warning，相同文案由
    /// 日志层去重限频。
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
        // 注册已被系统拒绝：submit 只会再换错误 3，直接跳过
        // 且不记日志（注册失败已在注册时记 debug）。
        let registrationFailed = Self.registrationLock.withLock {
            Self.registrationState == .failed
        }
        guard !registrationFailed else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 未注册 / 不可用类错误真正静默：不落任何日志。
            if Self.isBenignSchedulingError(error) { return }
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

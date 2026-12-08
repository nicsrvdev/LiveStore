// LegacyIntentHandlers.swift — LiveStore Phase 7 Wave 5b（P3）
//
// Legacy（SiriKit）intent 的主 App 内 handler：`RefreshAllIntent`
// （续签全部应用）与 `ViewAppIntent`（打开指定应用）。intent 类、
// response 类与 `*IntentHandling` 协议由同目录的
// `Intents.intentdefinition` / `ViewApp.intentdefinition` 经
// Xcode intent definition compiler 生成（类名与 Info.plist 的
// `INIntentsSupported` / `NSUserActivityTypes` 声明对齐）；
// 生成代码需要 pbxproj 打开 Swift codegen，见协调者串行事项。
// 本文件不建独立 appex：`AppDelegate.application(_:handlerFor:)`
// 把 intent 分发到这里的 handler（组装片段见
// `LegacyIntentHandlers.handler(for:)` 的注释）。
//
// 语义移植自 base 的 Legacy IntentHandler / ViewAppIntentHandler，
// 直连的 DatabaseManager / AppManager 改为构造注入闭包：
// - 刷新走新工程 `RefreshService.refreshAll(method:)`（协调者组装
//   闭包时按既有模式判定 method：Wi-Fi → `.intentWiFi`、蜂窝 →
//   `.intentCellular`，与 App Intents 的 `RefreshAllAppsIntent`
//   一致；蜂窝刷新转跳判定在刷新服务内部，本文件不改）；
// - ViewApp 的应用列表走 `DatabaseStack.allInstalledApps()`、
//   打开动作走深链/导航回调，均由协调者注入。
//
// RefreshAll 的抢跑 + 超时语义（base 原样保留，不要删）：
// 1. `confirm` 一进来就启动刷新（抢跑），不等 `handle`，把系统
//    给 confirm 阶段的时间也用上；刷新一启动就回 `.ready` 放行
//    confirm，真实结果在 `handle` 阶段交付。
// 2. confirm 后 8 秒刷新还没结束：按回环是否就绪给一个暂定结论
//    （就绪 → `.success`，未就绪 → `.failure`）先行交付/排队，
//    避免撞系统 confirm 超时（10 秒以上必超时）。真实结果随后
//    到达时覆盖排队中的暂定结论；若暂定结论已在 handle 交付，
//    真实结果只落刷新历史与完成通知，不再二次回调。
// 3. `handle` 后 7 秒刷新还没结束：同样按回环就绪给暂定结论
//    交付，刷新在后台继续，完成通知由刷新管线的 completion
//    handler 按用户通知设置发出（DI 已接线
//    `RenewalNotificationService.handleBatchCompletion`，对应
//    base 在此处置 `presentsFinishedNotification = true`）。
// 4. 刷新在 confirm 与 handle 之间结束：结果排队，`handle`
//    一进来立即交付，并请求挂起 App（仅后台状态，见
//    `suspendApplicationIfBackground`）。
//
// 与 base 的两处有意差异（主 App 内 handler 与 appex 的区别）：
// - 状态字典全部经串行队列保护（base 的 confirm/handle 直读
//   字典、finish 异步写，存在竞态）；回调在队列外执行，避免
//   系统同步回调 handle 时死锁。
// - 挂起只在 App 处于后台时执行：appex 挂起无副作用，主 App
//   若正前台被用户使用，perform suspend 会把用户踢回桌面。
//
// ViewApp 参数类型在 intentdefinition 里由 base 的 `App` 改名
// `LiveStoreInstalledApp`：单模块工程里生成的 `App` 类会遮蔽
// SwiftUI 的 `App` 协议（`LiveStoreApp: App`），base 是把定义
// 放在独立 framework 才没这个问题。参数名 `app`、展示名
// "App" 不变，intent 类名 `ViewAppIntent` 不变。

import Foundation
import Intents
@preconcurrency import UIKit

/// Legacy intent 的延迟调度器（超时计时注入点，测试用替身手动
/// 触发）。实现不得在 handler 的状态队列上同步回调。
public typealias LegacyIntentScheduler =
    @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

/// ViewApp 可选应用的一项（identifier = Bundle ID）。
public struct LegacyIntentAppOption: Sendable, Equatable {
    public var identifier: String
    public var displayName: String

    public init(identifier: String, displayName: String) {
        self.identifier = identifier
        self.displayName = displayName
    }
}

// MARK: - RefreshAll

/// `RefreshAllIntent` 的 handler（抢跑 + 超时暂定结论，见文件头）。
public final class LegacyRefreshAllIntentHandler:
    NSObject, RefreshAllIntentHandling, @unchecked Sendable
{
    /// 刷新全部应用（协调者组装：`RefreshService.refreshAll`
    /// + 既有 method 判定；服务未接线时抛错，不假装成功）。
    public typealias RefreshAll =
        @Sendable () async throws -> RefreshAllResult
    /// 回环是否就绪（超时暂定结论的依据，对应 base 的
    /// `isMinimuxerReady()`；协调者接
    /// `LoopbackProvider.isLoopbackReady(timeout:)`）。
    public typealias LoopbackReady = @Sendable () async -> Bool

    /// confirm 阶段给刷新的抢跑窗口（秒，base 值）。
    static let confirmDeadline: TimeInterval = 8.0
    /// handle 阶段等真实结果的窗口（秒，base 值）。
    static let handleDeadline: TimeInterval = 7.0

    private let refreshAll: RefreshAll
    private let isLoopbackReady: LoopbackReady
    private let schedule: LegacyIntentScheduler
    private let suspendApp: @Sendable () -> Void
    private let logger: UnifiedLogger

    private let queue = DispatchQueue(
        label: "com.livestore.legacy-intent.refresh"
    )

    private enum Phase {
        case confirming
        case handling
    }

    private struct IntentState {
        var phase: Phase = .confirming
        var completion: ((RefreshAllIntentResponse) -> Void)?
        var queuedResponse: RefreshAllIntentResponse?
        var isRefreshing = false
        var handleDelivered = false
    }

    private var states: [RefreshAllIntent: IntentState] = [:]

    public init(
        refreshAll: @escaping RefreshAll,
        isLoopbackReady: @escaping LoopbackReady,
        schedule: @escaping LegacyIntentScheduler =
            LegacyRefreshAllIntentHandler.defaultSchedule,
        suspendApp: @escaping @Sendable () -> Void =
            LegacyRefreshAllIntentHandler.suspendApplicationIfBackground,
        logger: UnifiedLogger = .shared
    ) {
        self.refreshAll = refreshAll
        self.isLoopbackReady = isLoopbackReady
        self.schedule = schedule
        self.suspendApp = suspendApp
        self.logger = logger
        super.init()
    }

    public static let defaultSchedule: LegacyIntentScheduler = { delay, work in
        DispatchQueue.global(qos: .userInitiated)
            .asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 后台时请求系统挂起本 App（base 的 suspend 语义；前台
    /// 不挂起，见文件头差异说明）。
    public static func suspendApplicationIfBackground() {
        Task { @MainActor in
            guard UIApplication.shared.applicationState == .background
            else { return }
            UIApplication.shared.perform(
                #selector(NSXPCConnection.suspend)
            )
        }
    }

    // MARK: RefreshAllIntentHandling

    public func confirm(
        intent: RefreshAllIntent,
        completion: @escaping (RefreshAllIntentResponse) -> Void
    ) {
        // 同步登记回调再启动刷新，保证抢跑的刷新结束时状态已就绪。
        queue.sync {
            var state = states[intent] ?? IntentState()
            state.phase = .confirming
            state.completion = completion
            state.isRefreshing = true
            states[intent] = state
        }

        // 8 秒抢跑窗口：刷新还没结束就按回环就绪给暂定结论，
        // 赶在系统 confirm 超时之前放行（base 语义）。
        schedule(Self.confirmDeadline) { [weak self] in
            self?.finishWithLoopbackVerdict(intent)
        }

        // 抢跑：confirm 阶段就启动刷新，不等 handle。
        let box = IntentBox(intent)
        Task.detached(priority: .userInitiated) { [self] in
            await runRefresh(box.value)
        }
    }

    public func handle(
        intent: RefreshAllIntent,
        completion: @escaping (RefreshAllIntentResponse) -> Void
    ) {
        var queued: RefreshAllIntentResponse?
        queue.sync {
            var state = states[intent] ?? IntentState()
            state.phase = .handling
            if let response = state.queuedResponse {
                // 刷新已在 confirm/handle 之间结束（或暂定结论
                // 已排队）：立即交付，不再等。
                queued = response
                state.queuedResponse = nil
                state.handleDelivered = true
                state.completion = nil
            } else {
                state.completion = completion
            }
            states[intent] = state
            pruneIfFinished(intent)
        }

        if let queued {
            completion(queued)
            return
        }

        // 7 秒窗口：真实结果还没到就给暂定结论，刷新继续在
        // 后台跑，完成通知走管线 completion handler（base 语义）。
        schedule(Self.handleDeadline) { [weak self] in
            guard let self else { return }
            let stillRefreshing = queue.sync {
                self.states[intent]?.isRefreshing ?? false
            }
            if stillRefreshing {
                finishWithLoopbackVerdict(intent)
            } else {
                // 刷新已结束却没有排队结果（不应发生）：如实回
                // inProgress，不冒充成功（base 同款分支）。
                finish(
                    intent,
                    response: RefreshAllIntentResponse(
                        code: .inProgress, userActivity: nil
                    )
                )
            }
        }
    }

    // MARK: - 刷新与结论交付

    private func runRefresh(_ intent: RefreshAllIntent) async {
        // 刷新一启动就放行 confirm（base 在数据库启动后回
        // .ready；新工程刷新服务自包含，无单独的启动步骤，
        // 服务未接线/基础设施失败由 refreshAll 抛错交付）。
        finish(
            intent,
            response: RefreshAllIntentResponse(
                code: .ready, userActivity: nil
            )
        )
        do {
            let summary = try await refreshAll()
            markRefreshFinished(intent)
            if summary.failureCount > 0 {
                // 与 base 一致：任一应用失败即整体 failure，
                // 描述取第一个失败原因。
                let reason = summary.results
                    .first(where: { !$0.isSuccess })?.errorDescription
                    ?? LocalizedText.string("refresh.error.failed")
                logger.error(
                    "Legacy RefreshAll 刷新未全部完成（成功 "
                        + "\(summary.successCount)，失败 "
                        + "\(summary.failureCount)）：\(reason)",
                    category: .automation
                )
                finish(
                    intent,
                    response: .failure(localizedDescription: reason)
                )
            } else {
                // 无已安装应用时 summary 为 0/0，同样 success
                // （base 的 noInstalledApps 分支）。
                finish(
                    intent,
                    response: RefreshAllIntentResponse(
                        code: .success, userActivity: nil
                    )
                )
                suspendApp()
            }
        } catch {
            markRefreshFinished(intent)
            logger.error(
                "Legacy RefreshAll 刷新失败：\(error.localizedDescription)",
                category: .automation
            )
            finish(
                intent,
                response: .failure(
                    localizedDescription: error.localizedDescription
                )
            )
        }
    }

    /// 超时暂定结论：回环就绪 → success，未就绪 → failure
    /// （base 语义；刷新已结束时真实结果已排队/交付，不覆盖）。
    private func finishWithLoopbackVerdict(_ intent: RefreshAllIntent) {
        let shouldVerdict = queue.sync { () -> Bool in
            guard let state = states[intent] else { return false }
            return state.isRefreshing && !state.handleDelivered
        }
        guard shouldVerdict else { return }
        let box = IntentBox(intent)
        Task { [self] in
            let ready = await isLoopbackReady()
            finish(
                box.value,
                response: RefreshAllIntentResponse(
                    code: ready ? .success : .failure,
                    userActivity: nil
                )
            )
        }
    }

    /// 结论交付状态机（base `finish` 的线程安全版）：
    /// - confirm 阶段收到结论：confirm 回调一律回 `.ready`
    ///   放行，非 ready 的结论排队等 handle 交付；
    /// - handle 阶段收到结论：忽略 `.ready`，其余直接交付；
    /// - 无回调在等（confirm 已放行、handle 未到）：终局结论
    ///   排队并请求挂起；handle 已交付暂定结论的，真实结果
    ///   不再排队（只落历史/通知），状态随之清理。
    private func finish(
        _ intent: RefreshAllIntent,
        response: RefreshAllIntentResponse
    ) {
        var action: (() -> Void)?
        queue.sync {
            guard var state = states[intent] else { return }
            if let completion = state.completion {
                switch state.phase {
                case .confirming:
                    state.completion = nil
                    if response.code != .ready {
                        state.queuedResponse = response
                    }
                    action = {
                        completion(
                            RefreshAllIntentResponse(
                                code: .ready, userActivity: nil
                            )
                        )
                    }
                case .handling:
                    guard response.code != .ready else { return }
                    state.completion = nil
                    state.handleDelivered = true
                    action = { completion(response) }
                }
            } else if response.code != .ready
                && response.code != .inProgress
            {
                if state.handleDelivered {
                    // 暂定结论已交付，真实结果不再二次回调。
                } else {
                    state.queuedResponse = response
                    action = { [suspendApp] in suspendApp() }
                }
            }
            states[intent] = state
            pruneIfFinished(intent)
        }
        action?()
    }

    private func markRefreshFinished(_ intent: RefreshAllIntent) {
        queue.sync {
            states[intent]?.isRefreshing = false
            pruneIfFinished(intent)
        }
    }

    /// 刷新结束且 handle 已交付后清理状态，避免 intent 对象
    /// 被字典长期持有。调用方须已在 `queue` 上。
    private func pruneIfFinished(_ intent: RefreshAllIntent) {
        guard let state = states[intent],
              !state.isRefreshing,
              state.handleDelivered,
              state.completion == nil
        else { return }
        states[intent] = nil
    }
}

// MARK: - ViewApp

/// `ViewAppIntent` 的 handler：动态枚举已安装应用供 Shortcuts/
/// 小组件配置选择，handle 时打开指定应用（深链/导航回调注入）。
/// base 只实现了动态枚举（小组件配置）；这里 confirm/handle
/// 一并实现，生成协议里无论可选还是必选都满足。定义声明支持
/// 后台执行：Shortcuts 后台调用时导航状态会先就位，App 是否
/// 被系统带到前台由调用方决定，真机验证后如需强制前台再改
/// `.continueInApp` + userActivity 交付。
public final class LegacyViewAppIntentHandler:
    NSObject, ViewAppIntentHandling, @unchecked Sendable
{
    /// 已安装应用列表（协调者接
    /// `DatabaseStack.allInstalledApps()`；数据库不可用时抛错，
    /// 不返回空列表冒充无应用）。
    public typealias InstalledApps =
        @Sendable () async throws -> [LegacyIntentAppOption]
    /// 打开指定应用（identifier = Bundle ID）；返回是否已接管，
    /// false 时 handle 如实回 failure。
    public typealias OpenApp = @Sendable (String) async -> Bool

    private let installedApps: InstalledApps
    private let openApp: OpenApp
    private let logger: UnifiedLogger

    public init(
        installedApps: @escaping InstalledApps,
        openApp: @escaping OpenApp,
        logger: UnifiedLogger = .shared
    ) {
        self.installedApps = installedApps
        self.openApp = openApp
        self.logger = logger
        super.init()
    }

    /// 解析 intent 参数里的 Bundle ID：无参数/空白一律 nil。
    public static func parseBundleIdentifier(
        from intent: ViewAppIntent
    ) -> String? {
        parseBundleIdentifier(intent.app?.identifier)
    }

    /// 解析原始 identifier 字符串（去空白，空串为 nil）。
    public static func parseBundleIdentifier(
        _ identifier: String?
    ) -> String? {
        guard let identifier else { return nil }
        let trimmed = identifier.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: ViewAppIntentHandling

    public func confirm(
        intent: ViewAppIntent,
        completion: @escaping (ViewAppIntentResponse) -> Void
    ) {
        let ready = Self.parseBundleIdentifier(from: intent) != nil
        completion(
            ViewAppIntentResponse(
                code: ready ? .ready : .failure, userActivity: nil
            )
        )
    }

    public func handle(
        intent: ViewAppIntent,
        completion: @escaping (ViewAppIntentResponse) -> Void
    ) {
        guard let bundleID = Self.parseBundleIdentifier(from: intent)
        else {
            logger.error(
                "Legacy ViewApp 缺少应用参数", category: .automation
            )
            completion(
                ViewAppIntentResponse(
                    code: .failure, userActivity: nil
                )
            )
            return
        }
        Task.detached(priority: .userInitiated) { [self] in
            let opened = await openApp(bundleID)
            if !opened {
                logger.error(
                    "Legacy ViewApp 打开应用失败：\(bundleID)",
                    category: .automation
                )
            }
            completion(
                ViewAppIntentResponse(
                    code: opened ? .success : .failure,
                    userActivity: nil
                )
            )
        }
    }

    public func provideAppOptionsCollection(
        for intent: ViewAppIntent,
        with completion: @escaping (
            INObjectCollection<LiveStoreInstalledApp>?, Error?
        ) -> Void
    ) {
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let options = try await installedApps()
                let apps = options.map { option in
                    LiveStoreInstalledApp(
                        identifier: option.identifier,
                        display: option.displayName
                    )
                }
                completion(INObjectCollection(items: apps), nil)
            } catch {
                logger.error(
                    "Legacy ViewApp 读取已安装应用失败："
                        + error.localizedDescription,
                    category: .automation
                )
                completion(nil, error)
            }
        }
    }
}

// MARK: - 分发（协调者在 AppDelegate 组装）

/// 两个 Legacy handler 的打包与分发。协调者串行接线示例
/// （AppDelegate / DependencyContainer，二选一持有本结构体，
/// 保证 confirm 与 handle 拿到同一 handler 实例）：
///
///     // DependencyContainer 组装（refreshService / databaseStack
///     // 为 nil 时闭包抛错，不假装成功）：
///     let legacyIntents = LegacyIntentHandlers(
///         refreshAll: LegacyRefreshAllIntentHandler(
///             refreshAll: {
///                 guard let service = refreshService else {
///                     throw AppError.runtime(reason: "刷新服务尚未接线。")
///                 }
///                 let environment = await cellularToggleManager
///                     .environment()
///                 return try await service.refreshAll(
///                     method: environment.isWiFiSatisfied
///                         ? .intentWiFi : .intentCellular
///                 )
///             },
///             isLoopbackReady: {
///                 await loopbackProvider.isLoopbackReady(timeout: 2.0)
///             }
///         ),
///         viewApp: LegacyViewAppIntentHandler(
///             installedApps: {
///                 guard let databaseStack else {
///                     throw AppError.runtime(reason: "数据库尚未接线。")
///                 }
///                 return try await databaseStack.allInstalledApps()
///                     .map {
///                         LegacyIntentAppOption(
///                             identifier: $0.bundleIdentifier,
///                             displayName: $0.name
///                         )
///                     }
///             },
///             openApp: { bundleID in
///                 guard let url = URL(
///                     string: "livestore://apps/\(bundleID)"
///                 ) else { return false }
///                 return await router.handleURL(url)
///             }
///         )
///     )
///
///     // AppDelegate 分发：
///     public func application(
///         _ application: UIApplication,
///         handlerFor intent: INIntent
///     ) -> Any? {
///         Self.container?.legacyIntentHandlers.handler(for: intent)
///     }
public struct LegacyIntentHandlers: Sendable {
    public let refreshAll: LegacyRefreshAllIntentHandler
    public let viewApp: LegacyViewAppIntentHandler

    public init(
        refreshAll: LegacyRefreshAllIntentHandler,
        viewApp: LegacyViewAppIntentHandler
    ) {
        self.refreshAll = refreshAll
        self.viewApp = viewApp
    }

    /// 按 intent 类型返回对应 handler；未知 intent 返回 nil
    /// （系统按未处理对待，不假装接管）。
    public func handler(for intent: INIntent) -> Any? {
        switch intent {
        case is RefreshAllIntent:
            return refreshAll
        case is ViewAppIntent:
            return viewApp
        default:
            return nil
        }
    }
}

/// intent 对象跨 Task 传递的盒子（INIntent 非 Sendable；
/// handler 状态机已串行保护其使用）。
private final class IntentBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

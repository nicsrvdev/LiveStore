// RefreshServiceImpl.swift — LiveStore Phase 5
//
// 统一刷新管线：
// - 侧载应用：取新描述文件（门户）→ 数据开关判定 → 回环探针 →
//   注入描述文件 → 恢复数据 → 落盘 + 历史。不重装、不本地重签冒充。
// - 客人应用：就地重签 bundle + tweaks（Phase 2 SPI），不注入、
//   不占侧载名额、不开关数据。
// - refreshAll：活动侧载应用过期日升序串行；描述文件整批先取，
//   数据开关整批只开关一次；单应用失败不中断其余。快捷指令
//   入口（srv 2026-12-11 改版）：Wi-Fi 强制直刷不探测分流；
//   蜂窝三步 prepare（取文件落盘）/ inject（只注入）/
//   finalize（写历史+通知），与整批共用 fetch/inject 段。
// - 单飞：所有批次串行排队，手动 / 快捷指令 / 自动续签不并发竞态。
//   运行登记（runningBatch / bundleIDs / taskID）只在批次真正
//   开始执行时写入、结束清除：排队中的批次不冒充运行中，取消
//   只打到正在运行的批次；客人单刷同样登记（isRefreshing 可见、
//   可取消定位）。
// - 关数据未确认（开关模式 turnOff 返回 false：打开失败 /
//   超时 / 取消 / 无会话；确认后探针不匹配只告警）整批不注入，
//   ready 应用逐个记失败历史，仍尝试恢复数据（P8-038）。
// - 批次执行期间 beginBackgroundTask 保活：应用内转跳
//   Shortcuts 后与锁屏 intent 后台两路都不被系统挂起打断
//   管线；客人刷新不开关数据，但本地重签同样可能耗时，
//   同加保活避免切后台中途挂起。
// - 取消协作式：应用之间与注入前检查；取消也恢复数据、写历史。
//
// 诚实接缝（不伪造成功）：门户会话未接线时取描述文件明确失败
// （未登录）；注入前先 connect（Wave 1a：有配对文件时启动 core），
// connect 失败整批如实失败；未导入配对文件时注入明确失败。

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 刷新管线后台保活接缝：批次开始 begin、结束 end 配对；
/// 生产走 `UIApplication.beginBackgroundTask`，测试注入替身
/// 计数，不真申请后台时间。
public protocol RefreshBackgroundTaskKeeping: Sendable {
    func begin() async
    func end() async
}

/// UIKit 后台保活实现：过期处理与结束配对（过期先结束，
/// 批次结束的 end 幂等无操作）；UIKit 调用一律主线程。
final class UIKitRefreshBackgroundTask: RefreshBackgroundTaskKeeping, @unchecked Sendable {
    private let logger: UnifiedLogger
    private let lock = NSLock()
    /// 当前后台任务标识 rawValue（nil = 未开始 / 已结束）。
    private var identifierRaw: Int?

    init(logger: UnifiedLogger) {
        self.logger = logger
    }

    func begin() async {
        #if canImport(UIKit)
        let identifier = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(
                withName: "LiveStore.RefreshPipeline"
            ) { [weak self] in
                self?.expire()
            }
        }
        guard identifier != .invalid else {
            logger.warning(
                "刷新管线后台保活申请失败（invalid），管线继续执行",
                category: .refresh
            )
            return
        }
        lock.withLock { identifierRaw = identifier.rawValue }
        #endif
    }

    func end() async {
        await endOnce()
    }

    private func expire() {
        logger.warning(
            "刷新管线后台保活过期，结束后台任务（管线可能被系统挂起）",
            category: .refresh
        )
        Task { await self.endOnce() }
    }

    private func endOnce() async {
        let raw = lock.withLock { () -> Int? in
            let value = identifierRaw
            identifierRaw = nil
            return value
        }
        guard let raw else { return }
        #if canImport(UIKit)
        await MainActor.run {
            UIApplication.shared.endBackgroundTask(
                UIBackgroundTaskIdentifier(rawValue: raw)
            )
        }
        #endif
    }
}

/// 统一刷新服务实现。
public actor RefreshServiceImpl: RefreshService {

    private let database: DatabaseStack
    private let adapter: any SideSignServiceProvider
    private let certificateService: any CertificateService
    private let loopbackProvider: any LoopbackProvider
    private let toggler: any CellularDataToggling
    private let taskManager: any TaskManager
    private let guestBundleRoots: [URL]
    private let tweakRoots: [URL]
    private let logger: UnifiedLogger
    private let configuration: Configuration
    /// 宿主自描述提供者（自条目生成原料；测试注入固定值或 nil）。
    private let hostDescriptorProvider: @Sendable () -> HostAppDescriptor?

    /// 批次完成回调（续签完成通知用，Wave 3 接线）。
    private var completionHandler: (@Sendable (RefreshAllResult, RefreshMethod) async -> Void)?

    /// 管线阶段回调（Phase 7 Wave 2 步进卡接线）：阶段字符串与
    /// 步进卡模型的 advance(stage:) 同源，DI 把它接到刷新中心
    /// Store；本层不引用 Features 类型，只报阶段名。
    private var stageHandler: (@Sendable (String) async -> Void)?

    /// 后台保活工厂（每批次一个，begin/end 配对）。
    private let backgroundTaskFactory: @Sendable () -> any RefreshBackgroundTaskKeeping

    /// 串行链尾（单飞排队）。
    private var tail: Task<Void, Never>?
    /// 正在执行的批次登记（取消定位用）。只在批次真正开始
    /// 执行时写入、结束清除；排队中的批次不登记，取消不会
    /// 打到排队批。客人单刷走同一登记。
    private var runningBatch: RunningRegistration?
    /// 当前批次包含的 Bundle ID（状态查询 / 取消定位用）。
    private var runningBundleIDs: Set<String> = []
    /// 当前批次的 UnifiedTask id（进度卡 / 状态查询用）。
    private var runningTaskID: UUID?

    /// 一次运行登记：id 判别归属（结束时只清自己的登记），
    /// cancel 打到正在执行的任务句柄。
    private struct RunningRegistration {
        let id: UUID
        let cancel: @Sendable () -> Void
    }

    /// 任务句柄盒：登记闭包在任务创建后回填句柄，取消时
    /// 经盒打到该任务（任务闭包内无法引用自身变量）。
    private final class TaskHandleBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<T, Error>?
        func set(_ task: Task<T, Error>) {
            lock.withLock { self.task = task }
        }
        func cancel() {
            lock.withLock { task }?.cancel()
        }
    }

    public init(
        database: DatabaseStack,
        adapter: any SideSignServiceProvider,
        certificateService: any CertificateService,
        loopbackProvider: any LoopbackProvider,
        toggler: any CellularDataToggling,
        taskManager: any TaskManager,
        guestBundleRoots: [URL],
        tweakRoots: [URL],
        logger: UnifiedLogger = .shared,
        configuration: Configuration = Configuration(),
        hostDescriptorProvider: @escaping @Sendable () -> HostAppDescriptor? = {
            HostSelfEntry.currentDescriptor()
        },
        backgroundTaskFactory: (@Sendable () -> any RefreshBackgroundTaskKeeping)? = nil,
        completionHandler: (@Sendable (RefreshAllResult, RefreshMethod) async -> Void)? = nil
    ) {
        self.database = database
        self.adapter = adapter
        self.certificateService = certificateService
        self.loopbackProvider = loopbackProvider
        self.toggler = toggler
        self.taskManager = taskManager
        self.guestBundleRoots = guestBundleRoots
        self.tweakRoots = tweakRoots
        self.logger = logger
        self.configuration = configuration
        self.hostDescriptorProvider = hostDescriptorProvider
        self.backgroundTaskFactory = backgroundTaskFactory ?? {
            UIKitRefreshBackgroundTask(logger: logger)
        }
        // 完成回调经 init 同步接线（2026-12-10 蜂窝无通知
        // 判别）：旧 DI 用 unstructured Task 异步
        // setCompletionHandler，冷启动 intent 快速终局
        // （整批拦截 / 无应用）可能抢在接线前完成，
        // completionHandler 为 nil 时通知静默丢失且无日志。
        self.completionHandler = completionHandler
    }

    /// 设置批次完成回调（通知层）。
    public func setCompletionHandler(
        _ handler: (@Sendable (RefreshAllResult, RefreshMethod) async -> Void)?
    ) {
        completionHandler = handler
    }

    /// 设置管线阶段回调（步进卡推进用）。
    public func setStageHandler(
        _ handler: (@Sendable (String) async -> Void)?
    ) {
        stageHandler = handler
    }

    /// 上报一个管线阶段（无回调时无操作）。
    private func emitStage(_ stage: String) async {
        await stageHandler?(stage)
    }

    public var isRefreshing: Bool {
        runningBatch != nil
    }

    // MARK: - RefreshService

    public func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult {
        // 宿主自刷新（自续签）：先确保自条目记录存在，再走
        // 与普通侧载应用同一管线。无此步时宿主无记录、误走
        // 客人路径报「应用未找到」（快捷指令「刷新主应用」
        // 与 ID 签列表单刷同根因）。
        let descriptor = hostDescriptorProvider()
        if HostSelfEntry.isHost(bundleID: bundleID, descriptor: descriptor),
           let hostRecord = try await HostSelfEntry.ensureRecord(
               database: database, descriptor: descriptor
           ) {
            let result = try await enqueue(bundleIDs: [hostRecord.bundleIdentifier]) { [self] in
                await runSideloadedBatch(records: [hostRecord], method: method)
            }
            return result.results.first ?? failureResult(
                bundleID: bundleID, method: method, message: LocalizedText.string("refresh.message.notExecuted")
            )
        }
        let record = try await database.installedAppRecord(bundleID: bundleID)
        if let record, record.target == "sideloaded" {
            let result = try await enqueue(bundleIDs: [record.bundleIdentifier]) { [self] in
                await runSideloadedBatch(records: [record], method: method)
            }
            return result.results.first ?? failureResult(
                bundleID: bundleID, method: method, message: LocalizedText.string("refresh.message.notExecuted")
            )
        }
        // 客人应用（含无 DB 行但磁盘上有 guest bundle 的情况）。
        // 与侧载批次同一排队 + 登记：isRefreshing 可见、
        // cancelRefresh 可定位。
        return try await enqueue(bundleIDs: [bundleID]) { [self] in
            await runGuestRefresh(bundleID: bundleID, method: method)
        }
    }

    public func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult {
        let records = try await refreshAllRecords()
        return try await enqueue(
            bundleIDs: records.map(\.bundleIdentifier)
        ) { [self] in
            await runSideloadedBatch(records: records, method: method)
        }
    }

    /// 快捷指令 Wi-Fi 入口：网络判断交快捷指令，管线不探测、
    /// 不分流，强制直刷模式跑同一管线（历史 / 通知照常）。
    public func refreshAllForShortcutWiFi() async throws -> RefreshAllResult {
        let records = try await refreshAllRecords()
        return try await enqueue(
            bundleIDs: records.map(\.bundleIdentifier)
        ) { [self] in
            await runSideloadedBatch(
                records: records, method: .intentWiFi, forcedMode: .directWiFi
            )
        }
    }

    /// 蜂窝第一步：关数据前整批取齐描述文件。只取文件，
    /// 不探测网络（快捷指令已判定蜂窝）、不开关数据、
    /// 不写历史、不发通知；结果落盘进协调员会话。
    public func prepareCellularRefreshAll() async throws -> PreparedRefreshBatch {
        let records = try await refreshAllRecords()
        return try await enqueue(
            bundleIDs: records.map(\.bundleIdentifier)
        ) { [self] in
            let backgroundTask = backgroundTaskFactory()
            await backgroundTask.begin()
            await emitStage("fetchingProfiles")
            let fetched = await fetchProfiles(
                records: records, method: .intentCellular,
                networkKind: .cellular, mode: .workflowToggle
            )
            await backgroundTask.end()
            var byBundleID: [String: PreparedAppRefresh] = [:]
            for (record, profiles) in fetched.ready {
                byBundleID[record.bundleIdentifier] = PreparedAppRefresh(
                    bundleIdentifier: record.bundleIdentifier,
                    displayName: record.name,
                    profiles: profiles.map {
                        PreparedProvisioningProfile(
                            bundleIdentifier: $0.bundleIdentifier,
                            data: $0.data,
                            expirationDate: $0.expirationDate
                        )
                    }
                )
            }
            for failure in fetched.failures {
                byBundleID[failure.bundleIdentifier] = PreparedAppRefresh(
                    bundleIdentifier: failure.bundleIdentifier,
                    displayName: failure.displayName,
                    fetchErrorMessage: failure.errorDescription
                        ?? LocalizedText.string("refresh.error.failed"),
                    fetchFinishedAt: failure.finishedAt
                )
            }
            let batch = PreparedRefreshBatch(
                apps: records.compactMap { byBundleID[$0.bundleIdentifier] }
            )
            logger.info(
                "蜂窝第一步取描述文件完成：\(batch.apps.count) 个应用，可注入 \(batch.apps.filter(\.isReadyToInject).count) 个，取文件失败 \(batch.apps.filter { $0.fetchErrorMessage != nil }.count) 个（历史与通知待结束步）",
                category: .refresh
            )
            return batch
        }
    }

    /// 蜂窝第二步：只注入准备批次。调用本身即关数据确认
    /// （快捷指令关数据后才调本步），不轮询接口否决整批；
    /// 回环探活 / 注入真失败逐应用如实记。历史与通知待
    /// 结束步，本步只产出结果快照落盘会话。
    public func injectPreparedCellularRefresh(
        _ batch: PreparedRefreshBatch
    ) async -> [RefreshResultSnapshot] {
        let result = try? await enqueue(
            bundleIDs: batch.apps.map(\.bundleIdentifier)
        ) { [self] in
            let backgroundTask = backgroundTaskFactory()
            await backgroundTask.begin()
            await emitStage("injectingProfiles")
            let ready: [(record: InstalledAppRecord, profiles: [FetchedProvisioningProfile])] =
                batch.apps.filter(\.isReadyToInject).map { app in
                    (
                        record: InstalledAppRecord(
                            bundleIdentifier: app.bundleIdentifier,
                            name: app.displayName ?? app.bundleIdentifier,
                            target: "sideloaded",
                            isActive: true,
                            expirationDate: nil,
                            refreshedDate: Date(),
                            extensionBundleIdentifiers: [],
                            isHidden: false,
                            iconData: nil
                        ),
                        profiles: app.profiles.map {
                            FetchedProvisioningProfile(
                                bundleIdentifier: $0.bundleIdentifier,
                                data: $0.data,
                                expirationDate: $0.expirationDate
                            )
                        }
                    )
                }
            let injected = await injectProfiles(
                ready: ready, method: .intentCellular,
                networkKind: .cellular
            )
            await backgroundTask.end()
            var byBundleID: [String: RefreshResultSnapshot] = [:]
            for app in batch.apps where !app.isReadyToInject {
                byBundleID[app.bundleIdentifier] = RefreshResultSnapshot(
                    bundleIdentifier: app.bundleIdentifier,
                    isSuccess: false,
                    finishedAt: app.fetchFinishedAt ?? Date(),
                    errorMessage: app.fetchErrorMessage
                        ?? LocalizedText.string("refresh.error.failed"),
                    displayName: app.displayName
                )
            }
            for result in injected {
                byBundleID[result.bundleIdentifier] =
                    RefreshResultSnapshot(result: result)
            }
            let snapshots = batch.apps.compactMap { byBundleID[$0.bundleIdentifier] }
            logger.info(
                "蜂窝第二步注入完成：成功 \(snapshots.filter(\.isSuccess).count)，失败 \(snapshots.filter { !$0.isSuccess }.count)（历史与通知待结束步）",
                category: .refresh
            )
            return snapshots
        }
        // enqueue 本身不抛错（work 不抛）；nil 只作防御，
        // 逐应用记失败不假装注入成功。
        return result ?? batch.apps.map {
            RefreshResultSnapshot(
                bundleIdentifier: $0.bundleIdentifier,
                isSuccess: false,
                finishedAt: Date(),
                errorMessage: LocalizedText.string("refresh.error.failed"),
                displayName: $0.displayName
            )
        }
    }

    /// 蜂窝结束步：逐应用写历史 + 完成回调发一次通知。
    /// 幂等认领在协调员（落盘 finalized），本方法只执行。
    public func finalizeCellularRefresh(
        results: [RefreshResultSnapshot]
    ) async -> RefreshAllResult {
        let refreshResults = results.map {
            $0.refreshResult(method: .intentCellular)
        }
        for result in refreshResults {
            await recordHistory(result, expirationDate: result.expirationDate)
        }
        let summary = RefreshAllResult(results: refreshResults, finishedAt: Date())
        await emitStage("finishing")
        if let completionHandler {
            await completionHandler(summary, .intentCellular)
        } else {
            logger.warning(
                "蜂窝结束步完成回调未接线，续签通知未发（成功 \(summary.successCount)，失败 \(summary.failureCount)）",
                category: .refresh
            )
        }
        logger.info(
            "蜂窝结束步落盘完成：成功 \(summary.successCount)，失败 \(summary.failureCount)，历史已写、通知已发",
            category: .refresh
        )
        return summary
    }

    /// 全部刷新的应用名单：包含宿主自身（自续签，原版
    /// 语义），先确保自条目记录存在且活动，再读活动侧载
    /// 列表。自条目生成失败不拖垮整批——记日志，其余
    /// 应用照常刷新，宿主缺席在日志中可见。
    private func refreshAllRecords() async throws -> [InstalledAppRecord] {
        let descriptor = hostDescriptorProvider()
        do {
            _ = try await HostSelfEntry.ensureRecord(
                database: database, descriptor: descriptor
            )
        } catch {
            logger.error(
                error, context: "宿主自条目生成失败，全部刷新不含宿主",
                category: .refresh
            )
        }
        return HostSelfEntry.overlayingHostExtensions(
            try await database.activeSideloadedApps(),
            descriptor: descriptor
        )
    }

    public func refreshStatus(bundleID: String) async throws -> UnifiedTask? {
        guard runningBundleIDs.contains(bundleID), let runningTaskID else { return nil }
        return await taskManager.task(id: runningTaskID)
    }

    public func cancelRefresh(bundleID: String) async throws {
        // 只取消正在执行的批次：排队批未登记，bundleID 只在
        // 排队批里时此处无操作，不误杀排队批。
        guard runningBundleIDs.contains(bundleID) else { return }
        runningBatch?.cancel()
        if let runningTaskID {
            await taskManager.cancel(id: runningTaskID)
        }
        logger.info("刷新取消已请求：\(bundleID)", category: .refresh)
    }

    // MARK: - 单飞排队

    /// 单飞排队：等链尾完成才真正执行；运行登记在执行开始
    /// 时写入、结束清除（入队不登记，排队批不冒充运行中，
    /// isRefreshing / refreshStatus / cancelRefresh 只反映
    /// 正在执行的批次）。tail 串行语义不变。
    private func enqueue<T: Sendable>(
        bundleIDs: [String],
        _ work: @escaping @Sendable () async -> T
    ) async throws -> T {
        let previous = tail
        let registrationID = UUID()
        let handle = TaskHandleBox<T>()
        let task = Task<T, Error> {
            if let previous { await previous.value }
            await self.beginRunning(
                registrationID: registrationID,
                bundleIDs: bundleIDs,
                cancel: { handle.cancel() }
            )
            let result = await work()
            await self.endRunning(registrationID: registrationID)
            return result
        }
        handle.set(task)
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func beginRunning(
        registrationID: UUID,
        bundleIDs: [String],
        cancel: @escaping @Sendable () -> Void
    ) {
        runningBatch = RunningRegistration(id: registrationID, cancel: cancel)
        runningBundleIDs = Set(bundleIDs)
        runningTaskID = nil
    }

    private func endRunning(registrationID: UUID) {
        guard runningBatch?.id == registrationID else { return }
        runningBatch = nil
        runningBundleIDs = []
        runningTaskID = nil
    }

    // MARK: - 侧载批次

    private func runSideloadedBatch(
        records: [InstalledAppRecord],
        method: RefreshMethod,
        forcedMode: RefreshMode? = nil
    ) async -> RefreshAllResult {
        // 后台保活覆盖整批：应用内转跳 Shortcuts 后进程不被
        // 挂起（关数据核实轮询 / 注入 / 恢复继续跑），锁屏
        // intent 后台批次同样获得执行窗口。begin/end 配对，
        // 过期处理在保活实现内。
        let backgroundTask = backgroundTaskFactory()
        await backgroundTask.begin()
        let result = await runSideloadedBatchBody(
            records: records, method: method, forcedMode: forcedMode
        )
        await backgroundTask.end()
        return result
    }

    private func runSideloadedBatchBody(
        records: [InstalledAppRecord],
        method: RefreshMethod,
        forcedMode: RefreshMode? = nil
    ) async -> RefreshAllResult {
        // 阶段耗时汇总（srv 2026-12-11 应用内 Wi-Fi 等
        // 10 多秒判别）：探测 / 取描述文件（Anisette 现拉
        // + 门户，逐应用串行）/ 关数据 / 回环探针+注入 /
        // 恢复数据 / 完成回调（通知+到期重排+Widget）
        // 分开记，批次结束一行汇总，不再靠猜慢在哪。
        let batchStarted = Date()
        var fetchSeconds: TimeInterval = 0
        var toggleOffSeconds: TimeInterval = 0
        var injectSeconds: TimeInterval = 0
        var restoreSeconds: TimeInterval = 0
        let task = await taskManager.submit(type: .refresh)
        runningTaskID = task.id
        await taskManager.setStatus(id: task.id, status: .running)
        await taskManager.setProgress(id: task.id, progress: 0.05, stage: .preparing)
        await emitStage("preparing")

        // forcedMode（快捷指令 Wi-Fi 入口）：网络判断已由
        // 快捷指令完成，管线不探测、不分流；环境按 Wi-Fi
        // 记日志口径。应用内 / 自动续签 forcedMode=nil，
        // 探测与模式判定原样不变。
        let probeStarted = Date()
        let environment: RefreshEnvironment
        let mode: RefreshMode
        if let forcedMode {
            environment = RefreshEnvironment(networkKind: .wifi)
            mode = forcedMode
        } else {
            environment = await toggler.environment()
            mode = RefreshModeDecision.decide(environment)
        }
        let probeSeconds = Date().timeIntervalSince(probeStarted)
        // 步进卡跟随管线实际模式（双探测不一致时换序自愈，
        // Store 侧 StepProgress 已接线 mode: 事件）。
        await emitStage("mode:\(mode.rawValue)")
        let historyMethod = mode.historyMethod(callerMethod: method)
        // 整批拦截（不取描述文件、不开关数据、逐应用记失败历史）：
        // - 网络环境不可知（探测超时 / 无可识别接口）：不猜蜂窝
        //   转跳（后台 intent 里乱转跳 TurnOffData 大概率失败），
        //   也不猜 Wi-Fi 直刷（可能真是蜂窝，与 srv 决定冲突），
        //   诚实失败等下次触发重新探测。
        // - 蜂窝转跳刷新总开关关（Wave 4a 定语义）：应用内蜂窝
        //   刷新明确失败，不执行 TurnOffData / TurnOnData 转跳，
        //   更不恢复直刷。Wi-Fi 直刷与四步工作流不受影响。
        let blockedMessage: String?
        if mode == .workflowToggle {
            // 快捷指令蜂窝三步会话进行中（第一步取文件 /
            // 等关数据 / 第二步注入 / 等恢复）：应用内批次
            // 不再加入工作流挂起等确认（旧 Continue 通道已
            // 删除），诚实拦截写历史，等三步结束后再刷。
            // 自动续签在模式判定处已让路，不经此拦截。
            blockedMessage = LocalizedText.string(
                "refresh.message.cellularWorkflowActive"
            )
            logger.warning(
                "快捷指令蜂窝续签进行中，应用内批次整批不执行（不加入三步会话）",
                category: .refresh
            )
        } else if mode == .unknownNetwork {
            blockedMessage = LocalizedText.string(
                "refresh.message.networkEnvironmentUnknown"
            )
            logger.warning(
                "网络环境不可知，整批不执行（不转跳、不直刷）",
                category: .refresh
            )
        } else if mode == .shortcutJumps,
                  !ShortcutJumpGate.isJumpAllowed(
                      method: method,
                      hasConfirmedAuthorization:
                          toggler.consumeShortcutJumpAuthorization()
                  ) {
            // 转跳隔离门（srv 2026-12-10 18:11）：快捷指令
            // 入口（Wi-Fi 复探翻蜂窝 / 蜂窝会话失效）、后台、
            // 未确认自动续签一律不转跳 TurnOffData，整批
            // 诚实拦截写历史+通知。旧逻辑只拦 intentWiFi /
            // background，intentCellular 会话失效时误降级
            // 应用内转跳，历史报关数据失败请检查 TurnOffData。
            blockedMessage = LocalizedText.string(
                "refresh.message.networkEnvironmentUnknown"
            )
            logger.warning(
                "转跳隔离门拦截：方式 \(method.rawValue) 不得转跳 TurnOffData，整批不执行（快捷指令蜂窝应走原生开关循环）",
                category: .refresh
            )
        } else if mode == .shortcutJumps,
                  !configuration.isCellularRefreshEnabled {
            blockedMessage = LocalizedText.string(
                "refresh.message.cellularJumpDisabled"
            )
        } else {
            blockedMessage = nil
        }
        if let message = blockedMessage {
            var blocked: [RefreshResult] = []
            for record in records {
                let result = failureResult(
                    bundleID: record.bundleIdentifier,
                    method: historyMethod,
                    message: message,
                    displayName: record.name
                )
                blocked.append(result)
                await recordHistory(result, expirationDate: nil)
            }
            await taskManager.setProgress(id: task.id, progress: 1.0, stage: .finishing)
            await emitStage("finishing")
            await taskManager.setFailure(
                id: task.id, errorCode: "refresh", message: message
            )
            let summary = RefreshAllResult(results: blocked, finishedAt: Date())
            if let completionHandler {
                await completionHandler(summary, historyMethod)
            } else {
                logger.warning(
                    "刷新批次完成（整批拦截）但完成回调未接线，续签通知未发",
                    category: .refresh
                )
            }
            return summary
        }
        // 禁用空闲超时（真开关）：批次期间阻止自动休眠。
        let idleBegan = await IdleTimeoutGuard.shared.begin(configuration: configuration)
        defer {
            Task { @MainActor in IdleTimeoutGuard.shared.end(began: idleBegan) }
        }
        logger.info(
            "刷新批次开始：\(records.count) 个应用，模式 \(mode.rawValue)，方式 \(historyMethod.rawValue)，网络 \(environment.networkKind.rawValue)",
            category: .refresh
        )

        var resultsByBundleID: [String: RefreshResult] = [:]

        // 1) 整批先取描述文件（数据还开着，门户请求走正常网络）。
        await taskManager.setProgress(
            id: task.id, progress: 0.15, stage: TaskStage(rawValue: "fetchingProfiles")
        )
        await emitStage("fetchingProfiles")
        let fetchStageStarted = Date()
        let fetched = await fetchProfiles(
            records: records, method: historyMethod,
            networkKind: environment.networkKind, mode: mode
        )
        fetchSeconds = Date().timeIntervalSince(fetchStageStarted)
        let ready = fetched.ready
        for failure in fetched.failures {
            resultsByBundleID[failure.bundleIdentifier] = failure
            await recordHistory(failure, expirationDate: nil)
        }

        // 2) 数据开关（整批一次）→ 探针 → 注入 → 恢复数据。
        if !ready.isEmpty {
            await taskManager.setProgress(
                id: task.id, progress: 0.4, stage: TaskStage(rawValue: "togglingDataOff")
            )
            await emitStage("togglingDataOff")
            let toggleOffStarted = Date()
            let turnedOff = await toggler.turnOffDataIfNeeded(mode: mode)
            toggleOffSeconds = Date().timeIntervalSince(toggleOffStarted)
            // 关数据结论必须看（P8-038）：Wi-Fi 直刷不需要
            // 开关视为通过；开关模式未确认关（打开失败 /
            // 超时 / 取消 / 无会话）整批不注入。确认以
            // Continue / 打开成功为准（对齐一体版 LC，
            // 2026-12-10 21:12）：确认后接口探针不匹配
            // 只告警不整批放弃，真失败由下方回环探活 /
            // 注入如实报出。失败原文由开关层日志给出，
            // 此处文案明示关数据失败；仍走下方恢复尝试。
            let togglePassed = mode == .directWiFi || turnedOff
            if togglePassed {
                logger.info(
                    "关数据阶段完成：模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(toggleOffStarted)))（取描述文件已在此前完成，注入只走回环、无外网依赖）",
                    category: .refresh
                )
            } else {
                logger.warning(
                    "关数据失败，整批不注入：模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(toggleOffStarted)))，ready 应用 \(ready.count) 个逐个记失败，仍尝试恢复数据",
                    category: .refresh
                )
                // 文案按入口区分：快捷指令原生开关入口不得
                // 误导去查 TurnOffData（srv 2026-12-10 19:24）。
                let message = LocalizedText.string(
                    historyMethod == .intentCellular
                        ? "refresh.message.dataTurnOffFailedIntent"
                        : "refresh.message.dataTurnOffFailed"
                )
                for (record, _) in ready {
                    let result = failureResult(
                        bundleID: record.bundleIdentifier,
                        method: historyMethod,
                        message: message,
                        displayName: record.name
                    )
                    resultsByBundleID[record.bundleIdentifier] = result
                    await recordHistory(result, expirationDate: nil)
                }
            }
            if togglePassed {
                let injectStageStarted = Date()
                defer {
                    injectSeconds = Date().timeIntervalSince(injectStageStarted)
                }
                await taskManager.setProgress(
                    id: task.id, progress: 0.5, stage: TaskStage(rawValue: "injectingProfiles")
                )
                await emitStage("injectingProfiles")
                let injected = await injectProfiles(
                    ready: ready, method: historyMethod,
                    networkKind: environment.networkKind, mode: mode
                )
                for result in injected {
                    resultsByBundleID[result.bundleIdentifier] = result
                    await recordHistory(
                        result, expirationDate: result.expirationDate
                    )
                }
            }
            // 无论注入、整批失败还是关数据失败，都尝试恢复
            // 数据（开关层镜像决定是否真发开数据请求 / 转跳）。
            await taskManager.setProgress(
                id: task.id, progress: 0.9, stage: TaskStage(rawValue: "togglingDataOn")
            )
            await emitStage("togglingDataOn")
            // 终局恢复判别日志（P8-039）：注入成功 / 失败 /
            // 部分失败 / 关数据失败都走到这里恢复数据；
            // 转跳与否由开关层按本轮授权判别并记日志。
            logger.info(
                "恢复数据阶段：模式 \(mode.rawValue)，关数据通过=\(togglePassed)，已出结果 \(resultsByBundleID.count)/\(ready.count)",
                category: .refresh
            )
            let restoreStarted = Date()
            await toggler.turnOnDataIfNeeded()
            restoreSeconds = Date().timeIntervalSince(restoreStarted)
        }

        let results = records.compactMap { resultsByBundleID[$0.bundleIdentifier] }
        let summary = RefreshAllResult(results: results, finishedAt: Date())
        await taskManager.setProgress(id: task.id, progress: 1.0, stage: .finishing)
        await emitStage("finishing")
        if summary.failureCount == 0 {
            await taskManager.setSuccess(id: task.id)
        } else {
            await taskManager.setFailure(
                id: task.id,
                errorCode: "refresh",
                message: LocalizedText.string("refresh.message.appsFailed", summary.failureCount)
            )
        }
        logger.info(
            "刷新批次完成：成功 \(summary.successCount)，失败 \(summary.failureCount)",
            category: .refresh
        )
        let completionStarted = Date()
        if let completionHandler {
            await completionHandler(summary, historyMethod)
        } else {
            logger.warning(
                "刷新批次完成但完成回调未接线，续签通知未发（成功 \(summary.successCount)，失败 \(summary.failureCount)）",
                category: .refresh
            )
        }
        logger.info(
            "刷新批次阶段耗时：总 \(String(format: "%.2fs", Date().timeIntervalSince(batchStarted)))，探测 \(String(format: "%.2fs", probeSeconds))，取描述文件 \(String(format: "%.2fs", fetchSeconds))（\(records.count) 应用串行，含 Anisette 现拉+门户），关数据 \(String(format: "%.2fs", toggleOffSeconds))，探针+注入 \(String(format: "%.2fs", injectSeconds))，恢复数据 \(String(format: "%.2fs", restoreSeconds))，完成回调 \(String(format: "%.2fs", Date().timeIntervalSince(completionStarted)))（通知+到期重排+Widget）",
            category: .refresh
        )
        return summary
    }

    // MARK: - 取文件 / 注入共用段（整批管线与蜂窝三步共用）

    /// 整批先取描述文件（数据还开着，门户请求走正常网络）：
    /// 逐应用串行，单应用失败不中断其余。只产出 ready /
    /// failures，不写历史——整批管线随即落盘，蜂窝第一步
    /// 落盘会话、结束步才写历史。扩展模式识别在管线层
    /// 统一决策（见 HostSelfEntry.profileFetchTargets），
    /// 应用内与快捷指令共用同一路径。
    private func fetchProfiles(
        records: [InstalledAppRecord],
        method: RefreshMethod,
        networkKind: NetworkEnvironmentKind,
        mode: RefreshMode
    ) async -> (
        ready: [(record: InstalledAppRecord, profiles: [FetchedProvisioningProfile])],
        failures: [RefreshResult]
    ) {
        var ready: [(record: InstalledAppRecord, profiles: [FetchedProvisioningProfile])] = []
        var failures: [RefreshResult] = []
        let hostDescriptor = hostDescriptorProvider()
        for record in records {
            if Task.isCancelled {
                failures.append(cancelledResult(
                    bundleID: record.bundleIdentifier, method: method,
                    displayName: record.name
                ))
                continue
            }
            let fetchStarted = Date()
            do {
                let targets = HostSelfEntry.profileFetchTargets(
                    record: record, descriptor: hostDescriptor
                )
                logger.info(
                    "取描述文件开始：\(record.bundleIdentifier)（网络 \(networkKind.rawValue)，模式 \(mode.rawValue)）",
                    category: .refresh
                )
                let profiles = try await adapter.fetchProvisioningProfiles(
                    targets: targets
                )
                logger.info(
                    "取描述文件完成：\(record.bundleIdentifier)，\(profiles.count) 份，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(fetchStarted)))",
                    category: .refresh
                )
                ready.append((record, profiles))
            } catch {
                // 阶段判别日志：失败在此阶段即门户取 profile
                // 阶段——数据尚未关闭，与关数据后的回环注入
                // 无关；原文区分 Apple 拒绝 / 网络 / 解析。
                logger.warning(
                    "取描述文件失败：\(record.bundleIdentifier)，阶段 fetchingProfiles，网络 \(networkKind.rawValue)，模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(fetchStarted)))，原文 \(SigningErrorMapping.underlyingDetail(error))",
                    category: .refresh
                )
                failures.append(failureResult(
                    bundleID: record.bundleIdentifier,
                    method: method,
                    message: error.localizedDescription,
                    displayName: record.name
                ))
            }
        }
        return (ready, failures)
    }

    /// 注入整批描述文件（回环，只走本地通道）：注入前
    /// connect + 就绪门，整批失败时 ready 应用逐个记
    /// 失败；单应用注入失败不中断其余。只产出结果，
    /// 不写历史（落盘时机由调用方定，见 fetchProfiles）。
    private func injectProfiles(
        ready: [(record: InstalledAppRecord, profiles: [FetchedProvisioningProfile])],
        method: RefreshMethod,
        networkKind: NetworkEnvironmentKind,
        mode: RefreshMode = .workflowToggle
    ) async -> [RefreshResult] {
        var results: [RefreshResult] = []
        do {
            // 注入前补 connect：绑定配置 + 有已存配对文件时
            // 幂等启动 core；失败抛错走整批失败，不伪造。
            try await loopbackProvider.connect()
            // 注入前就绪门：真连上才放行；被拒绝（守护进程
            // 未监听，蜂窝冷启动）先一次重新发现 + 等待
            // 重试，仍不通抛诚实错误。
            try await loopbackProvider.ensureLoopbackReadyForInstall()
        } catch {
            logger.warning(
                "注入前整批失败：阶段 injectingProfiles（connect/回环探针），网络 \(networkKind.rawValue)，模式 \(mode.rawValue)，原文 \(SigningErrorMapping.underlyingDetail(error))",
                category: .refresh
            )
            return ready.map { record, _ in
                failureResult(
                    bundleID: record.bundleIdentifier,
                    method: method,
                    message: error.localizedDescription,
                    displayName: record.name
                )
            }
        }
        for (record, profiles) in ready {
            if Task.isCancelled {
                results.append(cancelledResult(
                    bundleID: record.bundleIdentifier, method: method,
                    displayName: record.name
                ))
                continue
            }
            let injectStarted = Date()
            do {
                for profile in profiles {
                    let response = try await loopbackProvider.execute(
                        request: DeviceRequest(
                            command: "installProvisioningProfile",
                            parameters: ["profileBase64": profile.data.base64EncodedString()]
                        )
                    )
                    guard response.isSuccess else {
                        let detail = response.errorDescription?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        logger.warning(
                            "注入描述文件被设备拒绝：\(profile.bundleIdentifier)，原文 \(detail ?? "（设备未提供错误描述）")",
                            category: .refresh
                        )
                        if let detail, !detail.isEmpty {
                            throw AppError.network(reason: LocalizedText.string(
                                "refresh.error.injectProfileFailedWithDetail",
                                profile.bundleIdentifier, detail
                            ))
                        }
                        throw AppError.network(reason: LocalizedText.string("refresh.error.injectProfileFailed", profile.bundleIdentifier))
                    }
                }
                let expiration = profiles.first?.expirationDate
                results.append(RefreshResult(
                    bundleIdentifier: record.bundleIdentifier,
                    isSuccess: true,
                    method: method,
                    finishedAt: Date(),
                    daysRemaining: expiration.map(daysRemaining(until:)),
                    displayName: record.name,
                    expirationDate: expiration
                ))
                logger.info(
                    "注入描述文件完成：\(record.bundleIdentifier)，阶段 injectingProfiles，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(injectStarted)))",
                    category: .refresh
                )
            } catch {
                logger.warning(
                    "注入描述文件失败：\(record.bundleIdentifier)，阶段 injectingProfiles，网络 \(networkKind.rawValue)，模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(injectStarted)))，原文 \(SigningErrorMapping.underlyingDetail(error))",
                    category: .refresh
                )
                results.append(failureResult(
                    bundleID: record.bundleIdentifier,
                    method: method,
                    message: error.localizedDescription,
                    displayName: record.name
                ))
            }
        }
        return results
    }

    // MARK: - 客人刷新

    private func runGuestRefresh(bundleID: String, method: RefreshMethod) async -> RefreshResult {
        // 客人单刷同样登记 UnifiedTask（refreshStatus 可查、
        // 与 beginRunning 的 bundle 登记配套可取消定位），
        // 并同加后台保活：客人刷新不开关数据，但本地重签
        // 耗时，切后台中途挂起同样会打断签名。
        let backgroundTask = backgroundTaskFactory()
        await backgroundTask.begin()
        let task = await taskManager.submit(type: .refresh)
        runningTaskID = task.id
        await taskManager.setStatus(id: task.id, status: .running)
        let result = await runGuestRefreshBody(bundleID: bundleID, method: method)
        if result.isSuccess {
            await taskManager.setSuccess(id: task.id)
        } else {
            await taskManager.setFailure(
                id: task.id,
                errorCode: "refresh",
                message: result.errorDescription
                    ?? LocalizedText.string("refresh.error.failed")
            )
        }
        await backgroundTask.end()
        return result
    }

    private func runGuestRefreshBody(bundleID: String, method: RefreshMethod) async -> RefreshResult {
        await emitStage("preparing")
        guard let guest = locateGuest(bundleID: bundleID) else {
            let result = failureResult(
                bundleID: bundleID,
                method: method,
                message: LocalizedText.string("refresh.message.appNotFound", bundleID)
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
        if guest.dontSign || configuration.lcDontSignApp {
            // dontSign 客人按设计跳过签名；如实记成功（无需刷新），
            // 不假装签过。
            let result = RefreshResult(
                bundleIdentifier: bundleID,
                isSuccess: true,
                method: method,
                finishedAt: Date(),
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
        do {
            let records = try await certificateService.listCertificates()
            guard let active = records.first(where: \.isActive) else {
                throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
            }
            await emitStage("signing")
            // 客人重签走客人签名入口（宿主描述文件 / 不依赖门户
            // 登录，P8-020 同根因）：侧载入口 signAppBundle 收到
            // 外部 entitlements 即抛错、且要求门户会话，客人误走
            // 会在未登录时刷新失败。
            try await adapter.signGuestAppBundle(
                appURL: guest.bundleURL,
                certificateIdentifier: active.id
            )
            if let tweakFolder = guest.tweakFolder {
                for root in tweakRoots {
                    let folder = root.appendingPathComponent(tweakFolder, isDirectory: true)
                    if FileManager.default.fileExists(atPath: folder.path) {
                        _ = try await TweakSigner.signTweaks(
                            tweakFolderURL: folder,
                            force: true,
                            hasCertificate: { true },
                            fileSigner: { [adapter] urls in
                                try await adapter.signFiles(
                                    fileURLs: urls, certificateIdentifier: active.id
                                )
                            }
                        )
                        break
                    }
                }
            }
            let status = try await certificateService.certificateStatus(certificateID: active.id)
            let result = RefreshResult(
                bundleIdentifier: bundleID,
                isSuccess: true,
                method: method,
                finishedAt: Date(),
                daysRemaining: status.daysRemaining,
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        } catch {
            let result = failureResult(
                bundleID: bundleID, method: method,
                message: error.localizedDescription,
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
    }

    private struct GuestLocation {
        var bundleURL: URL
        var dontSign: Bool
        var tweakFolder: String?
        /// 客人应用显示名（Info.plist 实读，未知为 nil）。
        var displayName: String?
    }

    private func locateGuest(bundleID: String) -> GuestLocation? {
        let fileManager = FileManager.default
        for root in guestBundleRoots {
            let contents = (try? fileManager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for candidate in contents where candidate.pathExtension.lowercased() == "app" {
                let appInfo = NSDictionary(
                    contentsOf: candidate.appendingPathComponent("LCAppInfo.plist")
                ) as? [String: Any] ?? [:]
                let info = NSDictionary(
                    contentsOf: candidate.appendingPathComponent("Info.plist")
                ) as? [String: Any] ?? [:]
                let candidateID = appInfo["LCBundleIdentifier"] as? String
                    ?? info["CFBundleIdentifier"] as? String
                guard candidateID == bundleID else { continue }
                return GuestLocation(
                    bundleURL: candidate,
                    dontSign: appInfo["dontSign"] as? Bool ?? false,
                    tweakFolder: appInfo["LCTweakFolder"] as? String,
                    displayName: info["CFBundleDisplayName"] as? String
                        ?? info["CFBundleName"] as? String
                )
            }
        }
        return nil
    }

    // MARK: - 结果与历史

    private func failureResult(
        bundleID: String, method: RefreshMethod, message: String,
        logFailure: Bool = true, displayName: String? = nil
    ) -> RefreshResult {
        // 刷新失败的统一出口：结果进历史与弹窗的同时记 error
        // 日志（P8-023；此前只有批次 info，失败原因进不了
        // 错误日志页）。相同文案由日志层去重限频。
        if logFailure {
            logger.error(
                presentedMessage: message,
                context: "刷新失败（\(bundleID)）",
                category: .refresh
            )
        }
        return RefreshResult(
            bundleIdentifier: bundleID,
            isSuccess: false,
            method: method,
            finishedAt: Date(),
            errorDescription: message,
            displayName: displayName
        )
    }

    private func cancelledResult(
        bundleID: String, method: RefreshMethod, displayName: String? = nil
    ) -> RefreshResult {
        // 用户取消不是失败，不记 error 日志。
        failureResult(
            bundleID: bundleID, method: method,
            message: LocalizedText.string("refresh.message.cancelled"),
            logFailure: false, displayName: displayName
        )
    }

    private func recordHistory(_ result: RefreshResult, expirationDate: Date?) async {
        do {
            try await database.recordRefreshResult(
                bundleID: result.bundleIdentifier,
                succeeded: result.isSuccess,
                method: result.method,
                errorMessage: result.errorDescription,
                expirationDate: expirationDate,
                date: result.finishedAt
            )
        } catch {
            // 历史落盘失败不改刷新结论，但必须可见于日志。
            logger.error(
                "刷新历史落盘失败（\(result.bundleIdentifier)）：\(error.localizedDescription)",
                category: .refresh
            )
        }
    }

    private func daysRemaining(until date: Date) -> Int {
        // 向上取整（见 Date.remainingDays(asOf:)）：刚刷新约
        // 6.x 天报 7，与列表显示一致。
        max(0, date.remainingDays(asOf: Date()))
    }
}

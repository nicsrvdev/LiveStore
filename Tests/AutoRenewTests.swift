// AutoRenewTests.swift — LiveStore Phase 5 Wave 4 / srv 2026-12-10 双条件方案测试
//
// 覆盖：双条件状态机（未满间隔、满间隔全 > 阈值跳过只记
// 一次且跨阈值可触发、满 + ≤ 阈值 + Wi-Fi 执行、满 + ≤ 阈值
// + 蜂窝只提醒、确认转跳、取消不重复弹窗、切回 Wi-Fi 自动
// 执行）、间隔/阈值独立设定与夹取、失败退避、让路、步进卡
// 步序与阶段映射、后台任务状态持久化恢复。

import Foundation
import XCTest

@testable import LiveStore

private final class FakeRefreshService: RefreshService, @unchecked Sendable {
    var summary = RefreshAllResult(results: [
        RefreshResult(bundleIdentifier: "com.example.a", isSuccess: true,
                      method: .autoRefresh, finishedAt: Date())
    ], finishedAt: Date())
    var refreshing = false
    private(set) var refreshAllMethods: [RefreshMethod] = []
    private let lock = NSLock()

    var isRefreshing: Bool { get async { refreshing } }
    func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult {
        summary.results[0]
    }
    func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult {
        lock.withLock { refreshAllMethods.append(method) }
        return summary
    }
    func refreshStatus(bundleID: String) async throws -> UnifiedTask? { nil }
    func cancelRefresh(bundleID: String) async throws {}
}

private final class FakeToggler2: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(isWiFiSatisfied: true)
    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool { false }
    func turnOnDataIfNeeded() async {}
    func restoreDataIfLeftOff() async {}
}

/// 可变过期日列表 + 跳过记录收集（状态机注入替身）。
private final class AutoRenewFakes: @unchecked Sendable {
    private let lock = NSLock()
    private var expirations: [Date?]
    private(set) var skipDetails: [String] = []
    private(set) var confirmedRuns = 0

    init(expirations: [Date?]) { self.expirations = expirations }

    func setExpirations(_ value: [Date?]) {
        lock.withLock { expirations = value }
    }

    var expirationDatesProvider: @Sendable () async -> [Date?] {
        { [self] in lock.withLock { expirations } }
    }

    var skipHistoryRecorder: @Sendable (String, Date) async -> Void {
        { [self] detail, _ in lock.withLock { skipDetails.append(detail) } }
    }

    func noteConfirmedRun() {
        lock.withLock { confirmedRuns += 1 }
    }
}

final class AutoRenewTests: XCTestCase {

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    /// 默认：开启、间隔 6、阈值 3、从未成功（已满间隔）、
    /// Wi-Fi、一个剩余 1 天的应用（≤ 阈值）。
    private func makeService(
        configuration: Configuration,
        refresh: FakeRefreshService = FakeRefreshService(),
        toggler: FakeToggler2 = FakeToggler2(),
        fakes: AutoRenewFakes = AutoRenewFakes(
            expirations: [Date().addingTimeInterval(24 * 3600)]
        )
    ) -> AutoRenewService {
        AutoRenewService(
            configuration: configuration,
            refreshService: refresh,
            toggler: toggler,
            expirationDatesProvider: fakes.expirationDatesProvider,
            skipHistoryRecorder: fakes.skipHistoryRecorder
        )
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    func testDisabledByDefault() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = makeService(configuration: configuration)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .disabled)
        XCTAssertEqual(service.currentReminderState, .none)
    }

    // 未满间隔：即使有应用剩余 ≤ 阈值也不执行、不提醒。
    func testNotDueWithinInterval() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.lcAutoRefreshIntervalDays = 6
        configuration.lcAutoRefreshLastSuccess = Date().addingTimeInterval(-2 * 24 * 3600)
        let refresh = FakeRefreshService()
        let service = makeService(configuration: configuration, refresh: refresh)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .notDue)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty)
        XCTAssertEqual(service.currentReminderState, .none)
    }

    // 满间隔 + 全部剩余 > 阈值：跳过、只记一次（同轮复查
    // 不重记），不记成功/尝试；剩余跨过阈值后照常触发。
    func testSkippedAllFreshRecordsOnceAndLaterTriggers() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.lcAutoRefreshRemainingThresholdDays = 3
        let refresh = FakeRefreshService()
        // 全部剩余 5 天 > 阈值 3。
        let fakes = AutoRenewFakes(
            expirations: [Date().addingTimeInterval(5 * 24 * 3600)]
        )
        let service = makeService(
            configuration: configuration, refresh: refresh, fakes: fakes
        )
        let first = await service.checkAndRunIfDue()
        XCTAssertEqual(first, .skippedAllFresh(recorded: true))
        XCTAssertEqual(fakes.skipDetails.count, 1)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty, "跳过不跑管线")
        XCTAssertNil(configuration.lcAutoRefreshLastSuccess)
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
        // 同轮后续打开仍复查，但不重复记。
        let second = await service.checkAndRunIfDue()
        XCTAssertEqual(second, .skippedAllFresh(recorded: false))
        XCTAssertEqual(fakes.skipDetails.count, 1, "同一轮只记一次")
        // 剩余跨过阈值（2 天 ≤ 3）+ Wi-Fi：照常触发执行，
        // 不被跳过标记永久吞掉。
        fakes.setExpirations([Date().addingTimeInterval(2 * 24 * 3600)])
        let third = await service.checkAndRunIfDue()
        XCTAssertEqual(third, .succeeded)
        XCTAssertEqual(refresh.refreshAllMethods, [.autoRefresh])
        XCTAssertNotNil(configuration.lcAutoRefreshLastSuccess)
    }

    // 满间隔 + 有 ≤ 阈值 + Wi-Fi：直接后台执行并记成功；
    // 成功后未满新间隔，复查不重复执行。
    func testDueWiFiRunsAndStampsSuccess() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let service = makeService(configuration: configuration, refresh: refresh)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(refresh.refreshAllMethods, [.autoRefresh])
        XCTAssertNotNil(configuration.lcAutoRefreshLastSuccess)
        let second = await service.checkAndRunIfDue()
        XCTAssertEqual(second, .notDue)
        XCTAssertEqual(refresh.refreshAllMethods.count, 1, "不重复执行")
    }

    // 满间隔 + 有 ≤ 阈值 + 蜂窝：只提醒（黄色态），不自动
    // 转跳、不跑管线、不记时间；复查仍只提醒。
    func testCellularOnlyReminds() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        toggler.env = RefreshEnvironment() // 蜂窝转跳模式
        let service = makeService(
            configuration: configuration, refresh: refresh, toggler: toggler
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .cellularReminderPending(promptDismissed: false))
        XCTAssertEqual(
            service.currentReminderState,
            .cellularPending(promptDismissed: false)
        )
        XCTAssertTrue(service.currentReminderState.shouldPromptOnTap)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty, "蜂窝不自动转跳")
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
        XCTAssertNil(configuration.lcAutoRefreshLastSuccess)
        let again = await service.checkAndRunIfDue()
        XCTAssertEqual(again, .cellularReminderPending(promptDismissed: false))
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty)
    }

    // 蜂窝确认：走确认通道（步进卡转跳）执行一次，提醒
    // 消费、记成功；无提醒时确认不执行。
    func testConfirmCellularRunsConfirmedRunner() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        toggler.env = RefreshEnvironment()
        let fakes = AutoRenewFakes(
            expirations: [Date().addingTimeInterval(24 * 3600)]
        )
        let service = makeService(
            configuration: configuration, refresh: refresh,
            toggler: toggler, fakes: fakes
        )
        service.setConfirmedRunner {
            fakes.noteConfirmedRun()
            return RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: true,
                    method: .autoRefresh, finishedAt: Date()
                )
            ], finishedAt: Date())
        }
        // 无提醒先确认：不执行。
        let early = await service.confirmCellularRenewal()
        XCTAssertEqual(early, .notPending)
        XCTAssertEqual(fakes.confirmedRuns, 0)

        _ = await service.checkAndRunIfDue()
        let outcome = await service.confirmCellularRenewal()
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(fakes.confirmedRuns, 1, "确认走转跳通道一次")
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty, "不走后台直调")
        XCTAssertEqual(service.currentReminderState, .none)
        XCTAssertNotNil(configuration.lcAutoRefreshLastSuccess)
        // 提醒已消费，重复确认不重复执行。
        let again = await service.confirmCellularRenewal()
        XCTAssertEqual(again, .notPending)
        XCTAssertEqual(fakes.confirmedRuns, 1)
    }

    // 取消确认：本轮不反复弹窗（shouldPromptOnTap 为
    // false），药丸保留黄色提醒；复查仍报已取消；切回
    // Wi-Fi 复查自动执行一次并清提醒。
    func testCancelSuppressesPromptAndWiFiAutoRuns() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        toggler.env = RefreshEnvironment() // 蜂窝
        let service = makeService(
            configuration: configuration, refresh: refresh, toggler: toggler
        )
        _ = await service.checkAndRunIfDue()
        service.dismissCellularPrompt()
        XCTAssertEqual(
            service.currentReminderState,
            .cellularPending(promptDismissed: true),
            "取消后保留黄色提醒"
        )
        XCTAssertFalse(
            service.currentReminderState.shouldPromptOnTap,
            "本轮不反复弹窗"
        )
        // 蜂窝复查：仍提醒、仍不弹窗、不执行。
        let recheck = await service.checkAndRunIfDue()
        XCTAssertEqual(recheck, .cellularReminderPending(promptDismissed: true))
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty)
        // 切回 Wi-Fi（网络变化复查）：按规则自动执行。
        toggler.env = RefreshEnvironment(isWiFiSatisfied: true)
        let wifi = await service.checkAndRunIfDue()
        XCTAssertEqual(wifi, .succeeded)
        XCTAssertEqual(refresh.refreshAllMethods, [.autoRefresh])
        XCTAssertEqual(service.currentReminderState, .none)
    }

    // 蜂窝提醒中剩余变为全部 > 阈值（如手动刷新后）：
    // 切 Wi-Fi 复查恢复正常并按跳过规则记一条，不执行。
    func testReminderClearsWhenAllFreshAgain() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        toggler.env = RefreshEnvironment()
        let fakes = AutoRenewFakes(
            expirations: [Date().addingTimeInterval(24 * 3600)]
        )
        let service = makeService(
            configuration: configuration, refresh: refresh,
            toggler: toggler, fakes: fakes
        )
        _ = await service.checkAndRunIfDue()
        XCTAssertTrue(service.currentReminderState.isPending)
        fakes.setExpirations([Date().addingTimeInterval(6 * 24 * 3600)])
        toggler.env = RefreshEnvironment(isWiFiSatisfied: true)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .skippedAllFresh(recorded: true))
        XCTAssertEqual(service.currentReminderState, .none)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty)
    }

    func testFailureBackoff24Hours() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.lcAutoRefreshLastSuccess = Date().addingTimeInterval(-10 * 24 * 3600)
        configuration.lcAutoRefreshLastAttempt = Date().addingTimeInterval(-3600)
        let service = makeService(configuration: configuration)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .notDue)
    }

    func testYieldsToManualRefresh() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        refresh.refreshing = true
        let service = makeService(configuration: configuration, refresh: refresh)
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .yieldedToManual)
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
    }

    func testWorkflowSessionNotInterfered() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        toggler.env = RefreshEnvironment(hasActiveWorkflowSession: true)
        let service = makeService(
            configuration: configuration, refresh: refresh, toggler: toggler
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .skippedWorkflowActive)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty)
        XCTAssertEqual(service.currentReminderState, .none)
    }

    // 间隔与阈值独立设定、各自夹取（1–6，0 按默认
    // 间隔 6 / 阈值 3）。
    func testIntervalAndThresholdClamping() {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = makeService(configuration: configuration)
        XCTAssertEqual(service.remainingThresholdDays, 3, "阈值默认 3")
        configuration.lcAutoRefreshIntervalDays = 0
        XCTAssertEqual(service.intervalDays, 6)
        configuration.lcAutoRefreshIntervalDays = 99
        XCTAssertEqual(service.intervalDays, 6)
        configuration.lcAutoRefreshIntervalDays = 3
        XCTAssertEqual(service.intervalDays, 3)
        configuration.lcAutoRefreshRemainingThresholdDays = 0
        XCTAssertEqual(service.remainingThresholdDays, 3)
        configuration.lcAutoRefreshRemainingThresholdDays = 99
        XCTAssertEqual(service.remainingThresholdDays, 6)
        configuration.lcAutoRefreshRemainingThresholdDays = 1
        XCTAssertEqual(service.remainingThresholdDays, 1)
        XCTAssertEqual(service.intervalDays, 3, "阈值不影响间隔")
    }

    // 剩余判定边界：恰等于阈值算 ≤；未知过期日算需要
    // 续签；无应用不触发。
    func testHasExpiringAppBoundaries() {
        let now = Date()
        XCTAssertTrue(AutoRenewService.hasExpiringApp(
            expirations: [now.addingTimeInterval(3 * 24 * 3600)],
            thresholdDays: 3, asOf: now
        ))
        XCTAssertFalse(AutoRenewService.hasExpiringApp(
            expirations: [now.addingTimeInterval(3 * 24 * 3600 + 60)],
            thresholdDays: 3, asOf: now
        ))
        XCTAssertTrue(AutoRenewService.hasExpiringApp(
            expirations: [nil], thresholdDays: 3, asOf: now
        ))
        XCTAssertFalse(AutoRenewService.hasExpiringApp(
            expirations: [], thresholdDays: 3, asOf: now
        ))
        XCTAssertTrue(AutoRenewService.hasExpiringApp(
            expirations: [now.addingTimeInterval(-3600)],
            thresholdDays: 3, asOf: now
        ), "已过期算 ≤ 阈值")
    }

    // MARK: 步进卡

    func testStepProgressSequences() {
        XCTAssertEqual(StepProgressKind.download.steps.count, 4)
        XCTAssertEqual(StepProgressKind.refreshWiFi.steps.count, 4)
        XCTAssertEqual(StepProgressKind.refreshJumps.steps.count, 6)
        // 直连 4 步只剩 Wi-Fi；蜂窝转跳/工作流走 6 步含开关步。
        XCTAssertEqual(StepProgressKind(mode: .directWiFi), .refreshWiFi)
        XCTAssertEqual(StepProgressKind(mode: .workflowToggle), .refreshJumps)
        XCTAssertEqual(StepProgressKind(mode: .shortcutJumps), .refreshJumps)
        XCTAssertFalse(StepProgressKind.refreshWiFi.steps.contains { $0.id == "toggleOff" })
        XCTAssertTrue(StepProgressKind.refreshJumps.steps.contains { $0.id == "toggleOff" })
        XCTAssertTrue(StepProgressKind.refreshJumps.steps.contains { $0.id == "toggleOn" })
    }

    func testStepProgressAdvance() {
        var card = StepProgressState(kind: .refreshJumps)
        card.advance(stage: "fetchingProfiles")
        XCTAssertEqual(card.currentIndex, 1)
        card.advance(stage: "togglingDataOff")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "injectingProfiles")
        XCTAssertEqual(card.currentIndex, 3)
        card.advance(stage: "togglingDataOn")
        XCTAssertEqual(card.currentIndex, 4)
        card.complete()
        XCTAssertTrue(card.isFinished)

        var wifi = StepProgressState(kind: .refreshWiFi)
        wifi.advance(stage: "togglingDataOff")
        XCTAssertEqual(wifi.currentIndex, 2, "Wi-Fi 模式开关点映射到注入步")
    }

    // MARK: 后台任务状态

    func testBackgroundRefreshTaskIdentifierDerivation() {
        // 未重签：与 Info.plist 精确条目一致（通配符条目
        // 系统不认，注册 / 调度恒错误 3）。
        XCTAssertEqual(
            BackgroundTaskServiceImpl.refreshTaskIdentifier(
                bundleIdentifier: "com.livestore.app"
            ),
            "com.livestore.app.bgtask.refresh"
        )
        // 重签后 Bundle ID 带团队后缀，plist 条目被签名管线
        // 按前缀同步改写，代码侧派生必须跟上。
        XCTAssertEqual(
            BackgroundTaskServiceImpl.refreshTaskIdentifier(
                bundleIdentifier: "com.livestore.app.ABCDE12345"
            ),
            "com.livestore.app.ABCDE12345.bgtask.refresh"
        )
        XCTAssertEqual(
            BackgroundTaskServiceImpl.refreshTaskIdentifier(
                bundleIdentifier: nil
            ),
            "com.livestore.app.bgtask.refresh"
        )
        XCTAssertEqual(
            BackgroundTaskServiceImpl.refreshTaskIdentifier(
                bundleIdentifier: ""
            ),
            "com.livestore.app.bgtask.refresh"
        )
    }

    func testBackgroundTaskStatePersistence() async throws {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bg-tests-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = BackgroundTaskServiceImpl(configuration: configuration, stateFileURL: url)
        try await service.persistTaskState(BackgroundTaskState(
            taskIdentifier: "t1", taskKind: "refreshAll",
            completedSteps: 1, totalSteps: 3, updatedAt: Date()
        ))
        try await service.persistTaskState(BackgroundTaskState(
            taskIdentifier: "t2", taskKind: "refreshAll",
            completedSteps: 3, totalSteps: 3, updatedAt: Date()
        ))
        // 新实例读回（进程重启恢复）；已完成的不在恢复列表。
        let restored = BackgroundTaskServiceImpl(configuration: configuration, stateFileURL: url)
        let tasks = try await restored.restoreTasks()
        XCTAssertEqual(tasks.map(\.taskIdentifier), ["t1"])
        try await restored.markTaskCompleted(taskIdentifier: "t1")
        let after = try await restored.restoreTasks()
        XCTAssertTrue(after.isEmpty)
    }
}

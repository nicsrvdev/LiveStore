// AutoRenewTests.swift — LiveStore Phase 5 Wave 4 测试
//
// 覆盖：auto-renew 判定（开关/间隔/失败退避/跳过开关/让路/成功
// 记时间）、步进卡步序与阶段映射、后台任务状态持久化恢复。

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

final class AutoRenewTests: XCTestCase {

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    func testDisabledByDefault() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let service = AutoRenewService(
            configuration: configuration,
            refreshService: FakeRefreshService(),
            toggler: FakeToggler2()
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .disabled)
    }

    func testDueRunsAndStampsSuccess() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let service = AutoRenewService(
            configuration: configuration, refreshService: refresh, toggler: FakeToggler2()
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(refresh.refreshAllMethods, [.autoRefresh])
        XCTAssertNotNil(configuration.lcAutoRefreshLastSuccess)
        // 同进程第二轮不重复跑。
        let second = await service.checkAndRunIfDue()
        XCTAssertEqual(second, .alreadyRanThisProcess)
    }

    func testNotDueWithinInterval() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.lcAutoRefreshIntervalDays = 6
        configuration.lcAutoRefreshLastSuccess = Date().addingTimeInterval(-2 * 24 * 3600)
        let service = AutoRenewService(
            configuration: configuration,
            refreshService: FakeRefreshService(),
            toggler: FakeToggler2()
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .notDue)
    }

    func testFailureBackoff24Hours() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.lcAutoRefreshLastSuccess = Date().addingTimeInterval(-10 * 24 * 3600)
        configuration.lcAutoRefreshLastAttempt = Date().addingTimeInterval(-3600)
        let service = AutoRenewService(
            configuration: configuration,
            refreshService: FakeRefreshService(),
            toggler: FakeToggler2()
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .notDue)
    }

    func testSkippedWhenToggleRequired() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        let toggler = FakeToggler2()
        // 蜂窝（非 Wi-Fi）→ 转跳模式 → 整轮跳过，绝不直刷
        // （srv 2026-12-08 决定）。
        toggler.env = RefreshEnvironment()
        let service = AutoRenewService(
            configuration: configuration, refreshService: refresh, toggler: toggler
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .skippedNoJumps)
        XCTAssertTrue(refresh.refreshAllMethods.isEmpty, "跳过时不跑管线")
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt, "跳过不记尝试时间")
        XCTAssertNil(configuration.lcAutoRefreshLastSuccess)
        XCTAssertTrue(service.hasSkippedHint)
        service.consumeSkippedHint()
        XCTAssertFalse(service.hasSkippedHint)
    }

    func testYieldsToManualRefresh() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let refresh = FakeRefreshService()
        refresh.refreshing = true
        let service = AutoRenewService(
            configuration: configuration, refreshService: refresh, toggler: FakeToggler2()
        )
        let outcome = await service.checkAndRunIfDue()
        XCTAssertEqual(outcome, .yieldedToManual)
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
    }

    func testIntervalClamping() {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let service = AutoRenewService(
            configuration: configuration,
            refreshService: FakeRefreshService(),
            toggler: FakeToggler2()
        )
        configuration.lcAutoRefreshIntervalDays = 0
        XCTAssertEqual(service.intervalDays, 6)
        configuration.lcAutoRefreshIntervalDays = 99
        XCTAssertEqual(service.intervalDays, 6)
        configuration.lcAutoRefreshIntervalDays = 3
        XCTAssertEqual(service.intervalDays, 3)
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

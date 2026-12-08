import XCTest
@testable import LiveStore

/// Phase 1 骨架的单元测试：只覆盖 Core 层已落地的行为，
/// 不写模拟业务数据，不测尚未实现的 Features / Services。
final class LiveStoreTests: XCTestCase {

    // MARK: - TaskManager

    func testTaskManagerSubmitStartsPending() async {
        let manager = InMemoryTaskManager()
        let task = await manager.submit(type: .refresh)
        XCTAssertEqual(task.status, .pending)
        XCTAssertEqual(task.stage, .preparing)
        XCTAssertEqual(task.progress, 0)
        XCTAssertEqual(task.retryCount, 0)
        XCTAssertNil(task.result)
    }

    func testTaskManagerStatusAndProgressFlow() async {
        let manager = InMemoryTaskManager()
        let task = await manager.submit(type: .download)
        await manager.setStatus(id: task.id, status: .running)
        await manager.setProgress(id: task.id, progress: 0.5, stage: .downloading)
        let updated = await manager.task(id: task.id)
        XCTAssertEqual(updated?.status, .running)
        XCTAssertEqual(updated?.progress, 0.5)
        XCTAssertEqual(updated?.stage, .downloading)
        XCTAssertNotNil(updated?.startedAt)
        await manager.setSuccess(id: task.id)
        let completed = await manager.task(id: task.id)
        XCTAssertEqual(completed?.status, .completed)
        XCTAssertEqual(completed?.result, .success)
    }

    func testTaskManagerCancelIsTerminal() async {
        let manager = InMemoryTaskManager()
        let task = await manager.submit(type: .install)
        await manager.setStatus(id: task.id, status: .running)
        await manager.cancel(id: task.id)
        let cancelled = await manager.task(id: task.id)
        XCTAssertEqual(cancelled?.status, .cancelled)
        // 终态任务不再接受状态变更。
        await manager.setSuccess(id: task.id)
        let stillCancelled = await manager.task(id: task.id)
        XCTAssertEqual(stillCancelled?.status, .cancelled)
    }

    func testTaskManagerFailureRecordsErrorCode() async {
        let manager = InMemoryTaskManager()
        let task = await manager.submit(type: .signing)
        await manager.setFailure(id: task.id, errorCode: "signing", message: "证书无效")
        let failed = await manager.task(id: task.id)
        XCTAssertEqual(failed?.status, .failed)
        XCTAssertEqual(failed?.errorCode, "signing")
        XCTAssertEqual(failed?.result, .failure(message: "证书无效"))
    }

    func testTaskManagerObserveReceivesUpdates() async {
        let manager = InMemoryTaskManager()
        let task = await manager.submit(type: .refresh)
        let stream = await manager.observe(id: task.id)
        let expectation = expectation(description: "observe running update")
        Task {
            for await updated in stream {
                if updated.status == .running {
                    expectation.fulfill()
                    break
                }
            }
        }
        await manager.setStatus(id: task.id, status: .running)
        await fulfillment(of: [expectation], timeout: 5)
    }

    // MARK: - EventBus

    func testEventBusPublishesToSubscriber() async {
        let bus = EventBus()
        let stream = await bus.stream()
        let expectation = expectation(description: "receive appDidBecomeActive")
        Task {
            for await event in stream {
                if event == .appDidBecomeActive {
                    expectation.fulfill()
                    break
                }
            }
        }
        await bus.publish(.appDidBecomeActive)
        await fulfillment(of: [expectation], timeout: 5)
    }

    // MARK: - Configuration

    func testConfigurationRoundTripsKeys() {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }
        let config = Configuration(standard: suite, appGroup: suite)
        config.tunnelOverridePeerIp = "10.7.0.1"
        config.excludedPeerIPs = ["192.0.2.1", "198.51.100.0/24"]
        config.isCellularRefreshSilent = true
        XCTAssertEqual(config.tunnelOverridePeerIp, "10.7.0.1")
        XCTAssertEqual(config.excludedPeerIPs, ["192.0.2.1", "198.51.100.0/24"])
        XCTAssertTrue(config.isCellularRefreshSilent)
        // 键名必须与 base 逐字一致。
        XCTAssertEqual(suite.string(forKey: "TunnelOverridePeerIp"), "10.7.0.1")
        XCTAssertEqual(suite.stringArray(forKey: "ExcludedPeerIPs"), ["192.0.2.1", "198.51.100.0/24"])
    }

    func testConfigurationKeepsMisspelledBetaKey() {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }
        let config = Configuration(standard: suite, appGroup: suite)
        // betaUdpatesTrack 的拼写错误是 base 原样，不得“修正”。
        config.betaUdpatesTrack = "nightly"
        XCTAssertEqual(suite.string(forKey: "betaUdpatesTrack"), "nightly")
        XCTAssertNil(suite.string(forKey: "betaUpdatesTrack"))
    }

    func testConfigurationDefaults() {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }
        let config = Configuration(standard: suite, appGroup: suite)
        XCTAssertEqual(config.remoteServerIp, "10.7.0.1")
        XCTAssertEqual(config.wireGuardServerPort, 51820)
        XCTAssertTrue(config.useLocalVPN)
        XCTAssertFalse(config.isCellularRefreshSilent)
        XCTAssertEqual(config.turnOffDataShortcutName, "TurnOffData")
        XCTAssertEqual(config.turnOnDataShortcutName, "TurnOnData")
        XCTAssertTrue(config.isRenewalNotificationEnabled)
        XCTAssertEqual(config.lcAutoRefreshIntervalDays, 6)
        XCTAssertFalse(config.lcAutoRefreshEnabled)
    }

    func testConfigurationReportsAppGroupSuiteAvailability() {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return
        }
        defer { suite.removePersistentDomain(forName: suiteName) }
        XCTAssertTrue(Configuration(standard: suite, appGroup: suite).isAppGroupSuiteAvailable)
        let fallback = Configuration(standard: suite, appGroup: nil)
        XCTAssertFalse(fallback.isAppGroupSuiteAvailable)
        // 回落时 App Group 侧键仍可读写（落标准 suite），不崩溃、不静默丢弃。
        fallback.lcAutoRefreshIntervalDays = 3
        XCTAssertEqual(fallback.lcAutoRefreshIntervalDays, 3)
    }

    // MARK: - AppError

    func testAppErrorHasReadableMessageAndCode() {
        let error = AppError.network(reason: "回环不可达")
        XCTAssertEqual(error.code, "network")
        XCTAssertTrue(error.message.contains("回环不可达"))
        XCTAssertEqual(error.errorDescription, error.message)
        XCTAssertEqual(AppError.migration(reason: "x").code, "migration")
        XCTAssertEqual(AppError.signing(reason: "x").code, "signing")
        XCTAssertEqual(AppError.storage(reason: "x").code, "storage")
        XCTAssertEqual(AppError.validation(reason: "x").code, "validation")
        XCTAssertEqual(AppError.runtime(reason: "x").code, "runtime")
        XCTAssertEqual(AppError.unknown(reason: "x").code, "unknown")
    }

    // MARK: - MigrationRunner

    func testMigrationRunnerAppliesDefaultStepsOnce() async throws {
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack)
        let firstRun = try await runner.runIfNeeded()
        XCTAssertEqual(firstRun, [1, 2])
        XCTAssertEqual(try runner.appliedVersions(), [1, 2])
        // 幂等：第二次运行跳过已应用步骤。
        let secondRun = try await runner.runIfNeeded()
        XCTAssertEqual(secondRun, [])
        XCTAssertEqual(try runner.appliedVersions(), [1, 2])
    }

    // MARK: - Logging

    func testUnifiedLoggerDoesNotTrap() {
        // 只验证调用不崩溃；日志内容由 os.log 承载，不做断言。
        UnifiedLogger.shared.info("test log", category: .core)
        UnifiedLogger.shared.error("test error", category: .database)
    }
}

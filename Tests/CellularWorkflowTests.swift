// CellularWorkflowTests.swift — LiveStore Phase 5 Wave 2 测试
//
// 覆盖：四步工作流 Step 序列（关数据宣布→确认→开数据宣布→确认→
// 结束）、陈旧纸条拒绝、孤儿会话收尾、数据开关管理器（跳转打开
// TurnOffData/TurnOnData、持久化镜像、蜂窝必转跳（旧 Silent 键
// 残留 / override 已设也不直刷）、工作流超时
// 不回退打开 Shortcuts）。

import Foundation
import XCTest

@testable import LiveStore

private final class FakeLoopbackProvider2: LoopbackProvider, @unchecked Sendable {
    let identifier = "fake"
    var loopbackEndpoint = LoopbackEndpoint.default
    var overridePeerIP: String?
    var excludedPeerIPs: [String] = []
    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { .connected }
    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        DeviceResponse(isSuccess: true)
    }
    func isLoopbackReady(timeout: TimeInterval) async -> Bool { true }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws { loopbackEndpoint = endpoint }
}

/// 固定蜂窝结论的探测替身：管理器环境判定不再读同步快照，
/// 测试显式注入蜂窝，避免真机 / 模拟器网络环境污染断言。
private struct FakeCellularProbe: NetworkEnvironmentProbing {
    func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult {
        NetworkEnvironmentProbeResult(
            kind: .cellular, interfaceKinds: [.cellular]
        )
    }
}

final class CellularWorkflowTests: XCTestCase {

    private func temporarySessionURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("workflow-tests-\(UUID().uuidString).json")
    }

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    // MARK: 四步 Step 序列

    func testWorkflowStepSequenceTogglesDataOffThenOn() async throws {
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        // 模拟管线：关数据挂起 → 注入 → 开数据挂起 → 完成。
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else { throw AppError.runtime(reason: "gone") }
            let off = await coordinator.requestToggleAndWait(desired: false)
            XCTAssertEqual(off, .confirmed)
            let on = await coordinator.requestToggleAndWait(desired: true)
            XCTAssertEqual(on, .confirmed)
            return RefreshAllResult(results: [
                RefreshResult(bundleIdentifier: "com.example.a", isSuccess: true,
                              method: .intentCellular, finishedAt: Date())
            ], finishedAt: Date())
        }

        let begin = coordinator.begin()
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)

        // 第一次 Continue：宣布关数据请求。
        let step1 = await coordinator.continueSession(continuation: begin.continuation)
        XCTAssertFalse(step1.finished)
        XCTAssertFalse(step1.cellularEnabled, "纸条应要求关蜂窝数据")
        XCTAssertEqual(step1.state, "dataOffRequested")

        // 第二次 Continue：确认关数据，宣布开数据请求。
        let step2 = await coordinator.continueSession(continuation: begin.continuation)
        XCTAssertFalse(step2.finished)
        XCTAssertTrue(step2.cellularEnabled, "纸条应要求开蜂窝数据")
        XCTAssertEqual(step2.state, "dataOnRequested")

        // 第三次 Continue：确认开数据，管线结束。
        let step3 = await coordinator.continueSession(continuation: begin.continuation)
        XCTAssertTrue(step3.finished)
        XCTAssertTrue(step3.cellularEnabled)
        XCTAssertEqual(step3.state, "succeeded")

        XCTAssertTrue(coordinator.finishSession(continuation: begin.continuation))
        XCTAssertFalse(coordinator.hasActiveSession)
    }

    func testStaleContinuationReturnsFinishedStep() async {
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2
        )
        let step = await coordinator.continueSession(continuation: "unknown")
        XCTAssertTrue(step.finished)
        XCTAssertTrue(step.cellularEnabled, "陈旧纸条必须要求开数据兜底")
        XCTAssertEqual(step.state, "interrupted")
        XCTAssertFalse(coordinator.finishSession(continuation: "unknown"))
    }

    func testOrphanSessionClosedAsInterrupted() async throws {
        let url = temporarySessionURL()
        // 先落盘一个未结束会话（模拟进程被杀前状态）。
        let first = CellularWorkflowCoordinator(
            sessionFileURL: url, toggleConfirmationTimeout: 1, continuePollTimeout: 0.2
        )
        first.setRefreshHandler {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = first.begin()
        XCTAssertTrue(first.hasActiveSession)

        // 新进程的协调员读回存档：本进程无管线 → 孤儿收尾。
        let second = CellularWorkflowCoordinator(
            sessionFileURL: url, toggleConfirmationTimeout: 1, continuePollTimeout: 0.2
        )
        let step = await second.continueSession(continuation: begin.continuation)
        XCTAssertTrue(step.finished)
        XCTAssertEqual(step.state, "interrupted")
        XCTAssertTrue(step.cellularEnabled)
    }

    func testToggleTimeoutWithdrawsRequest() async {
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 0.3,
            continuePollTimeout: 0.2
        )
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else { throw AppError.runtime(reason: "gone") }
            let outcome = await coordinator.requestToggleAndWait(desired: false)
            XCTAssertEqual(outcome, .timedOut)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        // 不调 Continue：按协议，Continue 会确认已宣布的开关请求，
        // 反复调用就不是超时场景了。等管线自己超时收尾后再看状态。
        // 模拟器高负载下管线收尾可能远超固定等待；不调
        // Continue（会确认请求破坏超时场景），轮询会话
        // 活动状态等管线自己超时收尾（上限 30 秒）。
        for _ in 0..<60 where coordinator.hasActiveSession {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let step = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(step.finished)
    }

    // MARK: 数据开关管理器

    func testShortcutJumpsOpenTurnOffAndTurnOn() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let coordinator = CellularWorkflowCoordinator(sessionFileURL: temporarySessionURL())
        var opened: [String] = []
        let lock = NSLock()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: FakeCellularProbe(),
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0
        )
        let environment = await manager.environment()
        XCTAssertEqual(RefreshModeDecision.decide(environment), .shortcutJumps)

        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "关数据必须置持久化镜像")
        await manager.turnOnDataIfNeeded()
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff, "恢复成功必须清镜像")
        XCTAssertEqual(opened.count, 2)
        XCTAssertTrue(opened[0].contains("TurnOffData"))
        XCTAssertTrue(opened[1].contains("TurnOnData"))
    }

    func testCellularAlwaysJumpsDespiteLegacySilentKeyAndOverridePeer() async {
        // srv 2026-12-08 决定：蜂窝不做直刷。旧 Silent 键残留在
        // defaults 里、override 对端已设（端点配置保留），应用内
        // 蜂窝刷新仍必走 TurnOffData / TurnOnData 转跳。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        UserDefaults(suiteName: suiteName)?.set(true, forKey: "isCellularRefreshSilent")
        configuration.tunnelOverridePeerIp = "10.7.0.1"
        let coordinator = CellularWorkflowCoordinator(sessionFileURL: temporarySessionURL())
        var opened: [String] = []
        let lock = NSLock()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: FakeCellularProbe(),
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0
        )
        let environment = await manager.environment()
        XCTAssertEqual(RefreshModeDecision.decide(environment), .shortcutJumps)
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertEqual(opened.count, 2)
        XCTAssertTrue(opened[0].contains("TurnOffData"))
        XCTAssertTrue(opened[1].contains("TurnOnData"))
        // override 对端配置本身保留（回环端点），只是不再据此直刷。
        XCTAssertEqual(configuration.tunnelOverridePeerIp, "10.7.0.1")
    }

    func testRestoreDataIfLeftOffUsesMirror() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.cellularRefreshDataTurnedOff = true
        let coordinator = CellularWorkflowCoordinator(sessionFileURL: temporarySessionURL())
        var opened: [String] = []
        let lock = NSLock()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: FakeCellularProbe(),
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0
        )
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened[0].contains("TurnOnData"))
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testShortcutNameSanitization() {
        XCTAssertEqual(
            CellularDataToggleManager.sanitizeShortcutName(" Turn\nOff ", fallback: "TurnOffData"),
            "TurnOff"
        )
        XCTAssertEqual(
            CellularDataToggleManager.sanitizeShortcutName("  ", fallback: "TurnOffData"),
            "TurnOffData"
        )
        let url = CellularDataToggleManager.shortcutURL(name: "My Shortcut", fallback: "TurnOffData")
        XCTAssertTrue(url.absoluteString.contains("My%20Shortcut"))
    }
}

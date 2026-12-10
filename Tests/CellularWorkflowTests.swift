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

    // MARK: 终局保留 / 恢复轮 / Finish 取消（D-3/D-5/D-6/D-7/D-8）

    private func writeSessionArchive(
        to url: URL, continuation: String,
        desired: Bool, announcedDesired: Bool,
        requestSequence: Int, announcedSequence: Int,
        confirmedSequence: Int
    ) throws {
        let archive: [String: Any] = [
            "continuation": continuation,
            "taskId": "t",
            "stage": "running",
            "desiredCellularEnabled": desired,
            "awaitingConfirmation": true,
            "requestSequence": requestSequence,
            "confirmedSequence": confirmedSequence,
            "announcedSequence": announcedSequence,
            "finished": false,
            "successCount": 0,
            "failureCount": 0,
            "errorMessage": "",
            "announcedDesiredCellularEnabled": announcedDesired,
            "restoreRoundDelivered": false,
            "finishRequested": false,
            "createdAt": "2026-12-10T00:00:00Z",
            "updatedAt": "2026-12-10T00:00:00Z",
        ]
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
    }

    func testRepeatContinueAfterFinishReturnsRealOutcome() async {
        // D-5：已结束重复 Continue 返回原计数，不报陈旧。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 5, continuePollTimeout: 2)
        coordinator.setRefreshHandler {
            RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: true,
                    method: .intentCellular, finishedAt: Date()),
                RefreshResult(
                    bundleIdentifier: "com.example.b", isSuccess: true,
                    method: .intentCellular, finishedAt: Date()),
            ], finishedAt: Date())
        }
        let begin = coordinator.begin()
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.successCount, 2)
        let repeated = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(repeated.finished)
        XCTAssertTrue(repeated.cellularEnabled)
        XCTAssertEqual(repeated.successCount, 2, "重复 Continue 不得覆盖成功计数")
        XCTAssertEqual(repeated.failureCount, 0)
        XCTAssertEqual(repeated.state, "succeeded")
        // 陈旧 continuation 仍拒绝且不触碰当前会话。
        let stale = await coordinator.continueSession(
            continuation: "stale-token")
        XCTAssertEqual(stale.state, "interrupted")
        let stillReal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertEqual(stillReal.successCount, 2)
        XCTAssertTrue(coordinator.finishSession(
            continuation: begin.continuation))
    }

    func testOrphanAnnouncedDataOffGetsRestoreRoundBeforeTerminal() async throws {
        // D-3：已宣布关数据未确认、进程被杀（新协调员无
        // 管线）→ 先一轮未结束 + 开数据，下一轮才终局，
        // 且恢复轮不重复。
        let url = temporarySessionURL()
        try writeSessionArchive(
            to: url, continuation: "orphan-off", desired: false,
            announcedDesired: false, requestSequence: 1,
            announcedSequence: 1, confirmedSequence: 0)
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: url, toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2)
        let restore = await coordinator.continueSession(
            continuation: "orphan-off")
        XCTAssertFalse(restore.finished, "先给恢复轮让循环开数据")
        XCTAssertTrue(restore.cellularEnabled)
        let terminal = await coordinator.continueSession(
            continuation: "orphan-off")
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "interrupted")
        XCTAssertEqual(terminal.failureCount, 1)
        let repeated = await coordinator.continueSession(
            continuation: "orphan-off")
        XCTAssertTrue(repeated.finished, "恢复轮落盘防重复")
        XCTAssertTrue(coordinator.finishSession(
            continuation: "orphan-off"))
    }

    func testOrphanUnannouncedDataOnRequestGetsRestoreRound() async throws {
        // D-3 同理：desired=true 但开数据请求未宣布，上一
        // 张纸条仍是关数据 → 同样先恢复轮。
        let url = temporarySessionURL()
        try writeSessionArchive(
            to: url, continuation: "orphan-on", desired: true,
            announcedDesired: false, requestSequence: 2,
            announcedSequence: 1, confirmedSequence: 1)
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: url, toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2)
        let restore = await coordinator.continueSession(
            continuation: "orphan-on")
        XCTAssertFalse(restore.finished)
        XCTAssertTrue(restore.cellularEnabled)
        let terminal = await coordinator.continueSession(
            continuation: "orphan-on")
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "interrupted")
    }

    func testOrphanUnannouncedDataOffRequestEndsDirectly() async throws {
        // 关数据请求未宣布：纸条未交付、数据没关过，
        // 直接终局不加恢复轮。
        let url = temporarySessionURL()
        try writeSessionArchive(
            to: url, continuation: "orphan-unannounced", desired: false,
            announcedDesired: true, requestSequence: 1,
            announcedSequence: 0, confirmedSequence: 0)
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: url, toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2)
        let terminal = await coordinator.continueSession(
            continuation: "orphan-unannounced")
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "interrupted")
    }

    func testBeginThenImmediateContinueIsNotOrphan() async {
        // D-6：begin 锁内原子置位管线标志，紧接着的
        // Continue 不误判孤儿。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 5, continuePollTimeout: 0.2)
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else {
                throw AppError.runtime(reason: "gone")
            }
            _ = await coordinator.requestToggleAndWait(desired: false)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        let step = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(step.finished, "不得误判孤儿收尾")
        XCTAssertNotEqual(step.state, "interrupted")
        _ = coordinator.finishSession(continuation: begin.continuation)
    }

    func testFinishRunningWithDataOffCancelsAndRestoresViaContinue() async {
        // D-8：运行中 Finish 取消管线；数据已宣布关闭时
        // 返回 false 保留会话，Continue 恢复轮后终局，
        // 再 Finish 清理。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 30, continuePollTimeout: 2)
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else {
                throw AppError.runtime(reason: "gone")
            }
            _ = await coordinator.requestToggleAndWait(desired: false)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        let announced = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(announced.cellularEnabled)
        XCTAssertFalse(
            coordinator.finishSession(continuation: begin.continuation),
            "数据关着时 Finish 不得直接清理悬置")
        let restore = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(restore.finished)
        XCTAssertTrue(restore.cellularEnabled)
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "interrupted")
        XCTAssertEqual(terminal.failureCount, 1)
        XCTAssertTrue(coordinator.finishSession(
            continuation: begin.continuation))
    }

    func testLatePipelineFinishDoesNotClearNewSessionFlag() async {
        // D-6/D-8：Finish 取消 A（数据开着，直接清理）后
        // begin B；A 管线迟到收尾不得清 B 的管线标志，
        // B 的 Continue 不得误判孤儿。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 5, continuePollTimeout: 0.2)
        let lock = NSLock()
        var callCount = 0
        coordinator.setRefreshHandler { [weak coordinator] in
            let call = lock.withLock { () -> Int in
                callCount += 1
                return callCount
            }
            if call == 1 {
                // 忽略取消，迟到返回成功。
                try? await Task.sleep(nanoseconds: 300_000_000)
                return RefreshAllResult(results: [], finishedAt: Date())
            }
            guard let coordinator else {
                throw AppError.runtime(reason: "gone")
            }
            _ = await coordinator.requestToggleAndWait(desired: false)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let first = coordinator.begin()
        XCTAssertTrue(
            coordinator.finishSession(continuation: first.continuation),
            "数据开着时 Finish 取消并清理返回 true")
        let second = coordinator.begin()
        XCTAssertNotEqual(first.continuation, second.continuation)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let step = await coordinator.continueSession(
            continuation: second.continuation)
        XCTAssertFalse(step.finished, "迟到收尾不得让新会话误判孤儿")
        _ = coordinator.finishSession(continuation: second.continuation)
    }

    func testCorruptArchiveAndPersistFailureLogErrors() async throws {
        // D-7：解码失败 / 落盘失败记 error，不静默。
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var messages: [String] = []
            func record(_ entry: LogEntry) {
                lock.withLock { messages.append(entry.message) }
            }
        }
        let recorder = Recorder()
        let logger = UnifiedLogger(
            configuration: .fixed(.debug, dedupeWindow: 0)
        ) { entry in recorder.record(entry) }

        let corruptURL = temporarySessionURL()
        try Data("{not-json".utf8).write(to: corruptURL)
        let corrupt = CellularWorkflowCoordinator(
            sessionFileURL: corruptURL, toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2, logger: logger)
        _ = await corrupt.continueSession(continuation: "whatever")
        XCTAssertTrue(
            recorder.messages.contains { $0.contains("存档读回失败") },
            "解码失败必须记 error 日志")

        let unwritable = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-dir-\(UUID().uuidString)")
            .appendingPathComponent("session.json")
        let failing = CellularWorkflowCoordinator(
            sessionFileURL: unwritable, toggleConfirmationTimeout: 1,
            continuePollTimeout: 0.2, logger: logger)
        _ = failing.begin()
        XCTAssertTrue(
            recorder.messages.contains { $0.contains("会话落盘失败") },
            "落盘失败必须记 error 日志")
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

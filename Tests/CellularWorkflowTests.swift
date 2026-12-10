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

/// 状态化探测替身：蜂窝接口存在性可由测试 / opener 翻转，
/// 钉死开关后核实（消失 / 出现 / 不可知降级）语义；管理器
/// 环境判定不再读同步快照，避免真机网络污染断言。
private final class FakeToggleProbe: NetworkEnvironmentProbing, @unchecked Sendable {
    enum Presence {
        /// 蜂窝接口在列（数据开）。
        case present
        /// 蜂窝接口消失（数据关；纯蜂窝场景 kind 为 unknown，
        /// 接口集合只剩隧道——核实以接口集合为准）。
        case absent
        /// 探测超时拿不到快照。
        case unknown
    }

    private let lock = NSLock()
    private var _presence: Presence = .present
    private(set) var probeCount = 0

    var presence: Presence {
        get { lock.withLock { _presence } }
        set { lock.withLock { _presence = newValue } }
    }

    func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult {
        let current = lock.withLock { () -> Presence in
            probeCount += 1
            return _presence
        }
        switch current {
        case .present:
            return NetworkEnvironmentProbeResult(
                kind: .cellular, interfaceKinds: [.cellular]
            )
        case .absent:
            return NetworkEnvironmentProbeResult(
                kind: .unknown, interfaceKinds: [.other]
            )
        case .unknown:
            return NetworkEnvironmentProbeResult(
                kind: .unknown, interfaceKinds: nil, timedOut: true
            )
        }
    }
}

/// 已打开快捷指令 URL 记录盒。
private final class OpenedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [String] = []
    var urls: [String] { lock.withLock { _urls } }
    func append(_ url: String) { lock.withLock { _urls.append(url) } }
}

/// 计数盒（管线点火次数等，handler 闭包内记录）。
private final class IntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.withLock { _value } }
    @discardableResult
    func increment() -> Int {
        lock.withLock {
            _value += 1
            return _value
        }
    }
}

/// 开关结果盒（工作流 handler 内记录 manager 返回值）。
private final class ToggleResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool?
    var value: Bool? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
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
        // Finish 容错（2026-12-10）：无会话/传错参容错清理返回 true，幂等不吞通知。
        XCTAssertTrue(coordinator.finishSession(continuation: "unknown"))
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
        let probe = FakeToggleProbe()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: probe,
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                // 替身快捷指令真开关数据：蜂窝接口存在性随之
                // 翻转，开关后核实才能通过。
                probe.presence = url.absoluteString.contains("TurnOffData")
                    ? .absent : .present
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0,
            toggleVerificationTimeout: 1,
            toggleVerificationPollInterval: 0.05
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
        let probe = FakeToggleProbe()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: probe,
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                // 替身快捷指令真开关数据：蜂窝接口存在性随之
                // 翻转，开关后核实才能通过。
                probe.presence = url.absoluteString.contains("TurnOffData")
                    ? .absent : .present
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0,
            toggleVerificationTimeout: 1,
            toggleVerificationPollInterval: 0.05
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
        let probe = FakeToggleProbe()
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator,
            networkProbe: probe,
            shortcutOpener: { url in
                lock.withLock { opened.append(url.absoluteString) }
                // 替身快捷指令真开关数据：蜂窝接口存在性随之
                // 翻转，开关后核实才能通过。
                probe.presence = url.absoluteString.contains("TurnOffData")
                    ? .absent : .present
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0,
            toggleVerificationTimeout: 1,
            toggleVerificationPollInterval: 0.05
        )
        // 打开 App 不自动跳快捷指令（srv 2026-12-10）：
        // 探针蜂窝接口在列 = 数据其实开着，清陈旧镜像，
        // 不转跳 TurnOnData。
        await manager.restoreDataIfLeftOff()
        XCTAssertTrue(opened.isEmpty, "前台恢复不得自动转跳")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    // MARK: 开关核实 / 镜像 / 恢复守卫

    private func makeToggleManager(
        configuration: Configuration,
        coordinator: CellularWorkflowCoordinator? = nil,
        probe: FakeToggleProbe,
        opened: OpenedBox,
        verificationTimeout: TimeInterval = 0.3,
        opener: (@Sendable (URL) -> Bool)? = nil
    ) -> CellularDataToggleManager {
        CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider2(),
            coordinator: coordinator
                ?? CellularWorkflowCoordinator(sessionFileURL: temporarySessionURL()),
            networkProbe: probe,
            shortcutOpener: { url in
                opened.append(url.absoluteString)
                if let opener { return opener(url) }
                probe.presence = url.absoluteString.contains("TurnOffData")
                    ? .absent : .present
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0,
            toggleVerificationTimeout: verificationTimeout,
            toggleVerificationPollInterval: 0.05
        )
    }

    func testAlreadyOffVerifiedSkipsToggle() async {
        // 已关标记存在且核实蜂窝接口真消失：跳过重复关数据，
        // 返回通过且不再打开 TurnOffData。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened
        )
        let first = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(first)
        XCTAssertEqual(opened.urls.count, 1)
        let second = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(second, "已关核实属实应视为通过")
        XCTAssertEqual(opened.urls.count, 1, "核实已关不得重复转跳")
        await manager.turnOnDataIfNeeded()
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testAlreadyOffStaleMarkRetoggles() async {
        // 已关标记陈旧（蜂窝接口仍在）：清标记走正常关数据，
        // 不得无日志短路假装已关。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened
        )
        let first = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(first)
        // 数据被外部重新打开，标记变陈旧。
        probe.presence = .present
        let second = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(second)
        XCTAssertEqual(opened.urls.count, 2, "标记陈旧必须重新转跳关数据")
        XCTAssertTrue(opened.urls[1].contains("TurnOffData"))
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testShortcutTurnOffProbeMismatchStillConfirmed() async {
        // TurnOffData 打开成功但探针蜂窝接口仍在：确认以
        // 打开成功为准（对齐一体版 LC），探针不匹配只
        // 告警、返回 true 继续注入，真失败由回环探活 /
        // 注入如实报出；镜像保留使恢复照常发出
        // TurnOnData 并核实清镜像。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened,
            opener: { _ in true }
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff, "打开成功即确认，探针不匹配不得整批放弃")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "镜像必须保留待恢复")
        await manager.turnOnDataIfNeeded()
        XCTAssertEqual(opened.urls.count, 2)
        XCTAssertTrue(opened.urls[1].contains("TurnOnData"))
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testShortcutTurnOnUnverifiedKeepsMirror() async {
        // TurnOnData 打开成功但蜂窝接口仍未出现：不清镜像，
        // 挂回前台恢复（不误报已恢复）。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened,
            opener: { url in
                if url.absoluteString.contains("TurnOffData") {
                    probe.presence = .absent
                }
                return true
            }
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertTrue(opened.urls[1].contains("TurnOnData"))
        XCTAssertTrue(
            configuration.cellularRefreshDataTurnedOff,
            "开数据未核实出现不得清镜像"
        )
    }

    func testProbeUnknownDegradesTurnOff() async {
        // 探测全程不可知：关数据降级放行不误判失败（日志
        // 明示降级），镜像照常置位待恢复核实。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        probe.presence = .unknown
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened,
            opener: { _ in true }
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff, "探测不可知不得误判关数据失败")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff)
        XCTAssertEqual(probe.probeCount, 1, "确认后只单次探针记日志，不轮询否决")
    }

    func testWorkflowNoSessionSetsMirrorAndTurnOnReallyOpens() async {
        // 工作流无会话关数据未确认：置镜像；恢复不转跳
        // TurnOnData（快捷指令入口永不转跳，srv
        // 2026-12-10），探针蜂窝在列清镜像。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .workflowToggle)
        XCTAssertFalse(turnedOff)
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "无会话也须置镜像待恢复")
        await manager.turnOnDataIfNeeded()
        XCTAssertTrue(opened.urls.isEmpty, "工作流路径恢复不得转跳 TurnOnData")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff,
                       "探针蜂窝在列清镜像")
    }

    func testWorkflowTurnOffTimeoutSetsMirror() async {
        // 工作流关数据确认超时：返回 false 且置镜像（数据
        // 可能已关），恢复路径不脱钩。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 0.3,
            continuePollTimeout: 0.2
        )
        coordinator.setRefreshHandler {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        _ = coordinator.begin()
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, coordinator: coordinator,
            probe: probe, opened: opened
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .workflowToggle)
        XCTAssertFalse(turnedOff)
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "确认超时必须置镜像")
        XCTAssertTrue(opened.urls.isEmpty, "工作流超时不回退打开 Shortcuts")
    }

    func testWorkflowConfirmedButCellularStillPresentProceeds() async {
        // Continue 已确认关数据但探针蜂窝接口仍在（srv
        // 2026-12-10 21:12 真机形态）：确认以 Continue
        // 为准返回 true，探针不匹配只告警，镜像保留待
        // 恢复；真失败由回环探活 / 注入如实报出。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 0.5
        )
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, coordinator: coordinator,
            probe: probe, opened: opened
        )
        let resultBox = ToggleResultBox()
        coordinator.setRefreshHandler {
            resultBox.value = await manager.turnOffDataIfNeeded(mode: .workflowToggle)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        _ = await coordinator.continueSession(continuation: begin.continuation)
        _ = await coordinator.continueSession(continuation: begin.continuation)
        for _ in 0..<100 where resultBox.value == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(resultBox.value, true, "Continue 确认即通过，探针不匹配不整批放弃")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "镜像必须保留待恢复")
        XCTAssertTrue(opened.urls.isEmpty)
    }

    func testWorkflowTurnOnConfirmedButCellularAbsentKeepsMirror() async {
        // Continue 已确认开数据但蜂窝接口仍未出现：不清
        // 镜像，挂回前台恢复。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 1
        )
        let probe = FakeToggleProbe()
        probe.presence = .absent
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, coordinator: coordinator,
            probe: probe, opened: opened
        )
        let doneBox = ToggleResultBox()
        coordinator.setRefreshHandler {
            _ = await manager.turnOffDataIfNeeded(mode: .workflowToggle)
            await manager.turnOnDataIfNeeded()
            doneBox.value = true
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        _ = await coordinator.continueSession(continuation: begin.continuation)
        _ = await coordinator.continueSession(continuation: begin.continuation)
        _ = await coordinator.continueSession(continuation: begin.continuation)
        for _ in 0..<100 where doneBox.value == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(doneBox.value, true)
        XCTAssertTrue(
            configuration.cellularRefreshDataTurnedOff,
            "工作流开数据未核实出现不得清镜像"
        )
        XCTAssertTrue(opened.urls.isEmpty, "工作流路径不转跳 Shortcuts")
    }

    func testRestoreDeferredDuringBatchToggle() async {
        // 本轮转跳批次进行中（已关数据、恢复未完）回前台
        // 恢复不得抢先开数据；批次恢复完成后恢复路径可用。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        XCTAssertEqual(opened.urls.count, 1)
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.urls.count, 1, "批次进行中恢复不得抢先转跳 TurnOnData")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff)
        // 批次恢复执行方照常开数据并解除守卫。
        await manager.turnOnDataIfNeeded()
        XCTAssertEqual(opened.urls.count, 2)
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
        // 守卫解除后遗留镜像回前台恢复：探针数据开着，
        // 清镜像不转跳（打开 App 不自动跳快捷指令）。
        configuration.cellularRefreshDataTurnedOff = true
        probe.presence = .present
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.urls.count, 2, "前台恢复不得补转跳 TurnOnData")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testClassifyPresenceUsesPathStatusWhenInterfaceLingers() {
        // 19:24 真机：原生关数据后 pdp_ip0 仍在列但 path
        // 已 unsatisfied——判已关，不误杀整批。satisfied
        // 仍判在列；Wi-Fi 在列时 status 由 Wi-Fi 决定，
        // 不据此判蜂窝已关；status 缺失退回接口判据。
        func result(
            _ kinds: Set<NetworkInterfaceKind>, _ status: String?
        ) -> NetworkEnvironmentProbeResult {
            NetworkEnvironmentProbeResult(
                kind: .cellular, interfaceKinds: kinds,
                interfaceNames: ["pdp_ip0"], pathStatus: status)
        }
        XCTAssertEqual(
            CellularDataToggleManager.classifyPresence(
                result([.cellular, .other], "unsatisfied")), .absent)
        XCTAssertEqual(
            CellularDataToggleManager.classifyPresence(
                result([.cellular], "satisfied")), .present)
        XCTAssertEqual(
            CellularDataToggleManager.classifyPresence(
                result([.cellular, .wifi], "unsatisfied")), .present)
        XCTAssertEqual(
            CellularDataToggleManager.classifyPresence(
                result([.cellular], nil)), .present)
        XCTAssertEqual(
            CellularDataToggleManager.classifyPresence(
                result([.other], "unsatisfied")), .absent)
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

    // MARK: 转跳隔离（srv 2026-12-10 18:11 / 打开 App 跳转）

    func testShortcutJumpGateMatrix() {
        // 快捷指令入口 / 后台永不转跳；未确认自动续签不转跳；
        // 药丸确认授权后 autoRefresh 才可转跳；手动确认可转跳。
        for method in [RefreshMethod.intentWiFi, .intentCellular,
                       .background, .silentCellular, .directLoopback] {
            XCTAssertFalse(
                ShortcutJumpGate.isJumpAllowed(
                    method: method, hasConfirmedAuthorization: true),
                "\(method) 永不转跳 TurnOffData")
        }
        XCTAssertFalse(ShortcutJumpGate.isJumpAllowed(
            method: .autoRefresh, hasConfirmedAuthorization: false))
        XCTAssertTrue(ShortcutJumpGate.isJumpAllowed(
            method: .autoRefresh, hasConfirmedAuthorization: true))
        XCTAssertTrue(ShortcutJumpGate.isJumpAllowed(
            method: .inAppManual, hasConfirmedAuthorization: false))
    }

    func testForegroundRestoreNeverJumpsWhenDataReallyOff() async {
        // 数据真关着 + 陈旧镜像：打开 App 前台恢复也不跳
        // 快捷指令，镜像保留待用户确认路径恢复。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.cellularRefreshDataTurnedOff = true
        let probe = FakeToggleProbe()
        probe.presence = .absent
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened)
        await manager.restoreDataIfLeftOff()
        XCTAssertTrue(opened.urls.isEmpty, "打开 App 不得自动跳快捷指令")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff,
                      "数据真关着保留镜像，不假装已恢复")
    }

    func testShortcutJumpAuthorizationOneShot() {
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened)
        XCTAssertFalse(manager.consumeShortcutJumpAuthorization(),
                       "未武装不得消费出授权")
        manager.armShortcutJumpAuthorization()
        XCTAssertTrue(manager.consumeShortcutJumpAuthorization())
        XCTAssertFalse(manager.consumeShortcutJumpAuthorization(),
                       "授权一次性，第二次消费失败")
    }

    func testUnknownSegmentedDedupesWithinWindow() async {
        // 18:14 双轮 unknown 历史：10 秒内重复 unknown 触发
        // 返回上一轮终局，不起新批次（不重复写历史）；窗口
        // 外手动复测如实新起（旧 60 秒窗整轮静默吞轮）。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        var pipelineRuns = 0
        let handler: @Sendable () async throws -> RefreshAllResult = {
            pipelineRuns += 1
            return RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: false,
                    method: .intentWiFi, finishedAt: Date(),
                    errorDescription: "network unknown"),
            ], finishedAt: Date())
        }
        let first = coordinator.beginSegmented(
            networkKind: .unknown, handler: handler)
        let terminal = await coordinator.continueSession(
            continuation: first.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(pipelineRuns, 1)
        let second = coordinator.beginSegmented(
            networkKind: .unknown, handler: handler)
        XCTAssertTrue(second.finished, "去重返回上一轮终局纸条")
        XCTAssertEqual(second.continuation, first.continuation)
        XCTAssertEqual(second.failureCount, 1)
        XCTAssertEqual(pipelineRuns, 1, "不得重复起批次写第二轮历史")
        // 网络恢复 Wi-Fi 后照常新起。
        let wifi = coordinator.beginSegmented(
            networkKind: .wifi, handler: handler)
        XCTAssertFalse(wifi.finished)
        XCTAssertNotEqual(wifi.continuation, first.continuation)
        _ = await coordinator.continueSession(
            continuation: wifi.continuation)
        XCTAssertEqual(pipelineRuns, 2)
    }

    func testStepForContinuationReadsLiveSessionOnly() async {
        // App Intents 实体查询活查（fork 同款）：匹配标识
        // 读回活会话纸条，不匹配返回 nil 不冒充。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        coordinator.setRefreshHandler {
            RefreshAllResult(results: [], finishedAt: Date())
        }
        let first = coordinator.begin()
        let lookedUp = coordinator.step(
            forContinuation: first.continuation)
        XCTAssertEqual(lookedUp?.continuation, first.continuation)
        XCTAssertNil(coordinator.step(forContinuation: "stale-id"))
        _ = await coordinator.continueSession(
            continuation: first.continuation)
    }

    // MARK: 会话总时限看门狗（srv 2026-12-10 19:23/19:24 蜂窝空转）

    func testHungPipelineExpiresToTerminalStepWithinContinue() async {
        // 管线在首个开关请求前挂住（取描述文件无界等待）：
        // Continue 不得每轮返回同一张 running 纸条耗尽
        // 快捷指令 20 轮；总时限到即取消管线、终局
        // interrupted 带失败数，循环正常退出。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 10,
            sessionTimeout: 3
        )
        let cancelled = ToggleResultBox()
        coordinator.setRefreshHandler {
            try await withTaskCancellationHandler {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } onCancel: {
                cancelled.value = true
            }
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        XCTAssertFalse(begin.finished)
        let started = Date()
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertLessThan(
            Date().timeIntervalSince(started), 9,
            "超时终局必须在本轮 Continue 内交付，不等 20 轮耗尽")
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled, "终局期望开数据")
        XCTAssertEqual(terminal.state, "interrupted")
        XCTAssertEqual(terminal.successCount, 0)
        XCTAssertEqual(terminal.failureCount, 1)
        XCTAssertFalse(terminal.errorMessage.isEmpty)
        // 管线任务被取消（不继续占单飞队列毒化下一批）。
        for _ in 0..<40 where cancelled.value != true {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(cancelled.value, true, "超时必须取消挂住的管线")
        XCTAssertTrue(
            coordinator.finishSession(continuation: begin.continuation))
        XCTAssertFalse(coordinator.hasActiveSession)
    }

    func testExpiredSessionDoesNotPoisonNextBegin() async throws {
        // 空转后尾部 Finish 传错参未清理的超时会话：下一轮
        // begin 必须终局取消旧管线并重新点火新会话，而不是
        // 返回同一张 running 纸条让新一轮继续空转。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 10,
            sessionTimeout: 3
        )
        let runs = IntBox()
        coordinator.setRefreshHandler {
            if runs.increment() == 1 {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
            return RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: true,
                    method: .intentCellular, finishedAt: Date())
            ], finishedAt: Date())
        }
        let first = coordinator.begin()
        XCTAssertFalse(first.finished)
        try await Task.sleep(nanoseconds: 3_500_000_000)
        let second = coordinator.begin()
        XCTAssertNotEqual(
            second.continuation, first.continuation,
            "超时毒化会话不得被下一轮 begin 原样返回")
        XCTAssertFalse(second.finished)
        XCTAssertTrue(second.cellularEnabled)
        let terminal = await coordinator.continueSession(
            continuation: second.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.successCount, 1)
        XCTAssertEqual(terminal.failureCount, 0)
        XCTAssertEqual(runs.value, 2, "新会话必须真点火新管线")
    }

    func testExpiryAfterDataOffAnnouncedGetsRestoreRoundFirst() async {
        // 已宣布关数据后管线挂住超时：终局交付前先给一轮
        // 开数据恢复纸条（D-3），下一轮才给真实终局，
        // 不让循环带着关着的数据退出。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 12,
            sessionTimeout: 6
        )
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else {
                throw AppError.runtime(reason: "gone")
            }
            _ = await coordinator.requestToggleAndWait(desired: false)
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let begin = coordinator.begin()
        let offStep = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(offStep.finished)
        XCTAssertFalse(offStep.cellularEnabled, "先宣布关数据")
        // 确认关数据后管线挂住：本轮 Continue 轮询中跨过
        // 总时限，返回开数据恢复轮而非直接终局。
        let restore = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(restore.finished, "恢复轮未结束，循环先开数据")
        XCTAssertTrue(restore.cellularEnabled, "恢复轮要求打开蜂窝数据")
        XCTAssertEqual(restore.state, "dataOnRequested")
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "interrupted")
        XCTAssertEqual(terminal.failureCount, 1)
    }
}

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
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened[0].contains("TurnOnData"))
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

    func testShortcutTurnOffUnverifiedFailsAndKeepsMirror() async {
        // TurnOffData 打开成功但蜂窝接口仍在（快捷指令没真
        // 关）：关数据未验证返回 false，镜像保留使恢复照常
        // 发出 TurnOnData 并核实清镜像。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened,
            opener: { _ in true }
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertFalse(turnedOff, "蜂窝接口仍在不得报关成功")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff, "未验证关失败镜像必须保留")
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
        XCTAssertGreaterThan(probe.probeCount, 1, "核实应有界轮询多次探测")
    }

    func testWorkflowNoSessionSetsMirrorAndTurnOnReallyOpens() async {
        // 工作流无会话关数据未确认：置镜像，随后恢复真的
        // 发出 TurnOnData 转跳，不因镜像为假直接返回。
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
        XCTAssertEqual(opened.urls.count, 1)
        XCTAssertTrue(opened.urls[0].contains("TurnOnData"))
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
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

    func testWorkflowConfirmedButCellularStillPresentFails() async {
        // Continue 已确认关数据但蜂窝接口仍在：核实未通过
        // 返回 false，镜像保留。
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
        XCTAssertEqual(resultBox.value, false, "确认后蜂窝仍在不得报关成功")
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
        // 守卫解除后，遗留镜像的回前台恢复正常执行。
        configuration.cellularRefreshDataTurnedOff = true
        probe.presence = .present
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.urls.count, 3)
        XCTAssertTrue(opened.urls[2].contains("TurnOnData"))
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

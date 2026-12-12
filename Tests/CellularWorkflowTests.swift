// CellularWorkflowTests.swift — LiveStore Phase 5 Wave 2 测试
//
// 覆盖：数据开关管理器（跳转打开
// 单指令关 / 开蜂窝、持久化镜像、蜂窝必转跳（旧 Silent 键
// 残留 / override 已设也不直刷）、工作流超时
// 不回退打开 Shortcuts）。

import Foundation
import XCTest

@testable import LiveStore

extension String {
    /// 单指令跳转 URL 是否带关蜂窝文本参数（URL 百分号编码，
    /// 先解码再判）。
    var containsTurnOffCellularParameter: Bool {
        (removingPercentEncoding ?? self).contains("text=关蜂窝")
    }
    /// 单指令跳转 URL 是否带开蜂窝文本参数。
    var containsTurnOnCellularParameter: Bool {
        (removingPercentEncoding ?? self).contains("text=开蜂窝")
    }
}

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

    // MARK: 会话存档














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
            sessionFileURL: corruptURL,
            continuePollTimeout: 0.2, logger: logger)
        _ = corrupt.step(forContinuation: "whatever")
        XCTAssertTrue(
            recorder.messages.contains { $0.contains("存档读回失败") },
            "解码失败必须记 error 日志")

        let unwritable = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-dir-\(UUID().uuidString)")
            .appendingPathComponent("session.json")
        let failing = CellularWorkflowCoordinator(
            sessionFileURL: unwritable,
            continuePollTimeout: 0.2, logger: logger)
        _ = failing.beginCellular {
            PreparedRefreshBatch(apps: [])
        }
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
                probe.presence = url.absoluteString.containsTurnOffCellularParameter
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
        XCTAssertTrue(opened[0].containsTurnOffCellularParameter)
        XCTAssertTrue(opened[1].containsTurnOnCellularParameter)
    }

    func testCellularAlwaysJumpsDespiteLegacySilentKeyAndOverridePeer() async {
        // srv 2026-12-08 决定：蜂窝不做直刷。旧 Silent 键残留在
        // defaults 里、override 对端已设（端点配置保留），应用内
        // 蜂窝刷新仍必走 单指令关 / 开蜂窝 转跳。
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
                probe.presence = url.absoluteString.containsTurnOffCellularParameter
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
        XCTAssertTrue(opened[0].containsTurnOffCellularParameter)
        XCTAssertTrue(opened[1].containsTurnOnCellularParameter)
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
                probe.presence = url.absoluteString.containsTurnOffCellularParameter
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
        // 不转跳 单指令开蜂窝。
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
                probe.presence = url.absoluteString.containsTurnOffCellularParameter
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
        // 返回通过且不再打开 单指令关蜂窝。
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
        XCTAssertTrue(opened.urls[1].containsTurnOffCellularParameter)
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testShortcutTurnOffProbeMismatchStillConfirmed() async {
        // 单指令关蜂窝 打开成功但探针蜂窝接口仍在：确认以
        // 打开成功为准（对齐一体版 LC），探针不匹配只
        // 告警、返回 true 继续注入，真失败由回环探活 /
        // 注入如实报出；镜像保留使恢复照常发出
        // 单指令开蜂窝 并核实清镜像。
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
        XCTAssertTrue(opened.urls[1].containsTurnOnCellularParameter)
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testShortcutTurnOnUnverifiedKeepsMirror() async {
        // 单指令开蜂窝 打开成功但蜂窝接口仍未出现：不清镜像，
        // 挂回前台恢复（不误报已恢复）。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened,
            opener: { url in
                if url.absoluteString.containsTurnOffCellularParameter {
                    probe.presence = .absent
                }
                return true
            }
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertTrue(opened.urls[1].containsTurnOnCellularParameter)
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





    func testWorkflowToggleModeNeverJumpsOrFakesDataOff() async {
        // 快捷指令蜂窝会话进行中（workflowToggle）：开关
        // 由工头原生动作负责，应用内关数据防御性返回未
        // 确认——不转跳 单指令关蜂窝、不置镜像冒充已关，
        // 管线据此整批不注入（模式判定处已先拦截）。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = FakeToggleProbe()
        let opened = OpenedBox()
        let manager = makeToggleManager(
            configuration: configuration, probe: probe, opened: opened
        )
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .workflowToggle)
        XCTAssertFalse(turnedOff)
        XCTAssertTrue(opened.urls.isEmpty, "蜂窝会话路径不得转跳 单指令关蜂窝")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff,
                       "未真关数据不得置镜像")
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
        XCTAssertEqual(opened.urls.count, 1, "批次进行中恢复不得抢先转跳 单指令开蜂窝")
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
        XCTAssertEqual(opened.urls.count, 2, "前台恢复不得补转跳 单指令开蜂窝")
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
            CellularDataToggleManager.sanitizeShortcutName(" Turn\nOff ", fallback: "Fallback"),
            "TurnOff"
        )
        XCTAssertEqual(
            CellularDataToggleManager.sanitizeShortcutName("  ", fallback: "Fallback"),
            "Fallback"
        )
        let url = CellularDataToggleManager.shortcutURL(name: "My Shortcut", fallback: "Fallback")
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
                "\(method) 永不转跳 单指令关蜂窝")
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


    func testStepForContinuationReadsLiveSessionOnly() async {
        // App Intents 实体查询活查（fork 同款）：匹配标识
        // 读回活会话纸条，不匹配返回 nil 不冒充。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            continuePollTimeout: 5
        )
        let first = coordinator.beginCellular {
            PreparedRefreshBatch(apps: [])
        }
        let lookedUp = coordinator.step(
            forContinuation: first.continuation)
        XCTAssertEqual(lookedUp?.continuation, first.continuation)
        XCTAssertNil(coordinator.step(forContinuation: "stale-id"))
    }




}

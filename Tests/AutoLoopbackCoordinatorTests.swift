// AutoLoopbackCoordinatorTests.swift — 自动回环协调器测试
//
// 覆盖开前判断分支（蜂窝不跳、10.7 接口不接管、utun 真连
// 通不跳、都不行才提示）、确认后跳开回环 + 轮询确认、
// 只关自己开、轮询超时 / 打开失败不执行、下载推迟 arm /
// 挂点、自重装补关提示。接口快照 / 真连验证 / 打开指令 /
// 回前台等待全部注入替身，不碰真机网络与快捷指令。

import Foundation
import XCTest

@testable import LiveStore

/// 接口快照替身盒（opener 可翻转，模拟指令开回环后接口出现）。
private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshot: LoopbackInterfaceSnapshot
    init(_ snapshot: LoopbackInterfaceSnapshot) { _snapshot = snapshot }
    var snapshot: LoopbackInterfaceSnapshot {
        get { lock.withLock { _snapshot } }
        set { lock.withLock { _snapshot = newValue } }
    }
}

/// 打开指令替身盒：记录解码后 URL，可配置成败与打开副作用。
private final class OpenerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [String] = []
    var result = true
    var onOpen: (@Sendable (String) -> Void)?
    var urls: [String] { lock.withLock { _urls } }
    func open(_ url: URL) -> Bool {
        let decoded = url.absoluteString.removingPercentEncoding
            ?? url.absoluteString
        lock.withLock { _urls.append(decoded) }
        onOpen?(decoded)
        return result
    }
}

/// 事件顺序记录盒。
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var events: [String] { lock.withLock { _events } }
    func record(_ event: String) {
        lock.withLock { _events.append(event) }
    }
}

@MainActor
final class AutoLoopbackCoordinatorTests: XCTestCase {

    private static let noLoopback = LoopbackInterfaceSnapshot(
        interfaces: [.init(name: "en0", ipv4Address: "192.168.1.20")]
    )
    private static let loopbackOn = LoopbackInterfaceSnapshot(
        interfaces: [
            .init(name: "en0", ipv4Address: "192.168.1.20"),
            .init(name: "utun3", ipv4Address: "10.7.0.1"),
        ]
    )
    private static let tunnelOnly = LoopbackInterfaceSnapshot(
        interfaces: [
            .init(name: "en0", ipv4Address: "192.168.1.20"),
            .init(name: "utun3", ipv4Address: nil),
        ]
    )

    private func makeConfiguration() -> Configuration {
        let suiteName = "livestore-auto-loopback-coord-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            suite.removePersistentDomain(forName: suiteName)
        }
        return Configuration(standard: suite, appGroup: nil)
    }

    private func makeCoordinator(
        configuration: Configuration,
        snapshot: SnapshotBox,
        opener: OpenerBox,
        ready: Bool = false,
        openTimeout: TimeInterval = 1
    ) -> AutoLoopbackCoordinator {
        AutoLoopbackCoordinator(
            configuration: configuration,
            shortcutOpener: { url in opener.open(url) },
            interfaceSnapshotProvider: { snapshot.snapshot },
            loopbackReadyProbe: { _ in ready },
            openConfirmationTimeout: openTimeout,
            openConfirmationPollInterval: 0.01,
            foregroundReturnWaiterOverride: {}
        )
    }

    private func yellowInputs(
        _ kind: NetworkEnvironmentKind = .wifi
    ) -> AutoLoopbackInputs {
        AutoLoopbackInputs(
            verdict: .unhealthy,
            pairingFileLoaded: true,
            networkReachable: true,
            networkKind: kind
        )
    }

    // MARK: - 开前判断

    func testCellularRunsDirectlyWithoutJumpOrClose() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(.cellular),
            configuration: configuration
        ) { ran = true }
        XCTAssertTrue(ran)
        XCTAssertFalse(coordinator.pendingPrompt)
        XCTAssertTrue(opener.urls.isEmpty)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testLoopbackAddressInterfaceRunsDirectlyWithoutTakeover() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.loopbackOn)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        XCTAssertTrue(ran)
        XCTAssertFalse(coordinator.pendingPrompt)
        // 手动开的回环不接管：不开也不关。
        XCTAssertTrue(opener.urls.isEmpty)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testTunnelOnlyWithReadyProbeRunsDirectly() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.tunnelOnly)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener, ready: true
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        XCTAssertTrue(ran)
        XCTAssertFalse(coordinator.pendingPrompt)
        XCTAssertTrue(opener.urls.isEmpty)
    }

    func testTunnelOnlyWithFailedProbePrompts() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.tunnelOnly)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener, ready: false
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        XCTAssertFalse(ran)
        XCTAssertTrue(coordinator.pendingPrompt)
        coordinator.cancelPrompt()
        XCTAssertFalse(coordinator.pendingPrompt)
        XCTAssertFalse(ran)
        XCTAssertTrue(opener.urls.isEmpty)
    }

    func testNoInterfacePrompts() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(.unknown),
            configuration: configuration
        ) { ran = true }
        XCTAssertFalse(ran)
        XCTAssertTrue(coordinator.pendingPrompt)
        coordinator.cancelPrompt()
    }

    /// 真连验证单飞：并发开前判断共用一次探活。
    func testReadyProbeIsSingleFlight() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.tunnelOnly)
        let opener = OpenerBox()
        let probeCount = EventBox()
        let coordinator = AutoLoopbackCoordinator(
            configuration: configuration,
            shortcutOpener: { url in opener.open(url) },
            interfaceSnapshotProvider: { snapshot.snapshot },
            loopbackReadyProbe: { _ in
                probeCount.record("probe")
                try? await Task.sleep(nanoseconds: 100_000_000)
                return true
            },
            openConfirmationPollInterval: 0.01,
            foregroundReturnWaiterOverride: {}
        )
        let events = EventBox()
        async let first: Void = coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { events.record("first") }
        async let second: Void = coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { events.record("second") }
        _ = await (first, second)
        XCTAssertEqual(probeCount.events.count, 1)
        XCTAssertEqual(Set(events.events), ["first", "second"])
    }

    // MARK: - 确认后跳转与收尾

    func testConfirmOpensRunsActionThenClosesOwnLoopback() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        opener.onOpen = { decoded in
            if decoded.contains("开回环") {
                snapshot.snapshot = Self.loopbackOn
            }
        }
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        XCTAssertTrue(coordinator.pendingPrompt)
        await coordinator.confirmPrompt()
        XCTAssertTrue(ran)
        XCTAssertEqual(opener.urls.count, 2)
        XCTAssertTrue(opener.urls[0].contains("开回环"))
        XCTAssertTrue(opener.urls[0].contains("蜂窝回环控制"))
        XCTAssertTrue(opener.urls[1].contains("关回环"))
        // 收尾关打开成功后持久化标记清掉。
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
        XCTAssertFalse(coordinator.showOpenFailedAlert)
    }

    func testConfirmFinishOpensProxyWhenSelected() async {
        // 收尾选「关闭回环并打开代理」：自己开的回环收尾发
        // 「关回环开代理」文本参数，标记清掉。
        let configuration = makeConfiguration()
        configuration.autoLoopbackFinishAction =
            AutoLoopbackFinishAction.closeLoopbackAndOpenProxy.rawValue
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        opener.onOpen = { decoded in
            if decoded.contains("开回环") {
                snapshot.snapshot = Self.loopbackOn
            }
        }
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertTrue(ran)
        XCTAssertEqual(opener.urls.count, 2)
        XCTAssertTrue(opener.urls[1].contains("关回环开代理"))
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testManualLoopbackNotClosedEvenWithProxyFinish() async {
        // 手动开的回环不接管：收尾选打开代理也不发收尾。
        let configuration = makeConfiguration()
        configuration.autoLoopbackFinishAction =
            AutoLoopbackFinishAction.closeLoopbackAndOpenProxy.rawValue
        let snapshot = SnapshotBox(Self.loopbackOn)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        XCTAssertTrue(ran)
        XCTAssertTrue(opener.urls.isEmpty)
    }

    func testPollTimeoutDoesNotRunAction() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        // 打开成功但接口始终不出现：轮询超时诚实报错。
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener, openTimeout: 0.2
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertFalse(ran)
        XCTAssertTrue(coordinator.showOpenFailedAlert)
        XCTAssertEqual(opener.urls.count, 1)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testOpenFailureDoesNotRunAction() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        opener.result = false
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertFalse(ran)
        XCTAssertTrue(coordinator.showOpenFailedAlert)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testEmptyShortcutNameAlertsWithoutRunning() async {
        let configuration = makeConfiguration()
        configuration.loopbackControlShortcutName = "  "
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertFalse(ran)
        XCTAssertTrue(coordinator.showNameEmptyAlert)
        XCTAssertTrue(opener.urls.isEmpty)
    }

    /// utun 出现且真连通也算轮询确认成功。
    func testPollConfirmsViaTunnelAndReadyProbe() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        opener.onOpen = { decoded in
            if decoded.contains("开回环") {
                snapshot.snapshot = Self.tunnelOnly
            }
        }
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener, ready: true
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertTrue(ran)
        XCTAssertEqual(opener.urls.count, 2)
    }

    // MARK: - 下载推迟 arm / 挂点

    func testDeferredOpenArmsUntilDeviceInstallHook() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let events = EventBox()
        opener.onOpen = { decoded in
            if decoded.contains("开回环") {
                events.record("openJump")
                snapshot.snapshot = Self.loopbackOn
            }
            if decoded.contains("关回环") {
                events.record("closeJump")
            }
        }
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration,
            deferOpenUntilDeviceInstall: true
        ) {
            events.record("download")
            // 模拟安装管线设备请求前挂点。
            try? await coordinator
                .openLoopbackBeforeSideloadDeviceInstall()
            events.record("deviceInstall")
        }
        XCTAssertTrue(coordinator.pendingPrompt)
        XCTAssertTrue(events.events.isEmpty)
        await coordinator.confirmPrompt()
        XCTAssertEqual(
            events.events,
            ["download", "openJump", "deviceInstall", "closeJump"]
        )
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testDeferredHookNeverCalledDoesNotJumpOrClose() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        var ran = false
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration,
            deferOpenUntilDeviceInstall: true
        ) { ran = true }
        await coordinator.confirmPrompt()
        XCTAssertTrue(ran)
        XCTAssertTrue(opener.urls.isEmpty)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
        XCTAssertFalse(coordinator.showOpenFailedAlert)
    }

    func testDeferredHookFailureThrowsAndSkipsDeviceInstall() async {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let events = EventBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener, openTimeout: 0.2
        )
        await coordinator.performWithLoopbackIfNeeded(
            enabled: true, inputs: yellowInputs(),
            configuration: configuration,
            deferOpenUntilDeviceInstall: true
        ) {
            events.record("download")
            do {
                try await coordinator
                    .openLoopbackBeforeSideloadDeviceInstall()
                events.record("deviceInstall")
            } catch {
                events.record("hookFailed")
            }
        }
        await coordinator.confirmPrompt()
        XCTAssertEqual(events.events, ["download", "hookFailed"])
        XCTAssertTrue(coordinator.showOpenFailedAlert)
        // 只跳了开回环，未确认开启不做收尾关。
        XCTAssertEqual(opener.urls.count, 1)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    /// 未 arm 时挂点无操作（非推迟入口的设备请求不受影响）。
    func testHookWithoutArmIsNoOp() async throws {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        try await coordinator.openLoopbackBeforeSideloadDeviceInstall()
        XCTAssertTrue(opener.urls.isEmpty)
    }

    // MARK: - 自重装补关

    func testLeftoverPromptCancelKeepsMarkerOncePerProcess() async {
        let configuration = makeConfiguration()
        configuration.autoLoopbackOpenedByApp = true
        let snapshot = SnapshotBox(Self.loopbackOn)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        coordinator.checkLeftoverLoopbackOnForeground()
        XCTAssertTrue(coordinator.showLeftoverClosePrompt)
        coordinator.cancelLeftoverClose()
        XCTAssertFalse(coordinator.showLeftoverClosePrompt)
        XCTAssertTrue(configuration.autoLoopbackOpenedByApp)
        // 同进程不反复弹。
        coordinator.checkLeftoverLoopbackOnForeground()
        XCTAssertFalse(coordinator.showLeftoverClosePrompt)
        XCTAssertTrue(opener.urls.isEmpty)

        // 新进程（新协调器实例）再提示，确认补关清标记。
        let nextProcess = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        nextProcess.checkLeftoverLoopbackOnForeground()
        XCTAssertTrue(nextProcess.showLeftoverClosePrompt)
        await nextProcess.confirmLeftoverClose()
        XCTAssertEqual(opener.urls.count, 1)
        XCTAssertTrue(opener.urls[0].contains("关回环"))
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
    }

    func testLeftoverMarkerClearedWhenInterfaceGone() {
        let configuration = makeConfiguration()
        configuration.autoLoopbackOpenedByApp = true
        let snapshot = SnapshotBox(Self.noLoopback)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        coordinator.checkLeftoverLoopbackOnForeground()
        XCTAssertFalse(coordinator.showLeftoverClosePrompt)
        XCTAssertFalse(configuration.autoLoopbackOpenedByApp)
        XCTAssertTrue(opener.urls.isEmpty)
    }

    func testNoLeftoverPromptWithoutMarker() {
        let configuration = makeConfiguration()
        let snapshot = SnapshotBox(Self.loopbackOn)
        let opener = OpenerBox()
        let coordinator = makeCoordinator(
            configuration: configuration, snapshot: snapshot,
            opener: opener
        )
        coordinator.checkLeftoverLoopbackOnForeground()
        XCTAssertFalse(coordinator.showLeftoverClosePrompt)
    }
}

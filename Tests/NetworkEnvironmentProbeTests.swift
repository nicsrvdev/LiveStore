// NetworkEnvironmentProbeTests.swift — 网络环境共享探测测试
//
// 覆盖：接口集合纯判定（Wi-Fi+utun 隧道不遮蔽、Wi-Fi+蜂窝
// 待命、仅蜂窝、无接口、仅隧道、超时降级）、模式判定 unknown
// 语义（不转跳不直刷、工作流优先于 unknown）、数据开关管理
// 器经注入探测得出环境且 unknown 时不打开任何快捷指令。
// NWPath 不可构造，判定经接口类型集合纯函数测；生产探测的
// 首个 path 更新等待与 verifyToggle 同写法，真机验收。

import Foundation
import XCTest

@testable import LiveStore

private struct FakeNetworkProbe: NetworkEnvironmentProbing {
    var result: NetworkEnvironmentProbeResult
    func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult {
        result
    }
}

private final class FakeLoopbackProvider3: LoopbackProvider, @unchecked Sendable {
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
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {
        loopbackEndpoint = endpoint
    }
}

final class NetworkEnvironmentProbeTests: XCTestCase {

    // MARK: 接口集合纯判定

    func testWiFiWithTunnelInterfaceIsWiFi() {
        // VPN 的 utun 遮蔽 usesInterfaceType(.wifi)，
        // 但 availableInterfaces 里 wifi 接口仍在列。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wifi, .other],
            interfaceNames: ["en0", "utun3"]
        )
        XCTAssertEqual(result.kind, .wifi)
        XCTAssertFalse(result.timedOut)
    }

    func testWiFiWithCellularStandbyIsWiFi() {
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wifi, .cellular, .other]
        )
        XCTAssertEqual(result.kind, .wifi)
    }

    func testCellularOnlyIsCellular() {
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.cellular, .other],
            interfaceNames: ["pdp_ip0", "utun3"]
        )
        XCTAssertEqual(result.kind, .cellular)
    }

    func testNoInterfacesIsUnknownNotCellular() {
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: []
        )
        XCTAssertEqual(result.kind, .unknown)
        XCTAssertFalse(result.timedOut)
    }

    func testTunnelOnlyIsUnknown() {
        // 仅 utun 只证明有隧道，不证明底层 Wi-Fi / 蜂窝。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.other],
            interfaceNames: ["utun3"]
        )
        XCTAssertEqual(result.kind, .unknown)
    }

    func testWiredOnlyIsUnknownNotWiFi() {
        // 有线不冒充 Wi-Fi 扩大直刷范围，诚实降级。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wiredEthernet]
        )
        XCTAssertEqual(result.kind, .unknown)
    }

    func testTimeoutIsUnknown() {
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: nil
        )
        XCTAssertEqual(result.kind, .unknown)
        XCTAssertTrue(result.timedOut)
        XCTAssertNil(result.interfaceKinds)
    }

    func testWiFiInterfaceButPathUsesCellularIsCellular() {
        // Wi-Fi 接口在列但路径实际走蜂窝（Wi-Fi 已连无网 /
        // 未关联）：对齐 fork isWifiSatisfied 判据判蜂窝，
        // 不误走 Wi-Fi 直刷（蜂窝快捷指令空转判别）。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wifi, .cellular, .other],
            interfaceNames: ["en0", "pdp_ip0", "utun3"],
            pathStatus: "satisfied",
            usesInterfaceKinds: [.cellular, .other]
        )
        XCTAssertEqual(result.kind, .cellular)
    }

    func testUnsatisfiedPathIsUnknownEvenWithInterfaces() {
        // 数据已关 / 无网络：接口在列不证明路径可用。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.cellular],
            pathStatus: "unsatisfied",
            usesInterfaceKinds: []
        )
        XCTAssertEqual(result.kind, .unknown)
        let wifiDead = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wifi],
            pathStatus: "unsatisfied",
            usesInterfaceKinds: []
        )
        XCTAssertEqual(wifiDead.kind, .unknown)
    }

    func testSatisfiedTunnelOverWiFiStillWiFi() {
        // VPN 隧道遮蔽 usesInterfaceType(.wifi) 且路径不用
        // 蜂窝：接口在列兜底仍判 Wi-Fi，不误开关数据。
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.wifi, .other],
            pathStatus: "satisfied",
            usesInterfaceKinds: [.other]
        )
        XCTAssertEqual(result.kind, .wifi)
    }

    func testSatisfiedTunnelOverCellularIsCellular() {
        let result = NetworkEnvironmentProbeResult.classify(
            interfaceKinds: [.cellular, .other],
            pathStatus: "satisfied",
            usesInterfaceKinds: [.other]
        )
        XCTAssertEqual(result.kind, .cellular)
    }

    // MARK: 模式判定 unknown 语义

    func testUnknownDecidesUnknownNetwork() {
        XCTAssertEqual(
            RefreshModeDecision.decide(
                RefreshEnvironment(networkKind: .unknown)
            ),
            .unknownNetwork
        )
        XCTAssertFalse(RefreshMode.unknownNetwork.requiresDataToggle)
        // 不可知不冒充蜂窝写刷新历史。
        XCTAssertEqual(
            RefreshMode.unknownNetwork.historyMethod(
                callerMethod: .inAppManual
            ),
            .inAppManual
        )
        XCTAssertEqual(
            RefreshMode.unknownNetwork.historyMethod(
                callerMethod: .background
            ),
            .background
        )
    }

    func testWorkflowSessionWinsOverUnknown() {
        // 四步关数据期间可能无任何接口（unknown 是预期状态），
        // 不能误杀锁屏续签。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                networkKind: .unknown,
                hasActiveWorkflowSession: true
            )),
            .workflowToggle
        )
    }

    func testKnownKindsDecideAsBefore() {
        XCTAssertEqual(
            RefreshModeDecision.decide(
                RefreshEnvironment(networkKind: .wifi)
            ),
            .directWiFi
        )
        XCTAssertEqual(
            RefreshModeDecision.decide(
                RefreshEnvironment(networkKind: .cellular)
            ),
            .shortcutJumps
        )
    }

    // MARK: 管理器经共享探测得环境

    private func makeManager(
        probeResult: NetworkEnvironmentProbeResult,
        opened: @escaping @Sendable (URL) -> Void = { _ in }
    ) -> (CellularDataToggleManager, Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let configuration = Configuration(standard: suite, appGroup: suite)
        let manager = CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider3(),
            coordinator: CellularWorkflowCoordinator(
                sessionFileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "workflow-tests-\(UUID().uuidString).json"
                    )
            ),
            networkProbe: FakeNetworkProbe(result: probeResult),
            shortcutOpener: { url in
                opened(url)
                return true
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0
        )
        return (manager, configuration, suiteName)
    }

    func testManagerEnvironmentUsesProbeConclusion() async {
        let cases: [(NetworkEnvironmentKind, RefreshMode)] = [
            (.wifi, .directWiFi),
            (.cellular, .shortcutJumps),
            (.unknown, .unknownNetwork),
        ]
        for (kind, mode) in cases {
            let (manager, _, suiteName) = makeManager(
                probeResult: NetworkEnvironmentProbeResult(kind: kind)
            )
            defer {
                UserDefaults(suiteName: suiteName)?
                    .removePersistentDomain(forName: suiteName)
            }
            let environment = await manager.environment()
            XCTAssertEqual(environment.networkKind, kind)
            XCTAssertEqual(RefreshModeDecision.decide(environment), mode)
        }
    }

    func testUnknownModeOpensNoShortcut() async {
        let lock = NSLock()
        var openedCount = 0
        let (manager, configuration, suiteName) = makeManager(
            probeResult: NetworkEnvironmentProbeResult(
                kind: .unknown, timedOut: true
            ),
            opened: { _ in lock.withLock { openedCount += 1 } }
        )
        defer {
            UserDefaults(suiteName: suiteName)?
                .removePersistentDomain(forName: suiteName)
        }
        let turnedOff = await manager.turnOffDataIfNeeded(
            mode: .unknownNetwork
        )
        XCTAssertFalse(turnedOff)
        XCTAssertEqual(lock.withLock { openedCount }, 0)
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }
}

// NetworkTests.swift — LiveStore Phase 4 网络实现测试
//
// 覆盖 `MinimuxerLoopbackProvider`（适配层）与 `MinimuxerLoopbackProviderManager`。
// 全部在模拟器上可跑：探针用本机 TCP 监听/关闭端口与不可达地址；
// 设备命令在模拟器上预期抛 `NetworkError.notConnected`（无设备，不伪造成功）。
//
// 注意：闭合端口探针预期 ready——fork 的探针规则是 RST 也算通（路径通，
// 只是该端口无人监听），与 `EMProxyImpl.isProbeSuccessful` 一致；
// 不可用已关闭的本机端口当“不可达”用例。

import Network
import XCTest

@testable import LiveStore

final class NetworkTests: XCTestCase {

    // MARK: - 辅助

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return (Configuration(standard: .standard, appGroup: .standard), suiteName)
        }
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    private func makeProvider() -> (MinimuxerLoopbackProvider, Configuration, String) {
        let (config, suiteName) = makeConfiguration()
        return (MinimuxerLoopbackProvider(configuration: config), config, suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    /// 启动一个本机 TCP 监听，返回监听到的端口；用完后调用返回的取消闭包。
    private func startLocalListener() async throws -> (port: Int, cancel: () -> Void) {
        let listener = try NWListener(using: .tcp, on: NWEndpoint.hostPort(host: "127.0.0.1", port: 0))
        listener.start(queue: .global())
        for _ in 0..<100 {
            if listener.state == .ready, let port = listener.port {
                return (Int(port.rawValue), { listener.cancel() })
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        listener.cancel()
        throw AppError.network(reason: "测试监听未就绪")
    }

    // MARK: - 端点推导

    func testDefaultEndpointComesFromConfiguration() {
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        XCTAssertEqual(provider.loopbackEndpoint.host, "10.7.0.1")
        XCTAssertEqual(provider.loopbackEndpoint.port, 49152)
    }

    func testOverridePeerIPBecomesEndpoint() {
        let (config, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        config.tunnelOverridePeerIp = "10.7.0.2"
        let provider = MinimuxerLoopbackProvider(configuration: config)
        XCTAssertEqual(provider.loopbackEndpoint.host, "10.7.0.2")
        XCTAssertEqual(provider.overridePeerIP, "10.7.0.2")

        provider.overridePeerIP = nil
        XCTAssertNil(provider.overridePeerIP)
        XCTAssertEqual(config.tunnelOverridePeerIp, "")
    }

    func testUpdateEndpointPersistsHost() async throws {
        let (provider, config, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "10.7.0.9", port: 49152))
        XCTAssertEqual(provider.loopbackEndpoint.host, "10.7.0.9")
        XCTAssertEqual(config.remoteServerIp, "10.7.0.9")
    }

    func testUpdateEndpointRejectsInvalidInput() async throws {
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        let invalid: [LoopbackEndpoint] = [
            LoopbackEndpoint(host: "", port: 49152),
            LoopbackEndpoint(host: "256.1.1.1", port: 49152),
            LoopbackEndpoint(host: "bad host", port: 49152),
            LoopbackEndpoint(host: "10.0.0.1", port: 0),
            LoopbackEndpoint(host: "10.0.0.1", port: 70000),
        ]
        for endpoint in invalid {
            do {
                try await provider.updateEndpoint(endpoint)
                XCTFail("预期拒绝非法端点 \(endpoint)")
            } catch {
                XCTAssertTrue(error is AppError, "非法端点应抛 AppError.validation")
            }
        }
        // 非法更新不改动原端点。
        XCTAssertEqual(provider.loopbackEndpoint.host, "10.7.0.1")
        XCTAssertEqual(provider.loopbackEndpoint.port, 49152)
    }

    /// P2-4 回归：WireGuard 键只是可选后端描述，不参与回环端点推导。
    func testWireGuardKeysDoNotAffectEndpoint() {
        let (config, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        config.wireGuardServerHost = "203.0.113.1"
        config.wireGuardServerPort = 51821
        config.enableEMPforWireguard = true
        config.useLocalVPN = false
        let provider = MinimuxerLoopbackProvider(configuration: config)
        XCTAssertEqual(provider.loopbackEndpoint.host, "10.7.0.1")
        XCTAssertEqual(provider.loopbackEndpoint.port, 49152)
    }

    // MARK: - 回环探针（模拟器：纯 TCP 探针）

    func testLoopbackReadyAgainstLocalListener() async throws {
        let (port, cancel) = try await startLocalListener()
        defer { cancel() }
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "127.0.0.1", port: port))
        let ready = await provider.isLoopbackReady(timeout: 2.0)
        XCTAssertTrue(ready)
    }

    func testLoopbackReadyAgainstClosedPortReportsRefusedAsReady() async throws {
        // 先占一个端口再释放：该端口随后关闭，探针收到 RST——按 fork 规则算通。
        let (port, cancel) = try await startLocalListener()
        cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "127.0.0.1", port: port))
        let ready = await provider.isLoopbackReady(timeout: 2.0)
        XCTAssertTrue(ready)
    }

    func testLoopbackReadyAgainstUnreachableEndpointReturnsFalse() async throws {
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "10.255.255.1", port: 49152))
        let ready = await provider.isLoopbackReady(timeout: 0.3)
        XCTAssertFalse(ready)
    }

    // MARK: - 模拟器上的设备命令与连接

    func testExecuteOnSimulatorThrowsNotConnected() async throws {
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        do {
            _ = try await provider.execute(request: DeviceRequest(command: "fetchUDID"))
            XCTFail("模拟器上无设备，应抛 notConnected")
        } catch {
            XCTAssertEqual(error as? NetworkError, .notConnected)
        }
    }

    func testConnectDisconnectSmoke() async throws {
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.connect()
        // 已连接但探针不通（默认端点 10.7.0.1 在模拟器上不可达）→ 不可达，
        // 不是未连接。
        let afterConnect = await provider.healthCheck()
        XCTAssertEqual(afterConnect, .unreachable)
        try await provider.disconnect()
        let afterDisconnect = await provider.healthCheck()
        XCTAssertEqual(afterDisconnect, .disconnected)
    }
}

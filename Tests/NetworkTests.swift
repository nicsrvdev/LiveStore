// NetworkTests.swift — LiveStore Phase 4 网络实现测试
//
// 覆盖 `MinimuxerLoopbackProvider`（适配层）与 `MinimuxerLoopbackProviderManager`。
// 全部在模拟器上可跑：探针用本机 TCP 监听/关闭端口与不可达地址；
// 设备命令在模拟器上预期抛 `NetworkError.notConnected`（无设备，不伪造成功）。
//
// 注意：闭合端口探针预期 refused 且不就绪——2026-12-08 蜂窝冷启动
// 专项修正后不照搬 fork 的 RST 算通规则；只有真连上算就绪。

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
        let listener = try NWListener(using: .tcp, on: 0)
        // NWListener 必须在 start 前设置 newConnectionHandler，否则进不了 ready
        //（run 48022422229 三个监听测试因此等满 2 秒抛错）。
        listener.newConnectionHandler = { connection in
            connection.cancel()
        }
        listener.start(queue: .global())
        for _ in 0..<100 {
            if listener.state == .ready, let port = listener.port {
                return (Int(port.rawValue), { listener.cancel() })
            }
            if case .failed(let error) = listener.state {
                listener.cancel()
                throw AppError.network(reason: "测试监听失败：\(error)")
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

    func testLoopbackReadyAgainstClosedPortReportsRefusedAsNotReady() async throws {
        // 先占一个端口再释放：该端口随后关闭，探针收到 RST——路径通
        // 但无人监听，冷启动专项修正后不算就绪，三态为 refused。
        let (port, cancel) = try await startLocalListener()
        cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let (provider, _, suiteName) = makeProvider()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "127.0.0.1", port: port))
        let result = await provider.probeLoopback(timeout: 2.0)
        // 模拟器上 NWConnection 对关闭端口可能报 refused 也可能
        // waiting 到超时判 unreachable（CI 实挂）；语义断言是
        // 「不是 reachable、不算就绪」，不断言具体失败态。
        XCTAssertNotEqual(result, .reachable)
        let ready = await provider.isLoopbackReady(timeout: 2.0)
        XCTAssertFalse(ready)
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

// MARK: - 回环 Provider 管理器

final class LoopbackProviderManagerTests: XCTestCase {

    private func makeManager() -> (
        MinimuxerLoopbackProviderManager, MinimuxerLoopbackProvider, InMemoryTaskManager, String
    ) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            let config = Configuration(standard: .standard, appGroup: .standard)
            let provider = MinimuxerLoopbackProvider(configuration: config)
            let taskManager = InMemoryTaskManager()
            return (MinimuxerLoopbackProviderManager(provider: provider, taskManager: taskManager), provider, taskManager, suiteName)
        }
        let config = Configuration(standard: suite, appGroup: suite)
        let provider = MinimuxerLoopbackProvider(configuration: config)
        let taskManager = InMemoryTaskManager()
        return (MinimuxerLoopbackProviderManager(provider: provider, taskManager: taskManager), provider, taskManager, suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    /// 管理器构造时即注册回环描述符并生效（DI 容器的同步组装不需要
    /// 再调一次异步注册）。
    func testManagerIsBornWithLoopbackRegistered() async throws {
        let (manager, provider, _, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        XCTAssertEqual(manager.availableProviders.count, 1)
        XCTAssertEqual(manager.availableProviders.first?.identifier, "loopback")
        let current = manager.currentProvider
        XCTAssertNotNil(current)
        XCTAssertEqual(current?.identifier, provider.identifier)
    }

    func testRegisterDuplicateThrows() async throws {
        let (manager, _, _, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        let descriptor = LoopbackProviderDescriptor(identifier: "loopback", displayName: "回环")
        do {
            try await manager.registerProvider(descriptor)
            XCTFail("重复注册应抛错")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        XCTAssertEqual(manager.availableProviders.count, 1)
    }

    func testRegisterNonLoopbackThrows() async throws {
        let (manager, _, _, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        do {
            try await manager.registerProvider(
                LoopbackProviderDescriptor(identifier: "other-tool", displayName: "其它"))
            XCTFail("非回环标识应抛错")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        // 非法注册不影响已生效的回环 Provider。
        XCTAssertEqual(manager.currentProvider?.identifier, "loopback")
    }

    func testSwitchToLoopbackIsNoopSuccess() async throws {
        let (manager, _, _, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        try await manager.switchProvider(to: "loopback")
        XCTAssertNotNil(manager.currentProvider)
    }

    func testSwitchToUnknownThrowsAndKeepsCurrent() async throws {
        let (manager, _, _, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        do {
            try await manager.switchProvider(to: "unknown-tool")
            XCTFail("切到未知标识应抛错")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        XCTAssertEqual(manager.currentProvider?.identifier, "loopback")
    }

    func testHasRunningTasksTracksLifecycle() async throws {
        let (manager, _, taskManager, suiteName) = makeManager()
        defer { cleanup(suiteName) }
        let empty = await manager.hasRunningTasks()
        XCTAssertFalse(empty)
        let task = await taskManager.submit(type: .refresh)
        let pending = await manager.hasRunningTasks()
        XCTAssertTrue(pending)
        await taskManager.setStatus(id: task.id, status: .running)
        let running = await manager.hasRunningTasks()
        XCTAssertTrue(running)
        await taskManager.setStatus(id: task.id, status: .waiting)
        let waiting = await manager.hasRunningTasks()
        XCTAssertTrue(waiting)
        await taskManager.setStatus(id: task.id, status: .completed)
        let done = await manager.hasRunningTasks()
        XCTAssertFalse(done)
    }
}

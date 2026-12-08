// ProbeRecoveryTests.swift — 蜂窝冷启动探活语义修正专项测试
//
// 覆盖三条路径（探针/发现/安装均为注入接缝，不真联网、不连设备）：
// - 被拒绝 ≠ 就绪：注入门不放行，发现不到诚实报守护进程未监听；
// - 被拒绝触发一次重新发现，发现到新端口后继续；
// - 安装连接类失败先走重新发现 + 等待重试，不盲重试死端口，
//   门仍被拒绝时报未监听而非误导性 ProfileInstall 错误。
// 健康检查 ping 项 refused 不算通一并钉死。

import XCTest

@testable import LiveStore

/// 脚本化探针/发现/安装替身状态（锁保护，闭包并发安全）。
private final class ProbeScript: @unchecked Sendable {
    private let lock = NSLock()
    /// 探针按端点端口判定：端口等于此值才 reachable，否则 refused。
    /// nil 表示一律按 `fixedResult`。
    var reachablePort: Int?
    var fixedResult: LoopbackProbeResult = .refused
    var discoveredPort: UInt16?
    /// 发现闭包的真实等待（并发合并测试用它保证重叠）。
    var discoveryDelayNanoseconds: UInt64 = 0
    /// 安装错误队列：依次抛出，耗尽后成功。
    var installErrors: [Error] = []

    private(set) var probeCount = 0
    private(set) var discoveryCount = 0
    private(set) var appliedPorts: [UInt16] = []
    private(set) var installCount = 0

    func probe(endpoint: LoopbackEndpoint) -> LoopbackProbeResult {
        lock.withLock {
            probeCount += 1
            if let reachablePort {
                return endpoint.port == reachablePort ? .reachable : .refused
            }
            return fixedResult
        }
    }

    func discover() async -> UInt16? {
        let (port, delay): (UInt16?, UInt64) = lock.withLock {
            discoveryCount += 1
            return (discoveredPort, discoveryDelayNanoseconds)
        }
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        return port
    }

    func apply(port: UInt16) {
        lock.withLock { appliedPorts.append(port) }
    }

    func install() throws {
        let error: Error? = lock.withLock {
            installCount += 1
            return installErrors.isEmpty ? nil : installErrors.removeFirst()
        }
        if let error { throw error }
    }
}

final class ProbeRecoveryTests: XCTestCase {

    private func makeProvider(
        script: ProbeScript
    ) -> (MinimuxerLoopbackProvider, Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName) ?? .standard
        let config = Configuration(standard: suite, appGroup: suite)
        let core = MinimuxerLoopbackProvider.CoreOperations(
            start: { _, _, _ in },
            stop: {},
            reinitializePairingData: { _ in },
            fetchUDID: { "test-udid" },
            isPairingFileLoaded: { false },
            installProfile: { _ in try script.install() }
        )
        let probeOps = MinimuxerLoopbackProvider.ProbeOperations(
            probe: { endpoint, _ in script.probe(endpoint: endpoint) },
            discoverDaemonPort: { _ in await script.discover() },
            refreshEndpoint: {},
            applyDaemonPort: { port in script.apply(port: port) },
            sleep: { _ in }
        )
        let provider = MinimuxerLoopbackProvider(
            configuration: config, core: core, probeOps: probeOps)
        return (provider, config, suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    // MARK: - 被拒绝 ≠ 就绪 / 发现不到诚实报错

    func testRefusedIsNotReady() async {
        let script = ProbeScript()
        script.fixedResult = .refused
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        let result = await provider.probeLoopback(timeout: 1.0)
        XCTAssertEqual(result, .refused)
        XCTAssertFalse(result.isReady)
        let ready = await provider.isLoopbackReady(timeout: 1.0)
        XCTAssertFalse(ready)
    }

    func testGateThrowsDaemonNotListeningWhenDiscoveryFindsNothing() async {
        let script = ProbeScript()
        script.fixedResult = .refused
        script.discoveredPort = nil
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        do {
            try await provider.ensureLoopbackReadyForInstall()
            XCTFail("被拒绝且发现不到时注入门不得放行")
        } catch {
            XCTAssertEqual(error as? NetworkError, .daemonNotListening)
            // 文案含可操作提示（en/zh 均含 Wi-Fi）。
            XCTAssertTrue(error.localizedDescription.contains("Wi-Fi"))
        }
        // 重新发现只触发一次，不循环。
        XCTAssertEqual(script.discoveryCount, 1)
    }

    func testGateThrowsLoopbackUnreachableWhenUnreachable() async {
        let script = ProbeScript()
        script.fixedResult = .unreachable
        script.discoveredPort = nil
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        do {
            try await provider.ensureLoopbackReadyForInstall()
            XCTFail("不可达时注入门不得放行")
        } catch {
            XCTAssertEqual(error as? NetworkError, .loopbackUnreachable)
        }
        XCTAssertEqual(script.discoveryCount, 1)
    }

    // MARK: - 被拒绝触发重新发现，发现后继续

    func testGateRediscoversPortAndContinues() async throws {
        let script = ProbeScript()
        // 旧端口被拒绝；发现到 62001 后该端口真连上。
        script.reachablePort = 62001
        script.discoveredPort = 62001
        let (provider, config, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        try await provider.ensureLoopbackReadyForInstall()
        XCTAssertEqual(script.discoveryCount, 1)
        XCTAssertEqual(script.appliedPorts, [62001])
        XCTAssertEqual(config.lastDiscoveredRemotePairingPort, 62001)
        XCTAssertEqual(provider.loopbackEndpoint.port, 62001)
    }

    func testGatePassesImmediatelyWhenReachableWithoutDiscovery() async throws {
        let script = ProbeScript()
        script.fixedResult = .reachable
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        try await provider.ensureLoopbackReadyForInstall()
        XCTAssertEqual(script.discoveryCount, 0)
    }

    func testConcurrentGateCallsCoalesceIntoOneDiscovery() async {
        let script = ProbeScript()
        script.fixedResult = .refused
        script.discoveredPort = nil
        script.discoveryDelayNanoseconds = 300_000_000
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        let errors = await withTaskGroup(of: NetworkError?.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    do {
                        try await provider.ensureLoopbackReadyForInstall()
                        return nil
                    } catch {
                        return error as? NetworkError
                    }
                }
            }
            var collected: [NetworkError?] = []
            for await error in group {
                collected.append(error)
            }
            return collected
        }
        XCTAssertEqual(errors, [.daemonNotListening, .daemonNotListening, .daemonNotListening])
        XCTAssertEqual(script.discoveryCount, 1)
    }

    // MARK: - 安装连接类失败纠错

    func testInstallConnectionFailureRediscoversAndRetriesOnce() async throws {
        let script = ProbeScript()
        script.reachablePort = 62001
        script.discoveredPort = 62001
        script.installErrors = [
            MinimuxerError.profileInstall("InternalError: connect: device socket io failed")
        ]
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        try await provider.installProvisioningProfileWithRecovery(profileData: Data([0x01]))
        XCTAssertEqual(script.installCount, 2)
        XCTAssertEqual(script.discoveryCount, 1)
    }

    func testInstallConnectionFailureReportsDaemonNotListeningNotProfileInstall() async {
        let script = ProbeScript()
        script.fixedResult = .refused
        script.discoveredPort = nil
        script.installErrors = [
            MinimuxerError.profileInstall("InternalError: connect: device socket io failed")
        ]
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        do {
            try await provider.installProvisioningProfileWithRecovery(profileData: Data([0x01]))
            XCTFail("守护未监听时安装不得报成功")
        } catch {
            // 诚实报错：未监听，而非误导性 ProfileInstall。
            XCTAssertEqual(error as? NetworkError, .daemonNotListening)
        }
        // 不盲重试死端口：只真连了一次。
        XCTAssertEqual(script.installCount, 1)
    }

    func testInstallNonConnectionFailureThrowsImmediately() async {
        let script = ProbeScript()
        script.installErrors = [
            MinimuxerError.invalidPairing(protocol: .rppairing, reason: "bad pairing")
        ]
        let (provider, _, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        do {
            try await provider.installProvisioningProfileWithRecovery(profileData: Data([0x01]))
            XCTFail("配对错误应立即抛错")
        } catch {
            XCTAssertEqual(
                error as? MinimuxerError,
                .invalidPairing(protocol: .rppairing, reason: "bad pairing"))
        }
        XCTAssertEqual(script.installCount, 1)
        XCTAssertEqual(script.discoveryCount, 0)
    }

    func testConnectionClassClassification() {
        XCTAssertTrue(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.noDevice("x")))
        XCTAssertTrue(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.notReachable("x")))
        XCTAssertTrue(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.muxerNotListening("x")))
        XCTAssertTrue(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.profileInstall("connect: device socket io failed")))
        XCTAssertFalse(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.profileInstall("profile rejected")))
        XCTAssertFalse(MinimuxerLoopbackProvider.isConnectionClassInstallError(
            MinimuxerError.invalidVPN("early eof")))
    }

    // MARK: - 健康检查 ping

    func testHealthPingRefusedDoesNotPass() async throws {
        let script = ProbeScript()
        let (provider, config, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        let service = MinimuxerHealthCheckService(
            provider: provider, configuration: config,
            probe: { _ in .refused })
        let item = try await service.checkItem(.ping)
        XCTAssertFalse(item.isPassing)
        XCTAssertTrue(item.detail?.contains(provider.loopbackEndpoint.host) == true)
    }

    func testHealthPingReachablePassesAndUnreachableFails() async throws {
        let script = ProbeScript()
        let (provider, config, suiteName) = makeProvider(script: script)
        defer { cleanup(suiteName) }
        let reachableService = MinimuxerHealthCheckService(
            provider: provider, configuration: config,
            probe: { _ in .reachable })
        let reachableItem = try await reachableService.checkItem(.ping)
        XCTAssertTrue(reachableItem.isPassing)

        let unreachableService = MinimuxerHealthCheckService(
            provider: provider, configuration: config,
            probe: { _ in .unreachable })
        let unreachableItem = try await unreachableService.checkItem(.ping)
        XCTAssertFalse(unreachableItem.isPassing)
        // 未监听与不可达文案不同。
        let refusedService = MinimuxerHealthCheckService(
            provider: provider, configuration: config,
            probe: { _ in .refused })
        let refusedItem = try await refusedService.checkItem(.ping)
        XCTAssertNotEqual(refusedItem.detail, unreachableItem.detail)
    }
}

// NetworkCenterStoreTests.swift — LiveStore Phase 4 网络实现测试
//
// 覆盖 `NetworkCenterStoreImpl` 与 `LoopbackConfigViewModel`。
// 模拟器上无设备、无配对文件：快照预期为未连接 / 未配对 / 未就绪 /
// 设备信息 nil；连接 smoke 只验证状态流转，不伪造成功。

import XCTest

@testable import LiveStore

@MainActor
final class NetworkCenterStoreTests: XCTestCase {

    // MARK: - 辅助

    private func makeStore() -> (
        NetworkCenterStoreImpl, MinimuxerLoopbackProvider, String
    ) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            let config = Configuration(standard: .standard, appGroup: .standard)
            let provider = MinimuxerLoopbackProvider(configuration: config)
            let health = MinimuxerHealthCheckService(provider: provider, configuration: config)
            return (NetworkCenterStoreImpl(provider: provider, healthService: health), provider, suiteName)
        }
        let config = Configuration(standard: suite, appGroup: suite)
        let provider = MinimuxerLoopbackProvider(configuration: config)
        let health = MinimuxerHealthCheckService(provider: provider, configuration: config)
        return (NetworkCenterStoreImpl(provider: provider, healthService: health), provider, suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Store 快照

    func testRefreshOnSimulatorReportsDisconnectedAndUnpaired() async throws {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        try await store.refreshNetworkStatus()
        let snapshot = store.snapshot
        XCTAssertEqual(snapshot.networkStatus, .disconnected)
        XCTAssertEqual(snapshot.pairingStatus, .unpaired)
        XCTAssertEqual(snapshot.loopbackEndpoint.host, "10.7.0.1")
        XCTAssertEqual(snapshot.loopbackEndpoint.port, 49152)
        XCTAssertFalse(snapshot.isLoopbackReady)
        XCTAssertNil(snapshot.deviceInfo)
    }

    func testUpdateEndpointRefreshesSnapshot() async throws {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        try await store.updateEndpoint(LoopbackEndpoint(host: "10.7.0.9", port: 49152))
        XCTAssertEqual(store.snapshot.loopbackEndpoint.host, "10.7.0.9")
    }

    func testUpdateEndpointRejectsInvalidInput() async throws {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        do {
            try await store.updateEndpoint(LoopbackEndpoint(host: "", port: 49152))
            XCTFail("非法端点应抛错")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        XCTAssertEqual(store.snapshot.loopbackEndpoint.host, "10.7.0.1")
    }

    func testConnectDisconnectSmoke() async throws {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        try await store.connect()
        // 已连接但探针不通（默认端点在模拟器上不可达）→ 不可达，不是已连接。
        XCTAssertEqual(store.snapshot.networkStatus, .unreachable)
        XCTAssertFalse(store.snapshot.isLoopbackReady)
        try await store.disconnect()
        XCTAssertEqual(store.snapshot.networkStatus, .disconnected)
    }

    // MARK: - ViewModel

    func testViewModelInitialValuesComeFromSnapshot() async throws {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        let viewModel = LoopbackConfigViewModel(store: store)
        XCTAssertEqual(viewModel.endpointHost, "10.7.0.1")
        XCTAssertEqual(viewModel.endpointPort, "49152")
        XCTAssertNil(viewModel.isLoopbackReady)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testViewModelSaveEndpointRejectsNonNumericPort() async {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        let viewModel = LoopbackConfigViewModel(store: store)
        viewModel.endpointPort = "abc"
        await viewModel.saveEndpoint()
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(store.snapshot.loopbackEndpoint.port, 49152)
    }

    func testViewModelSaveEndpointRejectsInvalidHost() async {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        let viewModel = LoopbackConfigViewModel(store: store)
        viewModel.endpointHost = "256.1.1.1"
        await viewModel.saveEndpoint()
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(store.snapshot.loopbackEndpoint.host, "10.7.0.1")
    }

    func testViewModelSaveEndpointPersistsValidInput() async {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        let viewModel = LoopbackConfigViewModel(store: store)
        viewModel.endpointHost = "10.7.0.9"
        viewModel.endpointPort = "49152"
        await viewModel.saveEndpoint()
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.endpointHost, "10.7.0.9")
        XCTAssertEqual(store.snapshot.loopbackEndpoint.host, "10.7.0.9")
    }

    func testViewModelProbeReportsNotReadyOnSimulator() async {
        let (store, _, suiteName) = makeStore()
        defer { cleanup(suiteName) }
        let viewModel = LoopbackConfigViewModel(store: store)
        await viewModel.probe()
        let ready = viewModel.isLoopbackReady
        XCTAssertEqual(ready, false)
        XCTAssertNotNil(viewModel.probeDetail)
        XCTAssertFalse(viewModel.isProbing)
    }
}

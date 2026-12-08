// HealthCheckTests.swift — LiveStore Phase 4 网络实现测试
//
// 覆盖 `MinimuxerHealthCheckService`：四核 verdict 纯映射、
// 结果级计入判定（P3-3 回归）、模拟器上的单项语义。
// verdict 的环境相关值（如 CI 主机有无 utun）不断言，只断言
// 结论与各单项的一致性；纯映射用构造的结果测。

import Network
import XCTest

@testable import LiveStore

final class HealthCheckTests: XCTestCase {

    // MARK: - 辅助

    private func makeService() -> (
        MinimuxerHealthCheckService, MinimuxerLoopbackProvider, String
    ) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            XCTFail("无法创建测试 UserDefaults suite")
            let config = Configuration(standard: .standard, appGroup: .standard)
            let provider = MinimuxerLoopbackProvider(configuration: config)
            return (MinimuxerHealthCheckService(provider: provider, configuration: config), provider, suiteName)
        }
        let config = Configuration(standard: suite, appGroup: suite)
        let provider = MinimuxerLoopbackProvider(configuration: config)
        return (MinimuxerHealthCheckService(provider: provider, configuration: config), provider, suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func result(
        _ item: HealthCheckItem,
        passing: Bool,
        unknown: Bool = false,
        applicable: Bool = true
    ) -> HealthCheckItemResult {
        HealthCheckItemResult(
            item: item, isPassing: passing, isUnknown: unknown, isApplicable: applicable)
    }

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

    // MARK: - verdict 纯映射

    func testEvaluateOverallHealthAllCorePassIsGreen() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: true),
            result(.ping, passing: true),
            result(.pairing, passing: true),
            result(.ipsec, passing: true),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .green)
    }

    func testEvaluateOverallHealthOneCoreFailIsRed() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: false),
            result(.ping, passing: true),
            result(.pairing, passing: true),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .red)
    }

    func testEvaluateOverallHealthOneCoreUnknownIsOrange() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: false, unknown: true),
            result(.ping, passing: true),
            result(.pairing, passing: true),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .orange)
    }

    func testEvaluateOverallHealthEmptyIsGrey() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        XCTAssertEqual(service.evaluateOverallHealth(items: []), .grey)
    }

    func testEvaluateOverallHealthOnlyDisplayItemsIsGrey() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.ddi, passing: false),
            result(.jit, passing: false),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .grey)
    }

    /// P3-3 回归：不适用的 ipsec 即使失败也不拉低结论。
    func testEvaluateOverallHealthFailingInapplicableIpsecStaysGreen() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: true),
            result(.ping, passing: true),
            result(.pairing, passing: true),
            result(.ipsec, passing: false, unknown: true, applicable: false),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .green)
    }

    /// 适用的 ipsec 失败时计入结论。
    func testEvaluateOverallHealthFailingApplicableIpsecIsRed() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: true),
            result(.ping, passing: true),
            result(.pairing, passing: true),
            result(.ipsec, passing: false),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .red)
    }

    /// 展示项失败不影响结论。
    func testEvaluateOverallHealthFailingDisplayItemsStaysGreen() {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let items = [
            result(.net, passing: true),
            result(.vpn, passing: true),
            result(.ping, passing: true),
            result(.pairing, passing: true),
            result(.ddi, passing: false),
            result(.jit, passing: false),
        ]
        XCTAssertEqual(service.evaluateOverallHealth(items: items), .green)
    }

    // MARK: - 结果级计入判定（P3-3）

    func testResultCountsTowardVerdict() {
        XCTAssertTrue(result(.net, passing: true).countsTowardVerdict)
        XCTAssertTrue(result(.ipsec, passing: true).countsTowardVerdict)
        XCTAssertFalse(result(.ipsec, passing: false, unknown: true, applicable: false).countsTowardVerdict)
        XCTAssertFalse(result(.ddi, passing: true).countsTowardVerdict)
        XCTAssertFalse(result(.jit, passing: true).countsTowardVerdict)
    }

    // MARK: - 模拟器上的单项语义

    func testRunHealthCheckReturnsAllItemsWithConsistentVerdict() async throws {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let health = try await service.runHealthCheck()
        XCTAssertEqual(health.items.count, HealthCheckItem.allCases.count)
        XCTAssertEqual(
            Set(health.items.map { $0.item }),
            Set(HealthCheckItem.allCases)
        )
        XCTAssertEqual(
            health.verdict,
            service.evaluateOverallHealth(items: health.items)
        )
    }

    func testIpsecIsNotApplicableOnSimulator() async throws {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let item = try await service.checkItem(.ipsec)
        XCTAssertFalse(item.isApplicable)
        XCTAssertFalse(item.countsTowardVerdict)
        XCTAssertTrue(item.isUnknown)
    }

    func testPingPassesAgainstLocalListener() async throws {
        let (port, cancel) = try await startLocalListener()
        defer { cancel() }
        let (service, provider, suiteName) = makeService()
        defer { cleanup(suiteName) }
        try await provider.updateEndpoint(LoopbackEndpoint(host: "127.0.0.1", port: port))
        let item = try await service.checkItem(.ping)
        XCTAssertTrue(item.isPassing)
    }

    func testPairingFailsWithoutPairingFileOnSimulator() async throws {
        let (service, _, suiteName) = makeService()
        defer { cleanup(suiteName) }
        let item = try await service.checkItem(.pairing)
        XCTAssertFalse(item.isPassing)
        XCTAssertFalse(item.isUnknown)
    }
}

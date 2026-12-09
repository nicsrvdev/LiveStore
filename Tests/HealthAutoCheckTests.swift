// HealthAutoCheckTests.swift — LiveStore P8-017
//
// 覆盖健康药丸自动检测：启动立即检、首个路径快照只记基线、
// 路径变化防抖合并后重检、相同指纹去重、回前台立即检且
// 取消待防抖、检测并发合并为一次补跑、防抖最长等待上限、
// 自动重检附带回环静默探针且探针本身合并。全部注入替身，
// 不真联网；探活语义本身由既有健康检查测试钉死，本文件
// 只测触发编排与状态映射的接线。

import Combine
import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class FakePathObserver: NetworkPathObserving {
    private(set) var startCount = 0
    private var handler: (@Sendable (NetworkPathFingerprint) -> Void)?

    func start(_ handler: @escaping @Sendable (NetworkPathFingerprint) -> Void) {
        startCount += 1
        self.handler = handler
    }

    func stop() { handler = nil }

    func emit(_ fingerprint: NetworkPathFingerprint) {
        handler?(fingerprint)
    }
}

private final class CountingHealthService: HealthCheckService, @unchecked Sendable {
    var verdict: HealthBannerVerdict = .green
    private(set) var callCount = 0
    /// 置 true 时检查挂起，直到 release()（测并发合并）。
    var shouldBlock = false
    private var continuation: CheckedContinuation<Void, Never>?

    func runHealthCheck() async throws -> HealthCheckResult {
        callCount += 1
        if shouldBlock {
            await withCheckedContinuation { continuation = $0 }
        }
        return HealthCheckResult(verdict: verdict, items: [], checkedAt: Date())
    }

    func release() {
        shouldBlock = false
        continuation?.resume()
        continuation = nil
    }

    func checkItem(_ item: HealthCheckItem) async throws -> HealthCheckItemResult {
        HealthCheckItemResult(item: item, isPassing: true)
    }

    func evaluateOverallHealth(items: [HealthCheckItemResult]) -> HealthBannerVerdict {
        verdict
    }
}

@MainActor
private final class RecheckRecorder {
    private(set) var count = 0
    var shouldBlock = false
    private var continuation: CheckedContinuation<Void, Never>?

    func record() async {
        count += 1
        if shouldBlock {
            await withCheckedContinuation { continuation = $0 }
        }
    }

    func release() {
        shouldBlock = false
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class FakeNetworkCenterStore: NetworkCenterStore {
    @Published var snapshot = NetworkCenterSnapshot()
    private(set) var refreshCount = 0
    var shouldBlock = false
    private var continuation: CheckedContinuation<Void, Never>?

    func connect() async throws {}
    func disconnect() async throws {}
    func refreshNetworkStatus() async throws {
        refreshCount += 1
        if shouldBlock {
            await withCheckedContinuation { continuation = $0 }
        }
        snapshot.networkStatus = .connected
        snapshot.isLoopbackReady = true
    }
    func release() {
        shouldBlock = false
        continuation?.resume()
        continuation = nil
    }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {}
    func importPairingFile(from url: URL) async throws {}
    func deletePairingFile() async throws {}
}

private final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var delays: [TimeInterval] = []
    func record(_ delay: TimeInterval) {
        lock.withLock { delays.append(delay) }
    }
}

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }
}

@MainActor
final class HealthAutoCheckTests: XCTestCase {

    private let wifi = NetworkPathFingerprint(
        status: "satisfied", interfaces: ["wifi:en0", "other:utun3"]
    )
    private let cellular = NetworkPathFingerprint(
        status: "satisfied", interfaces: ["cellular:pdp_ip0"],
        isExpensive: true
    )
    private let wifiNoVPN = NetworkPathFingerprint(
        status: "satisfied", interfaces: ["wifi:en0"]
    )

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        timeoutSeconds: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition())
    }

    private func makeViewModel(
        health: CountingHealthService,
        observer: FakePathObserver,
        additional: (@MainActor () async -> Void)? = nil,
        debounce: TimeInterval = 0.05
    ) -> (RefreshCenterViewModel, AppState) {
        let store = RefreshCenterStoreImpl(
            refreshService: nil, healthService: health, database: nil
        )
        let appState = AppState()
        let viewModel = RefreshCenterViewModel(
            store: store,
            appState: appState,
            pathObserver: observer,
            additionalAutoRecheck: additional,
            autoCheckDebounceSeconds: debounce
        )
        return (viewModel, appState)
    }

    // MARK: 启动 / 基线 / 路径变化

    func testStartChecksImmediatelyAndPathChangeRechecks() async {
        let health = CountingHealthService()
        let observer = FakePathObserver()
        let additional = RecheckRecorder()
        let (viewModel, appState) = makeViewModel(
            health: health, observer: observer,
            additional: { await additional.record() }
        )
        XCTAssertEqual(appState.healthVerdict, .unknown)
        XCTAssertFalse(appState.isHealthChecking)

        viewModel.startAutoHealthChecks()
        // 幂等：重复启动不重复监听/触发。
        viewModel.startAutoHealthChecks()
        await waitUntil { health.callCount == 1 && !appState.isHealthChecking }
        XCTAssertEqual(observer.startCount, 1)
        XCTAssertEqual(appState.healthVerdict, .healthy)
        XCTAssertEqual(additional.count, 1)

        // 首个路径快照只记基线（启动检测已覆盖），相同指纹去重。
        observer.emit(wifi)
        observer.emit(wifi)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(health.callCount, 1)

        // 路径变化（VPN 接口消失）防抖后重检，结论随之更新。
        health.verdict = .red
        observer.emit(wifiNoVPN)
        await waitUntil { health.callCount == 2 && !appState.isHealthChecking }
        XCTAssertEqual(appState.healthVerdict, .unhealthy)
        XCTAssertEqual(additional.count, 2)
    }

    func testPathChangesDebounceIntoOneRecheck() async {
        let health = CountingHealthService()
        let observer = FakePathObserver()
        let (viewModel, _) = makeViewModel(
            health: health, observer: observer, debounce: 0.2
        )
        viewModel.startAutoHealthChecks()
        await waitUntil { health.callCount == 1 }
        observer.emit(wifi)

        // 连变三次（Wi-Fi→蜂窝→Wi-Fi 无 VPN→蜂窝）只补检一次，
        // 且防抖窗口内不提前触发。
        observer.emit(cellular)
        observer.emit(wifiNoVPN)
        observer.emit(cellular)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(health.callCount, 1)
        await waitUntil { health.callCount == 2 }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(health.callCount, 2)
    }

    func testForegroundRechecksAndCancelsPendingDebounce() async {
        let health = CountingHealthService()
        let observer = FakePathObserver()
        let (viewModel, _) = makeViewModel(
            health: health, observer: observer, debounce: 0.2
        )
        viewModel.startAutoHealthChecks()
        await waitUntil { health.callCount == 1 }
        observer.emit(wifi)

        // 路径变化待防抖时回前台：立即检一次，防抖不再补检。
        observer.emit(cellular)
        // 路径变化经 MainActor 异步投递，先等它落账（防抖
        // 0.2s 未到期）再回前台，验证前台取消待防抖。
        try? await Task.sleep(nanoseconds: 50_000_000)
        viewModel.handleAppForeground()
        await waitUntil { health.callCount == 2 }
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(health.callCount, 2)
    }

    // MARK: 并发合并

    func testConcurrentHealthCheckRequestsCoalesceIntoOneRerun() async {
        let health = CountingHealthService()
        let observer = FakePathObserver()
        let (viewModel, appState) = makeViewModel(
            health: health, observer: observer
        )
        // 先有一份旧结论，验证重检期间保留不闪烁。
        await viewModel.runHealthCheck()
        XCTAssertEqual(appState.healthVerdict, .healthy)

        health.shouldBlock = true
        health.verdict = .orange
        let running = Task { await viewModel.runHealthCheck() }
        await waitUntil { health.callCount == 2 }
        XCTAssertTrue(appState.isHealthChecking)
        XCTAssertEqual(appState.healthVerdict, .healthy)

        // 进行中连来三次请求：合并为一次补跑，不并发。
        await viewModel.runHealthCheck()
        await viewModel.runHealthCheck()
        await viewModel.runHealthCheck()
        XCTAssertEqual(health.callCount, 2)

        health.release()
        await running.value
        XCTAssertEqual(health.callCount, 3)
        XCTAssertEqual(appState.healthVerdict, .degraded)
        XCTAssertFalse(appState.isHealthChecking)
    }

    func testCoordinatorCoalescesTriggersWhileRechecking() async {
        let observer = FakePathObserver()
        let recorder = RecheckRecorder()
        recorder.shouldBlock = true
        let coordinator = HealthAutoCheckCoordinator(
            observer: observer, debounceSeconds: 0.05
        ) {
            await recorder.record()
        }
        coordinator.start()
        await waitUntil { recorder.count == 1 }
        coordinator.handleForeground()
        coordinator.handleForeground()
        coordinator.handleForeground()
        XCTAssertEqual(recorder.count, 1)
        recorder.release()
        await waitUntil { recorder.count == 2 && !coordinator.isRechecking }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recorder.count, 2)
        coordinator.stop()
    }

    // MARK: 防抖上限

    func testDebounceWaitIsBounded() async {
        let observer = FakePathObserver()
        let recorder = RecheckRecorder()
        let sleeps = SleepRecorder()
        let clock = ClockBox()
        let coordinator = HealthAutoCheckCoordinator(
            observer: observer,
            debounceSeconds: 10,
            maxDebounceWaitSeconds: 5,
            sleep: { delay in
                sleeps.record(delay)
                try await Task.sleep(nanoseconds: 60_000_000_000)
            },
            now: { clock.now }
        ) {
            await recorder.record()
        }
        coordinator.start()
        await waitUntil { recorder.count == 1 }
        coordinator.handlePathChange(wifi)

        // 持续抖动：等待被最长上限逐步压缩到 0，不无限推迟。
        coordinator.handlePathChange(cellular)
        clock.advance(4)
        coordinator.handlePathChange(wifiNoVPN)
        clock.advance(2)
        coordinator.handlePathChange(cellular)
        // sleep 在防抖 Task 内记录，等三段都落账再断言。
        await waitUntil { sleeps.delays.count == 3 }
        // 三段防抖 Task 的记录顺序不保证，只断言集合：
        // 等待被上限逐步压缩（5 → 1 → 0），不无限推迟。
        XCTAssertEqual(sleeps.delays.sorted(), [0, 1, 5])
        coordinator.stop()
    }

    // MARK: 回环页同源静默探针

    func testSilentLoopbackProbeCoalescesAndDoesNotAnnounce() async {
        let store = FakeNetworkCenterStore()
        let viewModel = LoopbackConfigViewModel(store: store)
        store.shouldBlock = true
        let running = Task { await viewModel.probe(announce: false) }
        await waitUntil { store.refreshCount == 1 }
        // 自动探针静默：不抢行内 spinner、不弹完成反馈。
        XCTAssertNil(viewModel.busyActionID)
        XCTAssertNil(viewModel.actionFeedback)

        await viewModel.probe(announce: false)
        await viewModel.probe(announce: false)
        XCTAssertEqual(store.refreshCount, 1)
        store.release()
        await running.value
        XCTAssertEqual(store.refreshCount, 2)
        XCTAssertEqual(viewModel.isLoopbackReady, true)
        XCTAssertNotNil(viewModel.probeDetail)
        XCTAssertNil(viewModel.actionFeedback)
    }
}

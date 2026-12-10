// RefreshStoreGateTests.swift — 刷新中心 Store 门控修复测试
//
// 覆盖审计缺陷的 Store 侧修复：
// - D6 客人单刷不被蜂窝确认门 / unknown 拦截误拦，也不
//   建侧载步进卡；侧载单刷照常弹确认。
// - D7 Store 层防重入：同类重复触发合并、异类并发拒绝
//   并给可见错误、下载卡不覆盖/误收尾刷新卡。
// - D11 空批次手动刷新不弹确认、不进管线、返回空汇总。
// - D3 历史头重载：失败记录可读回（非无记录）；数据库
//   未接线时记日志区分，不静默当无记录。
// - D3 模式修正：mode 阶段事件经 updateKind 换序；阶段
//   按卡种类过滤不串卡。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

/// 可阻塞的刷新服务替身：`blocks` 时调用挂起等 `release()`，
/// 用于制造确定的并发窗口。
private final class GateFakeRefreshService: RefreshService, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var refreshAllMethods: [RefreshMethod] = []
    private(set) var refreshedBundleIDs: [String] = []
    var blocks = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isRefreshing: Bool { get async { false } }

    func release() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            blocks = false
            defer { waiters = [] }
            return waiters
        }
        pending.forEach { $0.resume() }
    }

    private func waitIfBlocking() async {
        guard lock.withLock({ blocks }) else { return }
        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock { () -> Bool in
                if blocks {
                    waiters.append(continuation)
                    return false
                }
                return true
            }
            if shouldResume { continuation.resume() }
        }
    }

    func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult {
        lock.withLock { refreshedBundleIDs.append(bundleID) }
        await waitIfBlocking()
        return RefreshResult(
            bundleIdentifier: bundleID, isSuccess: true,
            method: method, finishedAt: Date()
        )
    }

    func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult {
        lock.withLock { refreshAllMethods.append(method) }
        await waitIfBlocking()
        return RefreshAllResult(results: [
            RefreshResult(
                bundleIdentifier: "com.example.a", isSuccess: true,
                method: method, finishedAt: Date()
            )
        ], finishedAt: Date())
    }

    func refreshStatus(bundleID: String) async throws -> UnifiedTask? { nil }
    func cancelRefresh(bundleID: String) async throws {}
}

private final class GateFakeHealthService: HealthCheckService, @unchecked Sendable {
    func runHealthCheck() async throws -> HealthCheckResult {
        HealthCheckResult(verdict: .green, items: [], checkedAt: Date())
    }
    func checkItem(_ item: HealthCheckItem) async throws -> HealthCheckItemResult {
        HealthCheckItemResult(item: item, isPassing: true)
    }
    func evaluateOverallHealth(items: [HealthCheckItemResult]) -> HealthBannerVerdict {
        .green
    }
}

private final class GateFakeToggler: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(networkKind: .wifi)
    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool { mode.requiresDataToggle }
    func turnOnDataIfNeeded() async {}
    func restoreDataIfLeftOff() async {}
}

private final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [LogEntry] = []
    var logger: UnifiedLogger {
        UnifiedLogger(
            configuration: .fixed(.debug, dedupeWindow: 0)
        ) { [self] entry in
            lock.withLock { entries.append(entry) }
        }
    }
}

// MARK: - 测试

final class RefreshStoreGateTests: XCTestCase {

    @MainActor
    private func makeStore(
        service: GateFakeRefreshService,
        toggler: GateFakeToggler,
        database: DatabaseStack?,
        logger: UnifiedLogger = .shared
    ) -> RefreshCenterStoreImpl {
        RefreshCenterStoreImpl(
            refreshService: service,
            healthService: GateFakeHealthService(),
            database: database,
            toggler: toggler,
            hostDescriptorProvider: { nil },
            logger: logger
        )
    }

    private func recordApp(
        _ database: DatabaseStack,
        bundleID: String,
        target: InstallationTarget
    ) async throws {
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: bundleID,
            target: target,
            installedAt: Date(),
            profileExpirationDate: Date().addingTimeInterval(24 * 3600),
            appName: bundleID,
            appVersion: "1.0",
            iconData: nil
        ))
    }

    /// 轮询等待条件成立（并发窗口建立）。
    @MainActor
    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        _ message: String
    ) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition(), message)
    }

    // MARK: D6 客人单刷

    @MainActor
    func testGuestRefreshSkipsCellularPromptAndCard() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await recordApp(database, bundleID: "com.example.guest", target: .guest)
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, database: database)

        let result = try await store.refresh(bundleID: "com.example.guest")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(service.refreshedBundleIDs, ["com.example.guest"])
        XCTAssertNil(store.pendingManualPrompt, "客人刷新不弹蜂窝确认")
        XCTAssertNil(store.stepCard, "客人刷新不建侧载步进卡")
    }

    @MainActor
    func testGuestRefreshSkipsUnknownNetworkBlock() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await recordApp(database, bundleID: "com.example.guest", target: .guest)
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .unknown)
        let store = makeStore(service: service, toggler: toggler, database: database)

        let result = try await store.refresh(bundleID: "com.example.guest")
        XCTAssertTrue(result.isSuccess, "客人刷新不受 unknown 拦截")
        XCTAssertNil(store.pendingManualPrompt)
    }

    @MainActor
    func testSideloadedRefreshStillPromptsOnCellular() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await recordApp(
            database, bundleID: "com.example.side", target: .sideloaded
        )
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, database: database)

        let task = Task { try await store.refresh(bundleID: "com.example.side") }
        await waitUntil({ store.pendingManualPrompt != nil }, "侧载单刷应弹确认")
        XCTAssertEqual(store.pendingManualPrompt?.decision, .confirmCellularJump)
        XCTAssertTrue(service.refreshedBundleIDs.isEmpty, "确认前不进管线")
        store.resolveManualPrompt(confirmed: true)
        let result = try await task.value
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(store.stepCard?.kind, .refreshJumps)
    }

    // MARK: D7 防重入

    @MainActor
    func testDuplicateRefreshAllMergesIntoOneRun() async throws {
        let service = GateFakeRefreshService()
        service.blocks = true
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: nil)

        let first = Task { try await store.refreshAll() }
        await waitUntil({ service.refreshAllMethods.count == 1 }, "首个全部刷新应进管线")
        let second = Task { try await store.refreshAll() }
        // 给第二个触发机会误入管线（修复前会第二次调用）。
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(service.refreshAllMethods.count, 1, "同类重复触发合并，不重复执行")
        service.release()
        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertEqual(firstResult, secondResult, "合并触发拿到同一批次结果")
        XCTAssertFalse(store.snapshot.isRefreshing)
    }

    @MainActor
    func testSingleRefreshDuringRefreshAllIsRejectedVisibly() async throws {
        let service = GateFakeRefreshService()
        service.blocks = true
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: nil)

        let all = Task { try await store.refreshAll() }
        await waitUntil({ service.refreshAllMethods.count == 1 }, "全部刷新应进管线")
        XCTAssertEqual(store.stepCard?.kind, .refreshWiFi)
        do {
            _ = try await store.refresh(bundleID: "com.example.a")
            XCTFail("全部刷新进行中单刷应被拒绝")
        } catch let error as AppError {
            XCTAssertTrue(
                error.message.contains(
                    LocalizedText.string("myapps.refresh.running")
                ),
                "拒绝须给可见说明，实际 \(error.message)"
            )
        }
        XCTAssertTrue(service.refreshedBundleIDs.isEmpty, "被拒绝的单刷不进管线")
        XCTAssertEqual(store.stepCard?.kind, .refreshWiFi, "进行中卡不被覆盖")
        XCTAssertFalse(store.stepCard?.isFinished ?? true)
        service.release()
        _ = try await all.value
        XCTAssertTrue(store.stepCard?.isFinished ?? false, "原批次正常收尾自己的卡")
    }

    @MainActor
    func testSecondSingleRefreshDifferentAppIsRejected() async throws {
        let service = GateFakeRefreshService()
        service.blocks = true
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: nil)

        let first = Task { try await store.refresh(bundleID: "com.example.a") }
        await waitUntil({ service.refreshedBundleIDs.count == 1 }, "首个单刷应进管线")
        do {
            _ = try await store.refresh(bundleID: "com.example.b")
            XCTFail("双单刷并发第二个应被拒绝")
        } catch is AppError {
            // 预期：可见拒绝，不覆盖先卡、不串阶段。
        }
        // 同应用重复触发合并，不重复进管线。
        let merged = Task { try await store.refresh(bundleID: "com.example.a") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(service.refreshedBundleIDs, ["com.example.a"])
        service.release()
        _ = try await first.value
        _ = try await merged.value
    }

    @MainActor
    func testDownloadCardDoesNotOverwriteOrFinishRefreshCard() async throws {
        let service = GateFakeRefreshService()
        service.blocks = true
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: nil)

        let all = Task { try await store.refreshAll() }
        await waitUntil({ service.refreshAllMethods.count == 1 }, "全部刷新应进管线")
        store.beginDownloadCard()
        XCTAssertEqual(store.stepCard?.kind, .refreshWiFi, "下载卡不覆盖刷新卡")
        store.finishDownloadCard(success: true)
        XCTAssertFalse(
            store.stepCard?.isFinished ?? true,
            "下载 finish 不误收尾刷新卡"
        )
        service.release()
        _ = try await all.value
        XCTAssertTrue(store.stepCard?.isFinished ?? false)
    }

    @MainActor
    func testConcurrentDownloadCardsFinishOnlyWhenAllDone() {
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: nil)

        store.beginDownloadCard()
        store.beginDownloadCard()
        XCTAssertEqual(store.stepCard?.kind, .download)
        store.finishDownloadCard(success: true)
        XCTAssertFalse(
            store.stepCard?.isFinished ?? true,
            "还有一个下载未结束，卡不提前收尾"
        )
        store.finishDownloadCard(success: true)
        XCTAssertTrue(store.stepCard?.isFinished ?? false)
    }

    // MARK: D11 空批次

    @MainActor
    func testEmptyBatchCellularDoesNotPromptOrRun() async throws {
        let database = try DatabaseStack(inMemory: true)
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, database: database)

        let summary = try await store.refreshAll()
        XCTAssertTrue(summary.results.isEmpty, "空批次返回空汇总供 UI 说明")
        XCTAssertNil(store.pendingManualPrompt, "空批次不弹转跳确认")
        XCTAssertTrue(service.refreshAllMethods.isEmpty, "空批次不进管线")
        XCTAssertNil(store.stepCard, "空批次不建卡")
    }

    // MARK: D3 历史头

    @MainActor
    func testReloadHistoryReadsFailureRecord() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordRefreshResult(
            bundleID: "com.example.guest",
            succeeded: false,
            method: .inAppManual,
            errorMessage: "boom",
            expirationDate: nil,
            date: Date()
        )
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        let store = makeStore(service: service, toggler: toggler, database: database)

        await store.reloadHistory()
        XCTAssertEqual(store.historyHeader?.bundleIdentifier, "com.example.guest")
        XCTAssertEqual(store.historyHeader?.succeeded, false)
        XCTAssertEqual(store.history.count, 1)
    }

    @MainActor
    func testReloadHistoryWithoutDatabaseLogsInsteadOfSilentEmpty() async {
        let capture = LogCapture()
        let service = GateFakeRefreshService()
        let toggler = GateFakeToggler()
        let store = makeStore(
            service: service, toggler: toggler,
            database: nil, logger: capture.logger
        )

        await store.reloadHistory()
        XCTAssertNil(store.historyHeader)
        XCTAssertTrue(
            capture.entries.contains {
                $0.level == .warning && $0.message.contains("不等于无记录")
            },
            "数据库未接线须记日志与真无记录区分，实际 \(capture.entries)"
        )
    }

    // MARK: D3 模式修正 / 阶段过滤

    func testModeStageEventCorrectsCardKind() {
        var card = StepProgressState(kind: .refreshWiFi)
        card.advance(stage: "fetchingProfiles")
        XCTAssertEqual(card.currentIndex, 1)
        // 管线实际走转跳：卡跟随换 6 步，位置按阶段重定位。
        card.advance(stage: "mode:shortcutJumps")
        XCTAssertEqual(card.kind, .refreshJumps)
        XCTAssertEqual(card.currentIndex, 1)
        card.advance(stage: "togglingDataOff")
        XCTAssertEqual(card.currentIndex, 2, "开关步出现在正确位置")
        // 反向：卡建 6 步、管线实际 Wi-Fi，换回 4 步。
        card.advance(stage: "mode:directWiFi")
        XCTAssertEqual(card.kind, .refreshWiFi)
        XCTAssertEqual(card.currentIndex, 2, "关数据点映射到注入步，不倒退")
    }

    func testStagesFilteredByCardKind() {
        var download = StepProgressState(kind: .download)
        download.advance(stage: "fetchingProfiles")
        download.advance(stage: "togglingDataOff")
        XCTAssertEqual(download.currentIndex, 0, "刷新阶段不推进下载卡")
        download.advance(stage: "downloading")
        XCTAssertEqual(download.currentIndex, 1)

        var refresh = StepProgressState(kind: .refreshJumps)
        refresh.advance(stage: "signing")
        refresh.advance(stage: "downloading")
        XCTAssertEqual(refresh.currentIndex, 0, "下载/客人签名阶段不推进刷新卡")
    }
}

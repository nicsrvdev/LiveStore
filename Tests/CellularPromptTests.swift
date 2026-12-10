// CellularPromptTests.swift — 应用内蜂窝刷新提示门测试
//
// srv 2026-12-10 真机报告（1.0(20)）：应用内蜂窝数据刷新
// 没有提示跳转快捷指令去关数据。根因：确认弹窗此前只挂
// 自动续签黄色药丸，ID 签页手动刷新（全部 / 单应用）直达
// 管线静默转跳。本文件钉死修复语义：
// - 判定纯函数矩阵（Wi-Fi / 工作流放行，蜂窝确认，总开关
//   关 / 网络不可知告知拦截，非手动触发不重复弹窗）。
// - 刷新中心 Store 提示门：蜂窝手动刷新先挂起等确认，
//   确认才进管线（6 步卡），取消抛 CancellationError 且
//   不执行；告知类不执行；同一次触发只弹一次（提示期间
//   新触发按取消处理）；自动续签确认通道不重复弹窗。
// - 自动续签：转跳总开关关时蜂窝不置黄色提醒，确认瞬间
//   已关开关也不执行、不记失败退避。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class PromptFakeRefreshService: RefreshService, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var refreshAllMethods: [RefreshMethod] = []
    private(set) var refreshedBundleIDs: [String] = []

    var isRefreshing: Bool { get async { false } }

    func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult {
        lock.withLock { refreshedBundleIDs.append(bundleID) }
        return RefreshResult(
            bundleIdentifier: bundleID, isSuccess: true,
            method: method, finishedAt: Date()
        )
    }

    func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult {
        lock.withLock { refreshAllMethods.append(method) }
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

private final class PromptFakeHealthService: HealthCheckService, @unchecked Sendable {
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

private final class PromptFakeToggler: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(isWiFiSatisfied: true)
    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool { mode.requiresDataToggle }
    func turnOnDataIfNeeded() async {}
    func restoreDataIfLeftOff() async {}
}

// MARK: - 测试

final class CellularPromptTests: XCTestCase {

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    private func cleanup(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @MainActor
    private func makeStore(
        service: PromptFakeRefreshService,
        toggler: PromptFakeToggler,
        configuration: Configuration
    ) -> RefreshCenterStoreImpl {
        RefreshCenterStoreImpl(
            refreshService: service,
            healthService: PromptFakeHealthService(),
            database: nil,
            toggler: toggler,
            configuration: configuration
        )
    }

    /// 等提示挂起（提示门先探测再挂起，轮询至出现）。
    @MainActor
    private func waitForPrompt(_ store: RefreshCenterStoreImpl) async {
        for _ in 0..<200 where store.pendingManualPrompt == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(store.pendingManualPrompt, "手动提示应已挂起")
    }

    // MARK: 判定纯函数矩阵

    func testPromptGateMatrix() {
        // 手动 + Wi-Fi / 工作流：直接执行。
        XCTAssertEqual(
            ManualRefreshPromptGate.decide(
                mode: .directWiFi, method: .inAppManual, isCellularJumpEnabled: true),
            .proceed)
        XCTAssertEqual(
            ManualRefreshPromptGate.decide(
                mode: .workflowToggle, method: .inAppManual, isCellularJumpEnabled: false),
            .proceed)
        // 手动 + 蜂窝：总开关开先确认，关则告知拦截。
        XCTAssertEqual(
            ManualRefreshPromptGate.decide(
                mode: .shortcutJumps, method: .inAppManual, isCellularJumpEnabled: true),
            .confirmCellularJump)
        XCTAssertEqual(
            ManualRefreshPromptGate.decide(
                mode: .shortcutJumps, method: .inAppManual, isCellularJumpEnabled: false),
            .blockedCellularJumpDisabled)
        // 手动 + 不可知：告知拦截，不猜蜂窝 / Wi-Fi。
        XCTAssertEqual(
            ManualRefreshPromptGate.decide(
                mode: .unknownNetwork, method: .inAppManual, isCellularJumpEnabled: true),
            .blockedUnknownNetwork)
        // 非手动（自动续签已在药丸确认 / 后台 / 快捷指令）：
        // 不在此重复弹窗，管线自身拦截仍生效。
        for method in RefreshMethod.allCases where method != .inAppManual {
            for mode in RefreshMode.allCases {
                XCTAssertEqual(
                    ManualRefreshPromptGate.decide(
                        mode: mode, method: method, isCellularJumpEnabled: false),
                    .proceed, "\(method) / \(mode) 不应弹手动提示")
            }
        }
        XCTAssertFalse(ManualRefreshPromptDecision.proceed.requiresPrompt)
        XCTAssertTrue(ManualRefreshPromptDecision.confirmCellularJump.requiresPrompt)
        XCTAssertTrue(ManualRefreshPromptDecision.blockedCellularJumpDisabled.requiresPrompt)
        XCTAssertTrue(ManualRefreshPromptDecision.blockedUnknownNetwork.requiresPrompt)
    }

    // MARK: Store 提示门

    @MainActor
    func testWiFiManualRefreshProceedsWithoutPrompt() async throws {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .wifi)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        _ = try await store.refreshAll()
        XCTAssertNil(store.pendingManualPrompt)
        XCTAssertEqual(service.refreshAllMethods, [.inAppManual])
        XCTAssertEqual(store.stepCard?.kind, .refreshWiFi)
    }

    @MainActor
    func testCellularManualRefreshAllPromptsThenConfirmRuns() async throws {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        let task = Task { try await store.refreshAll() }
        await waitForPrompt(store)
        XCTAssertEqual(store.pendingManualPrompt?.decision, .confirmCellularJump)
        XCTAssertTrue(service.refreshAllMethods.isEmpty, "确认前不得进管线转跳")
        XCTAssertNil(store.stepCard, "确认前不建步进卡")

        store.resolveManualPrompt(confirmed: true)
        let summary = try await task.value
        XCTAssertEqual(summary.failureCount, 0)
        XCTAssertEqual(service.refreshAllMethods, [.inAppManual])
        XCTAssertEqual(store.stepCard?.kind, .refreshJumps, "确认后走转跳 6 步卡")
        XCTAssertNil(store.pendingManualPrompt)
    }

    @MainActor
    func testCellularManualRefreshCancelDoesNotRun() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        let task = Task { try await store.refresh(bundleID: "com.example.a") }
        await waitForPrompt(store)
        XCTAssertEqual(store.pendingManualPrompt?.decision, .confirmCellularJump)

        store.resolveManualPrompt(confirmed: false)
        do {
            _ = try await task.value
            XCTFail("取消应抛 CancellationError")
        } catch is CancellationError {
            // 预期：UI 静默回空闲，不报刷新失败。
        } catch {
            XCTFail("取消应抛 CancellationError，实际 \(error)")
        }
        XCTAssertTrue(service.refreshedBundleIDs.isEmpty, "取消不执行单刷")
        XCTAssertNil(store.pendingManualPrompt)
        XCTAssertNil(store.stepCard)
        // 幂等：弹窗关闭绑定再回报一次无操作、不崩。
        store.resolveManualPrompt(confirmed: false)
    }

    @MainActor
    func testCellularJumpDisabledPromptsAndDoesNotRun() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.isCellularRefreshEnabled = false
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        let task = Task { try await store.refreshAll() }
        await waitForPrompt(store)
        XCTAssertEqual(
            store.pendingManualPrompt?.decision, .blockedCellularJumpDisabled)
        // 告知类即使回报 true 也不执行（无确认转跳入口）。
        store.resolveManualPrompt(confirmed: true)
        do {
            _ = try await task.value
            XCTFail("总开关关应不执行")
        } catch is CancellationError {
        } catch {
            XCTFail("应抛 CancellationError，实际 \(error)")
        }
        XCTAssertTrue(service.refreshAllMethods.isEmpty)
    }

    @MainActor
    func testUnknownNetworkPromptsAndDoesNotRun() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .unknown)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        let task = Task { try await store.refreshAll() }
        await waitForPrompt(store)
        XCTAssertEqual(store.pendingManualPrompt?.decision, .blockedUnknownNetwork)
        store.resolveManualPrompt(confirmed: false)
        do {
            _ = try await task.value
            XCTFail("网络不可知应不执行（不直刷、不转跳）")
        } catch is CancellationError {
        } catch {
            XCTFail("应抛 CancellationError，实际 \(error)")
        }
        XCTAssertTrue(service.refreshAllMethods.isEmpty)
    }

    @MainActor
    func testSecondTriggerWhilePromptPendingDoesNotStackPrompt() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        let first = Task { try await store.refreshAll() }
        await waitForPrompt(store)
        let promptID = store.pendingManualPrompt?.id

        // 提示挂起期间的异类新触发：不叠第二个弹窗，Store
        // 单飞门控拒绝并给可见错误（D7；同类触发则合并）。
        do {
            _ = try await store.refresh(bundleID: "com.example.a")
            XCTFail("提示期间异类新触发应被拒绝")
        } catch is AppError {
            // 预期：正在刷新…可见说明，不静默取消。
        } catch {
            XCTFail("应抛 AppError，实际 \(error)")
        }
        XCTAssertEqual(store.pendingManualPrompt?.id, promptID, "仍是同一次提示")

        store.resolveManualPrompt(confirmed: false)
        do {
            _ = try await first.value
            XCTFail("首次触发取消应抛 CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("应抛 CancellationError，实际 \(error)")
        }
        XCTAssertTrue(service.refreshAllMethods.isEmpty)
        XCTAssertTrue(service.refreshedBundleIDs.isEmpty)
    }

    @MainActor
    func testAutoRenewConfirmedChannelDoesNotPromptAgain() async throws {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let store = makeStore(service: service, toggler: toggler, configuration: configuration)

        // 药丸已确认的自动续签通道：直接进管线，不重复弹窗。
        _ = try await store.refreshAll(method: .autoRefresh)
        XCTAssertNil(store.pendingManualPrompt)
        XCTAssertEqual(service.refreshAllMethods, [.autoRefresh])
        XCTAssertEqual(store.stepCard?.kind, .refreshJumps)
    }

    // MARK: 自动续签 + 转跳总开关

    func testAutoRenewCellularJumpDisabledDoesNotRemind() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        configuration.isCellularRefreshEnabled = false
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let autoRenew = AutoRenewService(
            configuration: configuration,
            refreshService: service,
            toggler: toggler,
            expirationDatesProvider: { [Date().addingTimeInterval(24 * 3600)] }
        )

        let outcome = await autoRenew.checkAndRunIfDue()
        XCTAssertEqual(outcome, .skippedCellularJumpDisabled)
        XCTAssertEqual(autoRenew.currentReminderState, .none, "不置黄色提醒")
        XCTAssertTrue(service.refreshAllMethods.isEmpty)
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
    }

    func testAutoRenewConfirmAfterJumpDisabledDoesNotRun() async {
        let (configuration, suiteName) = makeConfiguration()
        defer { cleanup(suiteName) }
        configuration.lcAutoRefreshEnabled = true
        let service = PromptFakeRefreshService()
        let toggler = PromptFakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .cellular)
        let autoRenew = AutoRenewService(
            configuration: configuration,
            refreshService: service,
            toggler: toggler,
            expirationDatesProvider: { [Date().addingTimeInterval(24 * 3600)] }
        )

        let pending = await autoRenew.checkAndRunIfDue()
        XCTAssertEqual(pending, .cellularReminderPending(promptDismissed: false))
        // 提醒后关掉转跳总开关再点确认：不执行、不记退避。
        configuration.isCellularRefreshEnabled = false
        let outcome = await autoRenew.confirmCellularRenewal()
        XCTAssertEqual(outcome, .skippedCellularJumpDisabled)
        XCTAssertTrue(service.refreshAllMethods.isEmpty)
        XCTAssertNil(configuration.lcAutoRefreshLastAttempt)
        XCTAssertEqual(autoRenew.currentReminderState, .none)
    }
}

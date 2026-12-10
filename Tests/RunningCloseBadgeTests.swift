// RunningCloseBadgeTests.swift — 运行中客人关闭角标
//
// 覆盖（srv 2026-12-10）：呼吸灯 / 关闭角标仅运行中
// 显示、锚点（左边缘中点 / 右上角不冲突）、三档图标
// 下角标与热区度量、关闭容器全集与成功判定、点按
// 关闭接线（舞台注销 + 运行时清除 + 运行集合即时
// 刷新）、关闭无对象时如实报错不静默。

import Foundation
import XCTest

@testable import LiveStore

private final class FakeCloseRuntimeService: RuntimeService,
    @unchecked Sendable
{
    private(set) var terminatedBundleIDs: [String] = []
    var terminateError: Error? = nil

    func launchGuest(bundleID: String) async throws {}
    func launchGuest(
        bundleID: String, mode: GuestLaunchMode
    ) async throws {}
    func forceResignGuest(bundleID: String) async throws {}
    func terminateGuest(bundleID: String) async throws {
        if let terminateError { throw terminateError }
        terminatedBundleIDs.append(bundleID)
    }
    func guestState(bundleID: String) async throws -> ContainerState {
        .notRunning
    }
    func listGuests() async throws -> [GuestApp] { [] }
}

final class RunningCloseBadgeTests: XCTestCase {

    // MARK: - 角标显隐与锚点（纯逻辑）

    func testBadgesOnlyShowWhileRunning() {
        typealias Layout = AppCard.RunningBadgeLayout
        XCTAssertTrue(Layout.showsRunningDot(isRunning: true))
        XCTAssertFalse(Layout.showsRunningDot(isRunning: false))
        // 关闭角标：运行中且注入了关闭动作才显示，
        // 无动作不渲染假按钮。
        XCTAssertTrue(Layout.showsCloseBadge(
            isRunning: true, hasCloseAction: true
        ))
        XCTAssertFalse(Layout.showsCloseBadge(
            isRunning: true, hasCloseAction: false
        ))
        XCTAssertFalse(Layout.showsCloseBadge(
            isRunning: false, hasCloseAction: true
        ))
        XCTAssertFalse(Layout.showsCloseBadge(
            isRunning: false, hasCloseAction: false
        ))
    }

    func testBadgeAnchorsDoNotConflict() {
        typealias Layout = AppCard.RunningBadgeLayout
        // 呼吸灯在图标左边（左边缘中点），关闭角标在
        // 图标右上角，两锚点不重合。
        XCTAssertEqual(Layout.runningDotAnchor.x, 0)
        XCTAssertEqual(Layout.runningDotAnchor.y, 0.5)
        XCTAssertEqual(Layout.closeBadgeAnchor.x, 1)
        XCTAssertEqual(Layout.closeBadgeAnchor.y, 0)
        XCTAssertNotEqual(
            Layout.runningDotAnchor, Layout.closeBadgeAnchor
        )
    }

    func testBadgeMetricsAcrossIconSizes() {
        for tier in AppCard.IconSize.allCases {
            // 热区明显大于可见角标且不小于 30pt，防误触
            // 打开应用；可见角标小于图标边长一半（骑角
            // 只占角部，不遮图标主体）。
            XCTAssertGreaterThanOrEqual(tier.closeBadgeHitSize, 30)
            XCTAssertGreaterThan(
                tier.closeBadgeHitSize, tier.closeBadgeSize
            )
            XCTAssertLessThan(
                tier.closeBadgeSize, tier.fixedIconSide / 2 + 1
            )
            XCTAssertLessThan(
                tier.runningDotSize, tier.closeBadgeSize
            )
        }
        // 三档单调缩放：大档角标 / 热区不小于小档。
        XCTAssertLessThan(
            AppCard.IconSize.small.closeBadgeSize,
            AppCard.IconSize.large.closeBadgeSize
        )
        XCTAssertLessThan(
            AppCard.IconSize.small.closeBadgeHitSize,
            AppCard.IconSize.large.closeBadgeHitSize
        )
    }

    // MARK: - 关闭计划（纯逻辑）

    func testContainersToCloseCoversAllGuestContainers() {
        let info = GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: false,
            containers: [
                GuestMenuContainer(id: "c1", name: "One", isShared: false),
                GuestMenuContainer(id: "c2", name: "Two", isShared: false),
            ]
        )
        XCTAssertEqual(
            HomeViewModel.containersToClose(info: info),
            ["c1", "c2"]
        )
        XCTAssertEqual(
            HomeViewModel.containersToClose(info: nil), []
        )
    }

    func testCloseSuccessDecision() {
        // 注册容器全部真停才成功；运行时状态清不清不
        // 影响舞台口径（舞台客人本就可能不在运行时表）。
        XCTAssertTrue(HomeViewModel.closeSucceeded(
            registeredContainers: ["c1"],
            stoppedContainers: ["c1"], runtimeTerminated: false
        ))
        XCTAssertTrue(HomeViewModel.closeSucceeded(
            registeredContainers: ["c1", "c2"],
            stoppedContainers: ["c2", "c1"], runtimeTerminated: true
        ))
        // 假关闭防线：注册了但没真停，只清运行时状态
        // 不算成功，角标必须保留。
        XCTAssertFalse(HomeViewModel.closeSucceeded(
            registeredContainers: ["c1"],
            stoppedContainers: [], runtimeTerminated: true
        ))
        XCTAssertFalse(HomeViewModel.closeSucceeded(
            registeredContainers: ["c1", "c2"],
            stoppedContainers: ["c1"], runtimeTerminated: true
        ))
        // 无注册容器（角标过期 / 经典模式）：运行时
        // 状态清了才算成功。
        XCTAssertTrue(HomeViewModel.closeSucceeded(
            registeredContainers: [],
            stoppedContainers: [], runtimeTerminated: true
        ))
        XCTAssertFalse(HomeViewModel.closeSucceeded(
            registeredContainers: [],
            stoppedContainers: [], runtimeTerminated: false
        ))
    }

    // MARK: - 关闭接线

    private func makeViewModel() -> (HomeViewModel, () -> Void) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let configuration = Configuration(
            standard: suite, appGroup: suite
        )
        return (
            HomeViewModel(configuration: configuration),
            {
                UserDefaults(suiteName: suiteName)?
                    .removePersistentDomain(forName: suiteName)
            }
        )
    }

    private func makeApp() -> InstalledAppListItem {
        InstalledAppListItem(
            id: "com.example.running", name: "Guest",
            version: "1.0", expirationDate: nil,
            isActive: true, target: "guest"
        )
    }

    @MainActor
    func testCloseRunningGuestStopsStageAndClearsRunning() async {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let (viewModel, cleanup) = makeViewModel()
        defer { cleanup() }
        let app = makeApp()
        viewModel.guestMenuInfo[app.id] = GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: false,
            containers: [
                GuestMenuContainer(
                    id: "RUN-CLOSE", name: "Main", isShared: false
                ),
                GuestMenuContainer(
                    id: "IDLE-CLOSE", name: "Alt", isShared: false
                ),
            ]
        )
        MultitaskManager.registerMultitaskContainer(
            container: "RUN-CLOSE"
        )
        // 模拟虚拟宿主真关：closeWindow 杀进程后退出
        // 清理注销容器（terminateApps 只认注销为真停）。
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        viewModel.refreshRunningContainers()
        XCTAssertTrue(viewModel.isRunning(app))

        let runtime = FakeCloseRuntimeService()
        await viewModel.closeRunningGuest(
            app, runtimeService: runtime
        )

        // 舞台容器注销、运行时状态清除、运行集合即时
        // 刷新（呼吸灯与角标随 isRunning 变 false 消失），
        // 无错误弹窗，关闭门复位。
        XCTAssertFalse(
            MultitaskManager.isUsing(container: "RUN-CLOSE")
        )
        XCTAssertEqual(
            runtime.terminatedBundleIDs, ["com.example.running"]
        )
        XCTAssertFalse(viewModel.isRunning(app))
        XCTAssertNil(viewModel.actionError)
        XCTAssertTrue(viewModel.closingGuestIDs.isEmpty)
    }

    @MainActor
    func testCloseWithNothingRunningReportsError() async {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let (viewModel, cleanup) = makeViewModel()
        defer { cleanup() }
        let app = makeApp()
        viewModel.guestMenuInfo[app.id] = GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: false,
            containers: [
                GuestMenuContainer(
                    id: "IDLE-ONLY", name: "Main", isShared: false
                ),
            ]
        )
        // 角标过期：容器未在舞台、运行时也报未运行，
        // 必须如实弹窗，不静默假装已关闭。
        let runtime = FakeCloseRuntimeService()
        runtime.terminateError = AppError.runtime(
            reason: "not running"
        )
        await viewModel.closeRunningGuest(
            app, runtimeService: runtime
        )
        XCTAssertNotNil(viewModel.actionError)
        XCTAssertTrue(
            viewModel.actionError?.contains("Guest") ?? false
        )
        XCTAssertTrue(viewModel.closingGuestIDs.isEmpty)
    }

    @MainActor
    func testCloseWithNoHostWindowKeepsBadgeAndReportsError() async {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let (viewModel, cleanup) = makeViewModel()
        defer { cleanup() }
        let app = makeApp()
        viewModel.guestMenuInfo[app.id] = GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: false,
            containers: [
                GuestMenuContainer(
                    id: "ORPHAN-CLOSE", name: "Main", isShared: false
                ),
            ]
        )
        MultitaskManager.registerMultitaskContainer(
            container: "ORPHAN-CLOSE"
        )
        // 注册了但虚拟 / 原生宿主都不存在：关不掉就如实
        // 失败——不注销、不清运行时状态、角标保留。
        MultitaskManager.virtualWindowCloserOverride = { _ in false }
        MultitaskManager.nativeWindowCloserOverride = { _ in false }
        viewModel.refreshRunningContainers()
        XCTAssertTrue(viewModel.isRunning(app))

        let runtime = FakeCloseRuntimeService()
        await viewModel.closeRunningGuest(
            app, runtimeService: runtime
        )

        XCTAssertTrue(
            MultitaskManager.isUsing(container: "ORPHAN-CLOSE")
        )
        XCTAssertTrue(viewModel.isRunning(app))
        XCTAssertTrue(runtime.terminatedBundleIDs.isEmpty)
        XCTAssertNotNil(viewModel.actionError)
        XCTAssertTrue(viewModel.closingGuestIDs.isEmpty)
    }
}

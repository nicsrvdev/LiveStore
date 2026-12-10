// HiddenAppsAuthTests.swift — LiveStore P8-018
//
// 覆盖：三击显示隐藏应用的设备主人验证门——成功显示、
// 失败不显示、取消不显示、隐藏免验证、再次显示重新
// 验证；锁定应用启动门（未解锁验证、已解锁免重复验证）；
// 首页底部计数口径（未解锁隐藏不计、解锁计入、重新隐藏
// 不计，srv 2026-12-10）；客人设置改隐藏后首页即时
// 联动（广播就地更新列表与计数，隐藏 / 取消隐藏
// 双向，1.0(20) 真机回归）。
// 认证器注入假实现，不触真 LAContext。

import Combine
import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class FakeAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [DeviceOwnerAuthResult]
    private(set) var callCount = 0

    init(_ results: [DeviceOwnerAuthResult]) {
        self.results = results
    }

    func authenticate(reason: String) async -> DeviceOwnerAuthResult {
        lock.withLock {
            callCount += 1
            return results.isEmpty ? .cancelled : results.removeFirst()
        }
    }
}

private final class FakeRuntimeService: RuntimeService, @unchecked Sendable {
    private(set) var launchedBundleIDs: [String] = []

    func launchGuest(bundleID: String) async throws {
        launchedBundleIDs.append(bundleID)
    }

    private(set) var launchedModes: [GuestLaunchMode] = []
    func launchGuest(bundleID: String, mode: GuestLaunchMode) async throws {
        launchedBundleIDs.append(bundleID)
        launchedModes.append(mode)
    }

    private(set) var forceResignedBundleIDs: [String] = []
    func forceResignGuest(bundleID: String) async throws {
        forceResignedBundleIDs.append(bundleID)
    }

    func terminateGuest(bundleID: String) async throws {}

    func guestState(bundleID: String) async throws -> ContainerState { .notRunning }

    func listGuests() async throws -> [GuestApp] { [] }
}

final class HiddenAppsAuthTests: XCTestCase {

    private func makeViewModel(
        _ authenticator: FakeAuthenticator
    ) -> (HomeViewModel, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        let configuration = Configuration(standard: suite, appGroup: suite)
        return (
            HomeViewModel(configuration: configuration, authenticator: authenticator),
            suiteName
        )
    }

    private func item(
        _ id: String, hidden: Bool = false
    ) -> InstalledAppListItem {
        InstalledAppListItem(
            id: id, name: id, version: "1.0",
            expirationDate: nil, isActive: true, target: "guest",
            isHidden: hidden
        )
    }

    private func lockedApp() -> InstalledAppListItem {
        InstalledAppListItem(
            id: "com.example.locked", name: "Locked", version: "1.0",
            expirationDate: nil, isActive: true, target: "guest",
            isHidden: false, isLocked: true
        )
    }

    // MARK: - 三击显隐

    @MainActor
    func testShowHiddenAppsAfterSuccessfulAuthentication() async {
        let authenticator = FakeAuthenticator([.authenticated])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(viewModel.showHiddenApps)
        await viewModel.toggleHiddenAppsVisibility()

        XCTAssertTrue(viewModel.showHiddenApps)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertNil(viewModel.actionError)
    }

    @MainActor
    func testFailedAuthenticationKeepsHiddenAppsHiddenWithFeedback() async {
        let authenticator = FakeAuthenticator([.failed("no match")])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        await viewModel.toggleHiddenAppsVisibility()

        XCTAssertFalse(viewModel.showHiddenApps)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertNotNil(viewModel.actionError)
        XCTAssertTrue(viewModel.actionError?.contains("no match") ?? false)
    }

    @MainActor
    func testCancelledAuthenticationKeepsHiddenAppsHiddenWithFeedback() async {
        let authenticator = FakeAuthenticator([.cancelled])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        await viewModel.toggleHiddenAppsVisibility()

        XCTAssertFalse(viewModel.showHiddenApps)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertNotNil(viewModel.actionError)
    }

    @MainActor
    func testHidingAgainNeedsNoAuthenticationAndReshowReauthenticates() async {
        let authenticator = FakeAuthenticator([.authenticated, .cancelled])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        await viewModel.toggleHiddenAppsVisibility()
        XCTAssertTrue(viewModel.showHiddenApps)

        // 再次三击隐藏：免验证。
        await viewModel.toggleHiddenAppsVisibility()
        XCTAssertFalse(viewModel.showHiddenApps)
        XCTAssertEqual(authenticator.callCount, 1)

        // 再次显示：重新验证，取消则保持隐藏。
        await viewModel.toggleHiddenAppsVisibility()
        XCTAssertFalse(viewModel.showHiddenApps)
        XCTAssertEqual(authenticator.callCount, 2)
    }

    // MARK: - 锁定应用启动

    @MainActor
    func testLockedAppLaunchBlockedWhenAuthenticationCancelled() async {
        let authenticator = FakeAuthenticator([.cancelled])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let runtime = FakeRuntimeService()

        await viewModel.launch(lockedApp(), runtimeService: runtime)

        XCTAssertTrue(runtime.launchedBundleIDs.isEmpty)
        XCTAssertNotNil(viewModel.actionError)
    }

    @MainActor
    func testLockedAppLaunchAfterAuthenticationUnlocksHiddenApps() async {
        let authenticator = FakeAuthenticator([.authenticated])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let runtime = FakeRuntimeService()

        await viewModel.launch(lockedApp(), runtimeService: runtime)

        XCTAssertEqual(runtime.launchedBundleIDs, ["com.example.locked"])
        // 与原版全局解锁一致：验证成功后隐藏应用亦解锁，
        // 后续锁定启动不再重复验证。
        XCTAssertTrue(viewModel.showHiddenApps)
        await viewModel.launch(lockedApp(), runtimeService: runtime)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertEqual(runtime.launchedBundleIDs.count, 2)
    }

    // MARK: - 首页底部计数口径（srv 2026-12-10）

    func testBottomCountWithoutHiddenAppsCountsAll() {
        let apps = [item("com.example.a"), item("com.example.b")]
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: false), 2)
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: true), 2)
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: [], showHiddenApps: false), 0)
    }

    func testBottomCountExcludesHiddenAppsWhileLocked() {
        let apps = [
            item("com.example.a"),
            item("com.example.b"),
            item("com.example.h1", hidden: true),
            item("com.example.h2", hidden: true),
        ]
        // 有隐藏未解锁：只计可见应用，不计隐藏应用。
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: false), 2)
        // 全部隐藏且未解锁：计数为 0。
        XCTAssertEqual(
            HomeViewModel.bottomCount(
                apps: [item("com.example.h1", hidden: true)],
                showHiddenApps: false
            ),
            0)
    }

    func testBottomCountIncludesHiddenAppsAfterUnlock() {
        let apps = [
            item("com.example.a"),
            item("com.example.h1", hidden: true),
        ]
        // 已解锁显示：隐藏应用计入。
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: true), 2)
    }

    func testBottomCountExcludesHiddenAppsAfterRehiding() {
        let apps = [
            item("com.example.a"),
            item("com.example.h1", hidden: true),
        ]
        // 解锁计入 → 重新隐藏后不计（同一列表状态往返）。
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: true), 2)
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: false), 1)
    }

    @MainActor
    func testViewModelBottomCountFollowsHiddenVisibilityToggle() async {
        let authenticator = FakeAuthenticator([.authenticated])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        viewModel.apps = [
            item("com.example.a"),
            item("com.example.h1", hidden: true),
        ]

        // 未解锁：隐藏不计；搜索不影响计数。
        XCTAssertEqual(viewModel.bottomCount, 1)
        viewModel.searchText = "no-match"
        XCTAssertEqual(viewModel.bottomCount, 1)
        viewModel.searchText = ""

        // 三击解锁显示：计入隐藏应用。
        await viewModel.toggleHiddenAppsVisibility()
        XCTAssertTrue(viewModel.showHiddenApps)
        XCTAssertEqual(viewModel.bottomCount, 2)

        // 再三击重新隐藏：不计。
        await viewModel.toggleHiddenAppsVisibility()
        XCTAssertFalse(viewModel.showHiddenApps)
        XCTAssertEqual(viewModel.bottomCount, 1)
    }

    // MARK: - 客人设置隐藏变更即时联动首页（1.0(20) 回归）

    func testApplyingGuestHiddenChangeHidesAndUnhidesOnlyTarget() {
        let apps = [
            item("com.example.a"),
            item("com.example.b"),
            item("com.example.h1", hidden: true),
        ]

        // 隐藏：只改目标行，其余行与顺序不动。
        let hidden = HomeViewModel.applyingGuestHiddenChange(
            apps, bundleID: "com.example.b", hidden: true
        )
        XCTAssertEqual(hidden.map(\.id), apps.map(\.id))
        XCTAssertEqual(hidden.map(\.isHidden), [false, true, true])

        // 取消隐藏：目标行恢复可见。
        let unhidden = HomeViewModel.applyingGuestHiddenChange(
            hidden, bundleID: "com.example.h1", hidden: false
        )
        XCTAssertEqual(unhidden.map(\.isHidden), [false, true, false])

        // 目标不在列表 / 值未变：原样返回。
        XCTAssertEqual(
            HomeViewModel.applyingGuestHiddenChange(
                apps, bundleID: "com.example.missing", hidden: true
            ),
            apps
        )
        XCTAssertEqual(
            HomeViewModel.applyingGuestHiddenChange(
                apps, bundleID: "com.example.a", hidden: false
            ),
            apps
        )
    }

    func testGuestHiddenChangePayloadRoundTripAndRejectsMalformed() {
        let notification = Notification(
            name: .guestAppHiddenDidChange,
            object: nil,
            userInfo: [
                GuestAppHiddenChange.bundleIDKey: "com.example.b",
                GuestAppHiddenChange.hiddenKey: true,
            ]
        )
        let parsed = GuestAppHiddenChange.parse(notification)
        XCTAssertEqual(parsed?.bundleID, "com.example.b")
        XCTAssertEqual(parsed?.hidden, true)

        XCTAssertNil(GuestAppHiddenChange.parse(Notification(
            name: .guestAppHiddenDidChange, object: nil, userInfo: nil
        )))
        XCTAssertNil(GuestAppHiddenChange.parse(Notification(
            name: .guestAppHiddenDidChange,
            object: nil,
            userInfo: [GuestAppHiddenChange.bundleIDKey: ""]
        )))
    }

    /// 设置页广播隐藏变更后，首页列表与计数立即联动
    /// （不等重载 / 切后台）：隐藏即消失且计数减一，
    /// 取消隐藏即出现且计数加一。
    @MainActor
    func testGuestHiddenChangeBroadcastUpdatesHomeListAndCount() async {
        let authenticator = FakeAuthenticator([])
        let (viewModel, suiteName) = makeViewModel(authenticator)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        viewModel.apps = [
            item("com.example.a"),
            item("com.example.b"),
        ]
        XCTAssertEqual(viewModel.filteredApps.map(\.id),
                       ["com.example.a", "com.example.b"])
        XCTAssertEqual(viewModel.bottomCount, 2)

        // 隐藏 b：广播后列表只剩 a，计数同步为 1。
        var cancellables: Set<AnyCancellable> = []
        let hiddenApplied = expectation(description: "hide applied")
        viewModel.$apps
            .dropFirst()
            .sink { apps in
                if apps.first(where: { $0.id == "com.example.b" })?
                    .isHidden == true {
                    hiddenApplied.fulfill()
                }
            }
            .store(in: &cancellables)
        GuestAppHiddenChange.post(
            bundleID: "com.example.b", hidden: true
        )
        await fulfillment(of: [hiddenApplied], timeout: 5)
        XCTAssertEqual(viewModel.filteredApps.map(\.id),
                       ["com.example.a"])
        XCTAssertEqual(viewModel.bottomCount, 1)

        // 取消隐藏 b：广播后 b 立即出现，计数同步为 2。
        let unhiddenApplied = expectation(description: "unhide applied")
        viewModel.$apps
            .dropFirst()
            .sink { apps in
                if apps.first(where: { $0.id == "com.example.b" })?
                    .isHidden == false {
                    unhiddenApplied.fulfill()
                }
            }
            .store(in: &cancellables)
        GuestAppHiddenChange.post(
            bundleID: "com.example.b", hidden: false
        )
        await fulfillment(of: [unhiddenApplied], timeout: 5)
        XCTAssertEqual(viewModel.filteredApps.map(\.id),
                       ["com.example.a", "com.example.b"])
        XCTAssertEqual(viewModel.bottomCount, 2)
    }
}

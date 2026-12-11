// SourceRowStateTests.swift — LiveStore P8-061
//
// 覆盖：行状态五态优先级、已装记录匹配（复用
// SourceBundleIDMatcher：团队后缀剥离、强胜弱、已知扩展
// 后缀不剥、客人/侧载双记录时优先客人）、打开器分流
// （客人走舞台、侧载走 workspace 桥接且用重签 ID、桥接
// 失败抛错）、Store 已装查询与重算缓存一致、ViewModel
// 行状态与打开动作。打开器桥接走注入闭包，单测不调真实
// workspace；网络 / 数据库均不真碰。

import Foundation
import XCTest

@testable import LiveStore

@MainActor
final class SourceRowStateTests: XCTestCase {

    private var tempDirectories: [URL] = []

    override func tearDown() {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    // MARK: - 桩

    private final class FakeRuntimeService: RuntimeService, @unchecked Sendable {
        private(set) var launchedBundleIDs: [String] = []
        private(set) var launchedModes: [GuestLaunchMode] = []

        func launchGuest(bundleID: String) async throws {
            launchedBundleIDs.append(bundleID)
        }

        func launchGuest(bundleID: String, mode: GuestLaunchMode) async throws {
            launchedBundleIDs.append(bundleID)
            launchedModes.append(mode)
        }

        func forceResignGuest(bundleID: String) async throws {}
        func terminateGuest(bundleID: String) async throws {}
        func guestState(bundleID: String) async throws -> ContainerState { .notRunning }
        func listGuests() async throws -> [GuestApp] { [] }
    }

    private final class FakeOpener: InstalledAppOpener, @unchecked Sendable {
        var calls: [(bundleIdentifier: String, target: InstallationTarget)] = []
        var error: Error?
        private let expectation: XCTestExpectation?

        init(expectation: XCTestExpectation? = nil) {
            self.expectation = expectation
        }

        func openApp(bundleIdentifier: String, target: InstallationTarget) async throws {
            calls.append((bundleIdentifier, target))
            expectation?.fulfill()
            if let error { throw error }
        }
    }

    // MARK: - 工厂

    private func makePersistence() -> SourcePersistence {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-row-state-tests-\(UUID().uuidString)")
        tempDirectories.append(directory)
        return SourcePersistence(
            fileURL: directory.appendingPathComponent("sources.json")
        )
    }

    private func makeStore(
        installed: [InstalledAppVersion] = []
    ) -> SourceManagerStoreImpl {
        SourceManagerStoreImpl(
            persistence: makePersistence(),
            configuration: Configuration(),
            database: nil,
            installedVersionsProvider: { installed }
        )
    }

    private func makeUpdate(
        bundleIdentifier: String = "com.example.app",
        installedTarget: InstallationTarget? = .guest
    ) -> SourceAppUpdate {
        SourceAppUpdate(
            bundleIdentifier: bundleIdentifier,
            installedBundleIdentifier: bundleIdentifier,
            installedTarget: installedTarget,
            appName: "Example",
            installedVersion: "1.0",
            latestVersion: "2.0",
            downloadURL: URL(string: "https://example.com/app-2.0.ipa")!,
            sourceID: "example.com/apps.json",
            sourceName: "Example Source"
        )
    }

    private func installed(
        _ bundleIdentifier: String,
        target: InstallationTarget? = nil,
        original: String? = nil
    ) -> InstalledAppVersion {
        InstalledAppVersion(
            bundleIdentifier: bundleIdentifier,
            originalBundleIdentifier: original,
            target: target,
            version: "1.0"
        )
    }

    // MARK: - resolver 五态优先级

    func testResolveQueuedBeatsInstalling() {
        let state = SourceRowStateResolver.resolve(
            installed: installed("com.example.app", target: .guest),
            update: makeUpdate(),
            installing: true,
            queued: true
        )
        XCTAssertEqual(state, .queued)
    }

    func testResolveInstallingBeatsUpdate() {
        let state = SourceRowStateResolver.resolve(
            installed: installed("com.example.app", target: .guest),
            update: makeUpdate(),
            installing: true,
            queued: false
        )
        XCTAssertEqual(state, .installing)
    }

    func testResolveUpdateBeatsInstalled() {
        let state = SourceRowStateResolver.resolve(
            installed: installed("com.example.app", target: .guest),
            update: makeUpdate(),
            installing: false,
            queued: false
        )
        XCTAssertEqual(state, .updateAvailable(makeUpdate()))
    }

    func testResolveInstalledWithoutUpdate() {
        let record = installed("com.example.app", target: .guest)
        let state = SourceRowStateResolver.resolve(
            installed: record,
            update: nil,
            installing: false,
            queued: false
        )
        XCTAssertEqual(state, .installed(record))
    }

    func testResolveNotInstalled() {
        let state = SourceRowStateResolver.resolve(
            installed: nil,
            update: nil,
            installing: false,
            queued: false
        )
        XCTAssertEqual(state, .notInstalled)
    }

    // MARK: - installedRecord 匹配

    func testInstalledRecordStripsTeamSuffix() {
        let record = installed("com.example.app.ABCDEFGHIJ", target: .sideloaded)
        let found = SourceRowStateResolver.installedRecord(
            for: "com.example.app", in: [record]
        )
        XCTAssertEqual(found, record)
    }

    func testInstalledRecordStrongBeatsWeak() {
        // 弱匹配：另一应用的原始 ID 末段恰为 10 位，剥后缀后
        // 形似源应用；强匹配（精确）存在时弱匹配必须让位。
        let weak = installed("com.example.abcdefghij", target: .sideloaded)
        let exact = installed("com.example", target: .guest)
        let found = SourceRowStateResolver.installedRecord(
            for: "com.example", in: [weak, exact]
        )
        XCTAssertEqual(found, exact)
    }

    func testInstalledRecordWeakMatchesWhenNoStrongExists() {
        // 无强匹配时弱匹配仍是合法的重签记录（更新检测同口径）。
        let weak = installed("com.example.app.ABCDEFGHIJ", target: .sideloaded)
        let found = SourceRowStateResolver.installedRecord(
            for: "com.example.app", in: [weak]
        )
        XCTAssertEqual(found, weak)
    }

    func testInstalledRecordDoesNotStripKnownExtensionSuffix() {
        // livewidget 恰 10 位，但是已知扩展后缀，不当团队 ID 剥。
        let extensionRecord = installed(
            "com.example.app.livewidget", target: .sideloaded
        )
        let found = SourceRowStateResolver.installedRecord(
            for: "com.example.app", in: [extensionRecord]
        )
        XCTAssertNil(found)
    }

    func testInstalledRecordPrefersGuestOverSideloadedAtSameStrength() {
        // 两条记录同为强匹配（侧载版以原始 ID 权威映射），
        // 无论列表顺序如何都优先客人版。
        let sideloaded = installed(
            "com.example.app.ABCDEFGHIJ",
            target: .sideloaded,
            original: "com.example.app"
        )
        let guest = installed("com.example.app", target: .guest)
        XCTAssertEqual(
            SourceRowStateResolver.installedRecord(
                for: "com.example.app", in: [sideloaded, guest]
            ),
            guest
        )
        XCTAssertEqual(
            SourceRowStateResolver.installedRecord(
                for: "com.example.app", in: [guest, sideloaded]
            ),
            guest
        )
    }

    func testInstalledRecordReturnsNilWhenNothingMatches() {
        let found = SourceRowStateResolver.installedRecord(
            for: "com.example.app",
            in: [installed("com.other.app", target: .guest)]
        )
        XCTAssertNil(found)
    }

    // MARK: - 打开器分流

    func testOpenerOpensGuestViaLaunchGuest() async throws {
        let runtime = FakeRuntimeService()
        var bridged: [String] = []
        let opener = DefaultInstalledAppOpener(
            runtimeService: runtime,
            workspaceOpener: { bundleID in bridged.append(bundleID); return true }
        )
        try await opener.openApp(bundleIdentifier: "com.example.app", target: .guest)
        XCTAssertEqual(runtime.launchedBundleIDs, ["com.example.app"])
        XCTAssertTrue(bridged.isEmpty)
    }

    func testOpenerOpensSideloadedViaWorkspaceWithResignedID() async throws {
        let runtime = FakeRuntimeService()
        var bridged: [String] = []
        let opener = DefaultInstalledAppOpener(
            runtimeService: runtime,
            workspaceOpener: { bundleID in bridged.append(bundleID); return true }
        )
        try await opener.openApp(
            bundleIdentifier: "com.example.app.ABCDEFGHIJ",
            target: .sideloaded
        )
        XCTAssertTrue(runtime.launchedBundleIDs.isEmpty)
        // 侧载打开用的是重签后的真实 ID，不是源原始 ID。
        XCTAssertEqual(bridged, ["com.example.app.ABCDEFGHIJ"])
    }

    func testOpenerThrowsWhenWorkspaceReturnsFalse() async throws {
        let opener = DefaultInstalledAppOpener(
            runtimeService: FakeRuntimeService(),
            workspaceOpener: { _ in false }
        )
        do {
            try await opener.openApp(
                bundleIdentifier: "com.example.app.ABCDEFGHIJ",
                target: .sideloaded
            )
            XCTFail("桥接返回 false 时应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
            XCTAssertTrue(error.message.contains("com.example.app.ABCDEFGHIJ"))
        } catch {
            XCTFail("应抛 AppError，实际 \(error)")
        }
    }

    // MARK: - Store 查询与重算缓存

    func testStoreInstalledVersionMatchesRecomputedCache() async {
        let guest = installed("com.example.app", target: .guest)
        let store = makeStore(installed: [guest])
        // 重算前缓存为空，查不到。
        XCTAssertNil(store.installedVersion(forBundleIdentifier: "com.example.app"))
        await store.recomputeUpdates()
        XCTAssertEqual(
            store.cachedInstalledVersions,
            [guest]
        )
        XCTAssertEqual(
            store.installedVersion(forBundleIdentifier: "com.example.app"),
            guest
        )
        XCTAssertNil(
            store.installedVersion(forBundleIdentifier: "com.other.app")
        )
    }

    // MARK: - ViewModel 行状态与打开

    func testViewModelRowStateInstalledAndNotInstalled() async {
        let guest = installed("com.example.app", target: .guest)
        let store = makeStore(installed: [guest])
        await store.recomputeUpdates()
        let viewModel = SourceManagerViewModel(store: store)
        XCTAssertEqual(
            viewModel.rowState(forBundleIdentifier: "com.example.app"),
            .installed(guest)
        )
        XCTAssertEqual(
            viewModel.rowState(forBundleIdentifier: "com.other.app"),
            .notInstalled
        )
    }

    func testViewModelRowStateQueuedBeatsInstalled() async {
        let guest = installed("com.example.app", target: .guest)
        let store = makeStore(installed: [guest])
        await store.recomputeUpdates()
        let viewModel = SourceManagerViewModel(store: store)
        viewModel.updateQueuedBundleIdentifiers(["com.example.app"])
        XCTAssertEqual(
            viewModel.rowState(forBundleIdentifier: "com.example.app"),
            .queued
        )
    }

    func testViewModelOpenInstalledAppDispatchesByTarget() async throws {
        let sideloaded = installed(
            "com.example.app.ABCDEFGHIJ", target: .sideloaded
        )
        let store = makeStore(installed: [sideloaded])
        await store.recomputeUpdates()
        let opened = expectation(description: "opener called")
        let opener = FakeOpener(expectation: opened)
        let viewModel = SourceManagerViewModel(store: store, appOpener: opener)
        viewModel.openInstalledApp(bundleIdentifier: "com.example.app")
        await fulfillment(of: [opened], timeout: 5)
        XCTAssertEqual(opener.calls.count, 1)
        // 侧载打开用重签 ID，不用源原始 ID。
        XCTAssertEqual(opener.calls.first?.bundleIdentifier, "com.example.app.ABCDEFGHIJ")
        XCTAssertEqual(opener.calls.first?.target, .sideloaded)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testViewModelOpenInstalledAppWithoutOpenerReportsError() async throws {
        let guest = installed("com.example.app", target: .guest)
        let store = makeStore(installed: [guest])
        await store.recomputeUpdates()
        let viewModel = SourceManagerViewModel(store: store, appOpener: nil)
        viewModel.openInstalledApp(bundleIdentifier: "com.example.app")
        try await waitForErrorMessage(in: viewModel)
        XCTAssertNotNil(viewModel.errorMessage)
    }

    func testViewModelOpenNotInstalledReportsError() async throws {
        let store = makeStore(installed: [])
        await store.recomputeUpdates()
        let opener = FakeOpener()
        let viewModel = SourceManagerViewModel(store: store, appOpener: opener)
        viewModel.openInstalledApp(bundleIdentifier: "com.example.app")
        try await waitForErrorMessage(in: viewModel)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(opener.calls.isEmpty)
    }

    private func waitForErrorMessage(
        in viewModel: SourceManagerViewModel
    ) async throws {
        for _ in 0..<50 {
            if viewModel.errorMessage != nil { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("errorMessage 未在 5 秒内出现")
    }
}

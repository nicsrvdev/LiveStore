// RuntimeManagerStoreTests.swift — LiveStore Phase 3 Wave 8
//
// RuntimeManagerStoreImpl tests: action delegation + snapshot refresh +
// the startup `selected` entry branch. All fixtures live under a temporary
// directory with a test UserDefaults suite; the real Documents folder is
// never touched. No Keychain, no network, no device calls.

import Foundation
import XCTest
@testable import LiveStore

@MainActor
final class RuntimeManagerStoreTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!
    private var testDefaults: UserDefaults!
    private var appState: AppState!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreRuntimeManagerTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        try! FileManager.default.createDirectory(at: paths.docRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: paths.groupRoot!, withIntermediateDirectories: true)
        testDefaults = UserDefaults(suiteName: "LiveStoreRuntimeManagerTests")!
        testDefaults.removePersistentDomain(forName: "LiveStoreRuntimeManagerTests")
        appState = AppState()
    }

    override func tearDown() {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        testDefaults?.removePersistentDomain(forName: "LiveStoreRuntimeManagerTests")
        tempRoot = nil
        paths = nil
        testDefaults = nil
        appState = nil
        super.tearDown()
    }

    // MARK: - Stubs

    private final class StubRuntimeService: RuntimeService, @unchecked Sendable {
        var guests: [GuestApp] = []
        var launched: [String] = []
        var terminated: [String] = []
        var launchError: (any Error)?

        func launchGuest(bundleID: String) async throws {
            launched.append(bundleID)
            if let launchError { throw launchError }
        }

        var launchedModes: [GuestLaunchMode] = []
        func launchGuest(bundleID: String, mode: GuestLaunchMode) async throws {
            launched.append(bundleID)
            launchedModes.append(mode)
            if let launchError { throw launchError }
        }

        var forceResigned: [String] = []
        func forceResignGuest(bundleID: String) async throws {
            forceResigned.append(bundleID)
            if let launchError { throw launchError }
        }

        func terminateGuest(bundleID: String) async throws {
            terminated.append(bundleID)
        }

        func guestState(bundleID: String) async throws -> ContainerState {
            .notRunning
        }

        func listGuests() async throws -> [GuestApp] {
            guests
        }
    }

    private final class StubMultitaskService: MultitaskService, @unchecked Sendable {
        var mode: MultitaskWindowMode = .virtual
        var multitasking = false

        var windowMode: MultitaskWindowMode { get async { mode } }

        func setWindowMode(_ mode: MultitaskWindowMode) async throws {
            self.mode = mode
        }

        func isMultitasking() async -> Bool {
            multitasking
        }

        func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool {
            false
        }

        func openAppOnStage(bundleID: String) async throws {}

        func closeAppOnStage(bundleID: String) async throws {}
    }

    private final class StubJITService: JITService, @unchecked Sendable {
        var enabled: [(bundleID: String, tool: JITTool)] = []

        func enableJIT(bundleID: String, tool: JITTool) async throws {
            enabled.append((bundleID, tool))
        }

        func jitStatus(bundleID: String) async throws -> JITStatus {
            JITStatus(isEnabled: false, tool: .disabled)
        }

        func disableJIT(bundleID: String) async throws {}
    }

    // MARK: - Fixtures

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
    }

    private func makeGuest(bundleID: String = "com.example.guest") throws {
        let bundlePath = paths.bundlePath.appendingPathComponent("Guest.app", isDirectory: true)
        try writePlist(
            ["CFBundleIdentifier": bundleID, "CFBundleDisplayName": "Guest"],
            to: bundlePath.appendingPathComponent("Info.plist")
        )
        try writePlist(
            ["LCBundleIdentifier": bundleID],
            to: bundlePath.appendingPathComponent("LCAppInfo.plist")
        )
    }

    private func makeStore(
        runtime: StubRuntimeService = StubRuntimeService(),
        multitask: StubMultitaskService = StubMultitaskService(),
        jit: StubJITService = StubJITService()
    ) -> (RuntimeManagerStoreImpl, StubRuntimeService, StubMultitaskService, StubJITService) {
        let store = RuntimeManagerStoreImpl(
            runtimeService: runtime,
            multitaskService: multitask,
            jitService: jit,
            launchEntry: GuestLaunchEntry(defaults: testDefaults, paths: paths),
            paths: paths,
            appState: appState
        )
        return (store, runtime, multitask, jit)
    }

    // MARK: - Delegation + snapshot

    func testLaunchGuestDelegatesAndRefreshesSnapshot() async throws {
        let (store, runtime, _, _) = makeStore()
        runtime.guests = [GuestApp(id: "com.example.guest", state: .running)]
        try await store.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(runtime.launched, ["com.example.guest"])
        XCTAssertEqual(store.snapshot.guestApps.map(\.id), ["com.example.guest"])
        XCTAssertEqual(store.snapshot.guestApps.first?.state, .running)
    }

    func testTerminateGuestDelegatesAndRefreshesSnapshot() async throws {
        let (store, runtime, _, _) = makeStore()
        runtime.guests = []
        try await store.terminateGuest(bundleID: "com.example.guest")
        XCTAssertEqual(runtime.terminated, ["com.example.guest"])
        XCTAssertTrue(store.snapshot.guestApps.isEmpty)
    }

    func testSetWindowModeDelegatesAndRefreshesSnapshot() async throws {
        let (store, _, multitask, _) = makeStore()
        try await store.setWindowMode(.native)
        XCTAssertEqual(multitask.mode, .native)
        XCTAssertEqual(store.snapshot.windowMode, .native)
    }

    func testEnableJITDelegates() async throws {
        let (store, _, _, jit) = makeStore()
        try await store.enableJIT(bundleID: "com.example.guest", tool: .remoteServer)
        XCTAssertEqual(jit.enabled.count, 1)
        XCTAssertEqual(jit.enabled.first?.bundleID, "com.example.guest")
        XCTAssertEqual(jit.enabled.first?.tool, .remoteServer)
    }

    // MARK: - Launch entry branch

    func testHandleLaunchEntryWithNoSelectionIsNoop() async {
        let (store, runtime, _, _) = makeStore()
        await store.handleLaunchEntry()
        XCTAssertTrue(runtime.launched.isEmpty)
        XCTAssertNil(appState.lastLaunchError)
    }

    func testHandleLaunchEntryWithStaleSelectionRecordsErrorAndClears() async throws {
        let (store, runtime, _, _) = makeStore()
        GuestLaunchEntry(defaults: testDefaults, paths: paths)
            .write(relativeBundlePath: "Missing.app", containerFolderName: nil)
        await store.handleLaunchEntry()
        XCTAssertTrue(runtime.launched.isEmpty)
        XCTAssertNotNil(appState.lastLaunchError)
        XCTAssertNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).selectedRelativePath)
    }

    func testHandleLaunchEntryWithValidSelectionLaunchesAndKeepsRecord() async throws {
        let (store, runtime, _, _) = makeStore()
        try makeGuest(bundleID: "com.example.guest")
        GuestLaunchEntry(defaults: testDefaults, paths: paths)
            .write(relativeBundlePath: "Guest.app", containerFolderName: nil)
        await store.handleLaunchEntry()
        XCTAssertEqual(runtime.launched, ["com.example.guest"])
        XCTAssertNil(appState.lastLaunchError)
        XCTAssertEqual(
            GuestLaunchEntry(defaults: testDefaults, paths: paths).selectedRelativePath,
            "Guest.app"
        )
    }

    func testHandleLaunchEntryWithFailedLaunchRecordsErrorAndClears() async throws {
        let runtime = StubRuntimeService()
        runtime.launchError = AppError.runtime(reason: "test launch failure")
        let (store, _, _, _) = makeStore(runtime: runtime)
        try makeGuest(bundleID: "com.example.guest")
        GuestLaunchEntry(defaults: testDefaults, paths: paths)
            .write(relativeBundlePath: "Guest.app", containerFolderName: nil)
        await store.handleLaunchEntry()
        XCTAssertEqual(runtime.launched, ["com.example.guest"])
        // key 断言：期望值经同一本地化入口生成，不依赖运行 locale。
        XCTAssertEqual(
            appState.lastLaunchError,
            LocalizedText.string(
                "error.message.runtime", "test launch failure"
            )
        )
        XCTAssertNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).selectedRelativePath)
    }

    /// 未捕获异常中转原文（含完整调用栈）不得原样上弹窗：
    /// 只呈现简短通用文案，完整原文走 error 日志
    /// （1.0 (18) 真机「操作失败」弹窗带整页调用栈回归）。
    func testPresentedLaunchErrorMessageStripsCallStack() {
        let raw = "Call must be made on main thread\nCall stack: [\"0 UIKitCore 0x0\", \"1 LiveStore 0x0\"]"
        let presented = RuntimeManagerStoreImpl.presentedLaunchErrorMessage(raw)
        XCTAssertEqual(presented, LocalizedText.string("runtime.launchError.unexpected"))
        XCTAssertFalse(presented.contains("Call stack"))
        XCTAssertFalse(presented.contains("UIKitCore"))
    }

    func testPresentedLaunchErrorMessageKeepsSingleLineReason() {
        XCTAssertEqual(
            RuntimeManagerStoreImpl.presentedLaunchErrorMessage("guest launch failed"),
            "guest launch failed"
        )
        // 多行原文只取首行；空原文回落通用文案。
        XCTAssertEqual(
            RuntimeManagerStoreImpl.presentedLaunchErrorMessage("first line\ninternal detail"),
            "first line"
        )
        XCTAssertEqual(
            RuntimeManagerStoreImpl.presentedLaunchErrorMessage(""),
            LocalizedText.string("common.error.operationFailed")
        )
        let long = String(repeating: "长", count: 300)
        XCTAssertEqual(
            RuntimeManagerStoreImpl.presentedLaunchErrorMessage(long).count, 201
        )
    }

    func testHandleLaunchEntryWithCallStackErrorPresentsShortMessage() async {
        let (store, _, _, _) = makeStore()
        testDefaults.set(
            "Call must be made on main thread\nCall stack: [\"0 UIKitCore 0x0\"]",
            forKey: GuestLaunchEntry.Keys.launchError
        )
        await store.handleLaunchEntry()
        XCTAssertEqual(
            appState.lastLaunchError,
            LocalizedText.string("runtime.launchError.unexpected")
        )
        XCTAssertNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).readLaunchError())
    }

    /// Wave L (L1): a launch failure recorded by the C entry point before
    /// the UI started is surfaced and cleared, without launching anything.
    func testHandleLaunchEntrySurfacesRecordedLaunchError() async {
        let (store, runtime, _, _) = makeStore()
        testDefaults.set("guest launch failed", forKey: GuestLaunchEntry.Keys.launchError)
        await store.handleLaunchEntry()
        XCTAssertEqual(appState.lastLaunchError, "guest launch failed")
        XCTAssertNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).readLaunchError())
        XCTAssertTrue(runtime.launched.isEmpty)
    }
}

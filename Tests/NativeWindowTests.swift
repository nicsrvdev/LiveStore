// NativeWindowTests.swift — LiveStore Phase 7 Wave 5a
//
// Tests for the native window host (`MultitaskAppWindow.swift`):
// the mode decision, the appDict window registry (open / switch to
// existing / one-shot pid callback), and the service layer's
// switch-to-existing + close-notification paths. Window opening
// itself is recorded through `openWindowOverride` — no SwiftUI
// scene is created in tests. Fixtures live under a temporary
// directory; the real Documents folder is never touched.

import Foundation
import XCTest
@testable import LiveStore

final class NativeWindowTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!
    private var testDefaults: UserDefaults!
    private var openedWindows: [String] = []

    private let containerID = "11111111-1111-1111-1111-111111111111"

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreNativeWindowTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        try! FileManager.default.createDirectory(at: paths.docRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: paths.groupRoot!, withIntermediateDirectories: true)
        testDefaults = UserDefaults(suiteName: "LiveStoreNativeWindowTests")!
        testDefaults.removePersistentDomain(forName: "LiveStoreNativeWindowTests")
        MultitaskManager.resetForTests()
        MultitaskWindowManager.resetForTests()
        openedWindows = []
        MultitaskWindowManager.openWindowOverride = { [weak self] dataUUID in
            self?.openedWindows.append(dataUUID)
        }
    }

    override func tearDown() {
        MultitaskManager.resetForTests()
        MultitaskWindowManager.resetForTests()
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        testDefaults?.removePersistentDomain(forName: "LiveStoreNativeWindowTests")
        tempRoot = nil
        paths = nil
        testDefaults = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
    }

    /// A fake guest bundle with one container (mirrors the
    /// RuntimeTests fixture, trimmed to what the stage service
    /// reads).
    private func makeGuest() throws {
        let bundlePath = paths.bundlePath.appendingPathComponent("Guest.app", isDirectory: true)
        try writePlist(
            ["CFBundleIdentifier": "com.example.guest", "CFBundleDisplayName": "Guest",
             "CFBundleShortVersionString": "1.2.3"],
            to: bundlePath.appendingPathComponent("Info.plist")
        )
        try writePlist(
            ["LCBundleIdentifier": "com.example.guest", "isJITNeeded": false,
             "isHidden": false, "isLocked": true, "classicMode": false,
             "dontSign": true, "MultitaskSpecified": 0,
             "LCContainers": [["folderName": containerID, "name": "Main"]]],
            to: bundlePath.appendingPathComponent("LCAppInfo.plist")
        )
        let containerDir = paths.dataPath.appendingPathComponent(containerID, isDirectory: true)
        try writePlist(
            ["appIdentifier": "com.example.guest", "name": "Main", "keychainGroupId": 3,
             "isolateAppGroup": true, "spoofIdentifierForVendor": false],
            to: containerDir.appendingPathComponent("LCContainerInfo.plist")
        )
    }

    private final class StageLaunchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func launch(displayName: String) async throws -> Int32 {
            lock.withLock { names.append(displayName) }
            return 4242
        }
        func snapshot() -> [String] { lock.withLock { names } }
    }

    private func makeService(
        mode: Int,
        recorder: StageLaunchRecorder
    ) -> MultitaskServiceImpl {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        configuration.lcMultitaskMode = mode
        return MultitaskServiceImpl(
            configuration: configuration, paths: paths,
            launchEntry: GuestLaunchEntry(defaults: testDefaults, paths: paths),
            stageLauncher: { try await recorder.launch(displayName: $0) }
        )
    }

    // MARK: - Mode decision

    func testNativeWindowDecision() {
        // Native only with multi-scene support AND stored mode 1.
        XCTAssertTrue(MultitaskWindowManager.shouldUseNativeWindow(
            supportsMultipleScenes: true, modeRawValue: 1))
        XCTAssertFalse(MultitaskWindowManager.shouldUseNativeWindow(
            supportsMultipleScenes: false, modeRawValue: 1))
        XCTAssertFalse(MultitaskWindowManager.shouldUseNativeWindow(
            supportsMultipleScenes: true, modeRawValue: 0))
        XCTAssertFalse(MultitaskWindowManager.shouldUseNativeWindow(
            supportsMultipleScenes: true, modeRawValue: 2))
        XCTAssertFalse(MultitaskWindowManager.shouldUseNativeWindow(
            supportsMultipleScenes: false, modeRawValue: 0))
    }

    // MARK: - Window registry (appDict)

    func testOpenAppWindowRegistersAndRequestsWindow() {
        XCTAssertFalse(MultitaskWindowManager.enableMultipleWindow)
        MultitaskWindowManager.openAppWindow(
            displayName: "Guest", dataUUID: containerID,
            bundleId: "com.example.guest", pidCallback: nil
        )
        XCTAssertTrue(MultitaskWindowManager.enableMultipleWindow)
        XCTAssertEqual(openedWindows, [containerID])
        let info = MultitaskWindowManager.appInfo(dataUUID: containerID)
        XCTAssertEqual(info?.displayName, "Guest")
        XCTAssertEqual(info?.dataUUID, containerID)
        XCTAssertEqual(info?.bundleId, "com.example.guest")
        XCTAssertEqual(MultitaskWindowManager.appDict.count, 1)
    }

    func testOpenExistingAppWindowOnlyForRegisteredContainer() {
        XCTAssertFalse(MultitaskWindowManager.openExistingAppWindow(dataUUID: containerID))
        XCTAssertTrue(openedWindows.isEmpty)

        MultitaskWindowManager.openAppWindow(
            displayName: "Guest", dataUUID: containerID,
            bundleId: "com.example.guest", pidCallback: nil
        )
        openedWindows = []
        XCTAssertTrue(MultitaskWindowManager.openExistingAppWindow(dataUUID: containerID))
        XCTAssertEqual(openedWindows, [containerID])
        XCTAssertFalse(MultitaskWindowManager.openExistingAppWindow(
            dataUUID: "22222222-2222-2222-2222-222222222222"))
    }

    func testPidCallbackIsPerWindowAndConsumedOnce() {
        var received: [(String, Int32)] = []
        MultitaskWindowManager.openAppWindow(
            displayName: "A", dataUUID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
            bundleId: "com.example.a",
            pidCallback: { pid, _ in received.append(("a", pid.int32Value)) }
        )
        MultitaskWindowManager.openAppWindow(
            displayName: "B", dataUUID: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            bundleId: "com.example.b",
            pidCallback: { pid, _ in received.append(("b", pid.int32Value)) }
        )
        // Each window consumes only its own callback, exactly once.
        MultitaskWindowManager.consumePidCallback(
            dataUUID: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")?(NSNumber(value: 200), nil)
        MultitaskWindowManager.consumePidCallback(
            dataUUID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")?(NSNumber(value: 100), nil)
        XCTAssertNil(MultitaskWindowManager.consumePidCallback(
            dataUUID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))
        XCTAssertEqual(received.map { $0.0 }, ["b", "a"])
        XCTAssertEqual(received.map { $0.1 }, [200, 100])
        // The registry entry itself survives consumption (the window
        // is still open; openExisting must keep finding it).
        XCTAssertNotNil(MultitaskWindowManager.appInfo(
            dataUUID: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))
    }

    func testMainWindowOpenedFlagRoundTrips() {
        XCTAssertFalse(MultitaskWindowManager.mainWindowOpened)
        MultitaskWindowManager.mainWindowOpened = true
        XCTAssertTrue(MultitaskWindowManager.mainWindowOpened)
        MultitaskWindowManager.resetForTests()
        XCTAssertFalse(MultitaskWindowManager.mainWindowOpened)
    }

    // MARK: - Close notification

    func testRequestClosePostsNotificationWithDataUUID() async {
        let posted = expectation(
            forNotification: NSNotification.MultitaskCloseWindowRequested,
            object: nil
        ) { notification in
            notification.userInfo?["dataUUID"] as? String == self.containerID
        }
        await MultitaskWindowManager.requestClose(dataUUID: containerID)
        await fulfillment(of: [posted], timeout: 2.0)
    }

    func testCloseAppOnStagePostsCloseRequestAndUnregisters() async throws {
        try makeGuest()
        MultitaskManager.registerMultitaskContainer(container: containerID)
        // Native window registered for the container, and a
        // listener standing in for it: on the close request the
        // real window terminates the guest, whose exit cleanup
        // unregisters and drops the window entry.
        MultitaskWindowManager.openAppWindow(
            displayName: "Guest", dataUUID: containerID,
            bundleId: "com.example.guest", pidCallback: nil
        )
        let listener = NotificationCenter.default.addObserver(
            forName: NSNotification.MultitaskCloseWindowRequested,
            object: nil, queue: nil
        ) { [containerID] notification in
            guard notification.userInfo?["dataUUID"] as? String
                == containerID else { return }
            MultitaskWindowManager.removeAppWindow(
                dataUUID: containerID
            )
            MultitaskManager.unregisterMultitaskContainer(
                container: containerID
            )
        }
        defer { NotificationCenter.default.removeObserver(listener) }
        // No virtual host in this test; keep the lookup off the
        // real dock manager.
        MultitaskManager.virtualWindowCloserOverride = { _ in false }
        let recorder = StageLaunchRecorder()
        let service = makeService(mode: 1, recorder: recorder)

        let posted = expectation(
            forNotification: NSNotification.MultitaskCloseWindowRequested,
            object: nil
        ) { notification in
            notification.userInfo?["dataUUID"] as? String == self.containerID
        }
        try await service.closeAppOnStage(bundleID: "com.example.guest")
        await fulfillment(of: [posted], timeout: 2.0)
        XCTAssertFalse(MultitaskManager.isUsing(container: containerID))
        XCTAssertFalse(MultitaskManager.isMultitasking())
        // The window entry is gone too: a later close cannot
        // post to a dead window and report a fake success.
        XCTAssertNil(
            MultitaskWindowManager.appInfo(dataUUID: containerID)
        )

        // Closing again still throws (not on stage anymore).
        do {
            try await service.closeAppOnStage(bundleID: "com.example.guest")
            XCTFail("closing a non-staged app should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
        }
    }

    // MARK: - Open: switch to existing vs fresh launch

    func testOpenAppOnStageSwitchesToExistingNativeWindow() async throws {
        try makeGuest()
        // Guest already running with a native window registered.
        MultitaskManager.registerMultitaskContainer(container: containerID)
        MultitaskWindowManager.openAppWindow(
            displayName: "Guest", dataUUID: containerID,
            bundleId: "com.example.guest", pidCallback: nil
        )
        openedWindows = []

        let recorder = StageLaunchRecorder()
        let service = makeService(mode: 1, recorder: recorder)
        try await service.openAppOnStage(bundleID: "com.example.guest")

        // Switched to the existing window; no fresh launch, no
        // handoff written.
        XCTAssertEqual(openedWindows, [containerID])
        XCTAssertTrue(recorder.snapshot().isEmpty)
        XCTAssertNil(testDefaults.string(forKey: "selected"))
    }

    func testOpenAppOnStageLaunchesWhenNotRunning() async throws {
        try makeGuest()
        let recorder = StageLaunchRecorder()
        let service = makeService(mode: 1, recorder: recorder)
        try await service.openAppOnStage(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), ["Guest"])
        XCTAssertTrue(openedWindows.isEmpty)
    }

    func testOpenAppOnStageVirtualModeDoesNotSwitchToNativeWindow() async throws {
        try makeGuest()
        MultitaskManager.registerMultitaskContainer(container: containerID)
        MultitaskWindowManager.openAppWindow(
            displayName: "Guest", dataUUID: containerID,
            bundleId: "com.example.guest", pidCallback: nil
        )
        openedWindows = []

        let recorder = StageLaunchRecorder()
        let service = makeService(mode: 0, recorder: recorder)
        try await service.openAppOnStage(bundleID: "com.example.guest")

        // Virtual mode goes through the launch decision function,
        // never the native window registry.
        XCTAssertTrue(openedWindows.isEmpty)
        XCTAssertEqual(recorder.snapshot(), ["Guest"])
    }
}

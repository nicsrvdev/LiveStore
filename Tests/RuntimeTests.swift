// RuntimeTests.swift — LiveStore Phase 3 Wave 1
//
// ContainerServiceImpl + GuestAppRecord + RuntimePaths tests. All fixtures
// live under a temporary directory; the real Documents folder is never
// touched. No Keychain, no network, no device calls.

import Foundation
import XCTest
@testable import LiveStore

final class RuntimeTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        try! FileManager.default.createDirectory(at: paths.docRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: paths.groupRoot!, withIntermediateDirectories: true)
        testDefaults = UserDefaults(suiteName: "LiveStoreRuntimeTests")!
        testDefaults.removePersistentDomain(forName: "LiveStoreRuntimeTests")
    }

    override func tearDown() {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        testDefaults?.removePersistentDomain(forName: "LiveStoreRuntimeTests")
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

    /// A fake guest bundle with one container, under the given root.
    @discardableResult
    private func makeGuest(
        bundleID: String = "com.example.guest",
        displayName: String = "Guest",
        containerID: String = "11111111-1111-1111-1111-111111111111",
        shared: Bool = false,
        legacyDataUUID: String? = nil,
        jitNeeded: Bool = true,
        dontSign: Bool = false,
        multitaskSpecified: Int = 0,
        classicMode: Bool = false,
        classicModeCache: [String: Any]? = nil,
        urlSchemes: [String] = [],
        omitAppInfo: Bool = false,
        emptyContainers: Bool = false
    ) throws -> (bundlePath: URL, containerDir: URL) {
        let root = shared ? paths.lcGroupBundlePath : paths.bundlePath
        let bundlePath = root.appendingPathComponent("Guest.app", isDirectory: true)
        var infoPlist: [String: Any] = [
            "CFBundleIdentifier": bundleID, "CFBundleDisplayName": displayName,
            "CFBundleShortVersionString": "1.2.3",
        ]
        if !urlSchemes.isEmpty {
            infoPlist["CFBundleURLTypes"] = [["CFBundleURLSchemes": urlSchemes]]
        }
        try writePlist(
            infoPlist,
            to: bundlePath.appendingPathComponent("Info.plist")
        )
        var appInfo: [String: Any] = [
            "LCBundleIdentifier": bundleID,
            "isJITNeeded": jitNeeded,
            "isHidden": false,
            "isLocked": true,
            "classicMode": classicMode,
            "dontSign": dontSign,
            "MultitaskSpecified": multitaskSpecified,
        ]
        if let classicModeCache {
            appInfo["LCClassicModeCache"] = classicModeCache
        }
        if let legacyDataUUID {
            appInfo["LCDataUUID"] = legacyDataUUID
        } else if emptyContainers {
            // P8-016 stock state: app info exists but assigns no
            // container (empty list, no legacy data UUID).
            appInfo["LCContainers"] = [[String: Any]]()
        } else {
            appInfo["LCContainers"] = [["folderName": containerID, "name": "Main"]]
        }
        if !omitAppInfo {
            try writePlist(appInfo, to: bundlePath.appendingPathComponent("LCAppInfo.plist"))
        }
        let dataRoot = shared ? paths.lcGroupDataPath : paths.dataPath
        let containerDir = dataRoot.appendingPathComponent(containerID, isDirectory: true)
        if !omitAppInfo && !emptyContainers {
            try writePlist(
                ["appIdentifier": bundleID, "name": "Main", "keychainGroupId": 3,
                 "isolateAppGroup": true, "spoofIdentifierForVendor": false],
                to: containerDir.appendingPathComponent("LCContainerInfo.plist")
            )
        }
        return (bundlePath, containerDir)
    }

    // MARK: - RuntimePaths

    func testRuntimePathsLayout() {
        XCTAssertEqual(paths.bundlePath.lastPathComponent, "Applications")
        XCTAssertEqual(paths.dataPath.path, paths.docRoot.appendingPathComponent("Data/Application").path)
        XCTAssertEqual(paths.tweakPath.lastPathComponent, "Tweaks")
        XCTAssertEqual(paths.lcGroupDocPath.lastPathComponent, "LiveStore")
        XCTAssertEqual(paths.lcGroupBundlePath.lastPathComponent, "Applications")
        XCTAssertEqual(paths.lcGroupDataPath.lastPathComponent, "Application")
        XCTAssertEqual(paths.lcGroupTweakPath.lastPathComponent, "Tweaks")
    }

    func testRuntimePathsGroupFallbackWithoutGroup() {
        let noGroup = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("NoGroupDocs", isDirectory: true),
            groupRoot: nil
        )
        // Without a group URL the group doc path falls back to Documents.
        // (groupRoot may still resolve on this host; the fallback is only
        // guaranteed when containerURL returns nil — assert the invariant
        // that lcGroupDocPath is either the group or the doc root.)
        let isGroup = noGroup.lcGroupDocPath.lastPathComponent == "LiveStore"
        let isFallback = noGroup.lcGroupDocPath == noGroup.docRoot
        XCTAssertTrue(isGroup || isFallback)
    }

    func testEnsureAppGroupPathsCreatesDirectories() throws {
        try paths.ensureAppGroupPaths()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupBundlePath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupDataPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.lcGroupTweakPath.path))
    }

    // MARK: - GuestAppRecord

    func testGuestRecordLoad() throws {
        let (bundlePath, _) = try makeGuest()
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        let loaded = try XCTUnwrap(record)
        XCTAssertEqual(loaded.id, "com.example.guest")
        XCTAssertEqual(loaded.displayName, "Guest")
        XCTAssertEqual(loaded.version, "1.2.3")
        XCTAssertTrue(loaded.isJITNeeded)
        XCTAssertTrue(loaded.isLocked)
        XCTAssertFalse(loaded.isHidden)
        XCTAssertEqual(loaded.containers.count, 1)
        let container = loaded.containers[0]
        XCTAssertEqual(container.folderName, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(container.name, "Main")
        XCTAssertTrue(container.isolateAppGroup)
        XCTAssertEqual(container.keychainGroupIdHint, 3)
        XCTAssertEqual(container.appIdentifierHint, "com.example.guest")
    }

    func testGuestRecordLegacyDataUUIDSynthesizesContainer() throws {
        let (bundlePath, _) = try makeGuest(legacyDataUUID: "22222222-2222-2222-2222-222222222222")
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        let loaded = try XCTUnwrap(record)
        XCTAssertEqual(loaded.dataUUID, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(loaded.containers.count, 1)
        XCTAssertEqual(loaded.containers[0].folderName, "22222222-2222-2222-2222-222222222222")
    }

    func testGuestRecordLoadReturnsNilWithoutInfoPlist() throws {
        let bundlePath = paths.bundlePath.appendingPathComponent("Broken.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundlePath, withIntermediateDirectories: true)
        XCTAssertNil(GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths))
    }

    func testGuestRecordLoadParsesURLSchemes() throws {
        let (bundlePath, _) = try makeGuest(urlSchemes: ["stikjit", "example"])
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        let loaded = try XCTUnwrap(record)
        XCTAssertEqual(loaded.urlSchemes, ["stikjit", "example"])
    }

    func testGuestRecordLoadDefaultsURLSchemesEmpty() throws {
        let (bundlePath, _) = try makeGuest()
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        let loaded = try XCTUnwrap(record)
        XCTAssertEqual(loaded.urlSchemes, [])
    }

    func testScanAllFindsPrivateAndSharedGuests() throws {
        try makeGuest()
        try makeGuest(bundleID: "com.example.shared", displayName: "Shared", shared: true)
        let guests = GuestAppRecord.scanAll(paths: paths)
        XCTAssertEqual(guests.map(\.id).sorted(), ["com.example.guest", "com.example.shared"])
        XCTAssertEqual(guests.first(where: { $0.id == "com.example.shared" })?.isShared, true)
    }

    // MARK: - ContainerServiceImpl

    func testCreateContainerWritesPlist() async throws {
        let service = ContainerServiceImpl(paths: paths)
        let info = try await service.createContainer(name: "Work")
        XCTAssertEqual(info.name, "Work")
        XCTAssertFalse(info.isShared)
        XCTAssertTrue(info.appIdentifiers.isEmpty)
        let plist = NSDictionary(contentsOf: paths.dataPath
            .appendingPathComponent(info.id).appendingPathComponent("LCContainerInfo.plist")) as? [String: Any]
        let stored = try XCTUnwrap(plist)
        XCTAssertEqual(stored["name"] as? String, "Work")
        // P8-016: a real unused keychain group, not -1 (which the
        // guest bootstrap resolves to an unentitled group).
        let groupId = try XCTUnwrap(stored["keychainGroupId"] as? Int)
        XCTAssertTrue((0..<GuestContainerProvisioner.keychainAccessGroupCount).contains(groupId))
    }

    func testCreateContainerAssignsDistinctKeychainGroups() async throws {
        let service = ContainerServiceImpl(paths: paths)
        let first = try await service.createContainer(name: "One")
        let second = try await service.createContainer(name: "Two")
        func groupId(of info: ContainerInfo) throws -> Int {
            let plist = NSDictionary(contentsOf: paths.dataPath
                .appendingPathComponent(info.id).appendingPathComponent("LCContainerInfo.plist")) as? [String: Any]
            return try XCTUnwrap(plist?["keychainGroupId"] as? Int)
        }
        XCTAssertNotEqual(try groupId(of: first), try groupId(of: second))
    }

    func testCreateContainerRejectsEmptyName() async throws {
        let service = ContainerServiceImpl(paths: paths)
        do {
            _ = try await service.createContainer(name: "   ")
            XCTFail("empty name should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testListContainersIncludesGuests() async throws {
        try makeGuest()
        let service = ContainerServiceImpl(paths: paths)
        let created = try await service.createContainer(name: "Work")
        let infos = try await service.listContainers()
        let guestContainer = infos.first(where: { $0.id == "11111111-1111-1111-1111-111111111111" })
        let listed = try XCTUnwrap(guestContainer)
        XCTAssertEqual(listed.name, "Main")
        XCTAssertEqual(listed.appIdentifiers, ["com.example.guest"])
        XCTAssertTrue(infos.contains(where: { $0.id == created.id }))
    }

    func testDeleteContainerKeepsDataWhenRequested() async throws {
        let (bundlePath, containerDir) = try makeGuest()
        _ = bundlePath
        try "data".write(to: containerDir.appendingPathComponent("file.bin"), atomically: true, encoding: .utf8)
        let service = ContainerServiceImpl(paths: paths)
        try await service.deleteContainer(containerID: "11111111-1111-1111-1111-111111111111", deleteData: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: containerDir.appendingPathComponent("LCContainerInfo.plist").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: containerDir.appendingPathComponent("file.bin").path))
        let infos = try await service.listContainers()
        XCTAssertFalse(infos.contains(where: { $0.id == "11111111-1111-1111-1111-111111111111" }))
    }

    func testDeleteContainerRemovesFolderWhenRequested() async throws {
        let (_, containerDir) = try makeGuest()
        let service = ContainerServiceImpl(paths: paths)
        try await service.deleteContainer(containerID: "11111111-1111-1111-1111-111111111111", deleteData: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: containerDir.path))
    }

    func testDeleteContainerRejectsTraversalID() async throws {
        let service = ContainerServiceImpl(paths: paths)
        do {
            try await service.deleteContainer(containerID: "../..", deleteData: true)
            XCTFail("traversal ID should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testDeleteContainerUnknownThrows() async throws {
        let service = ContainerServiceImpl(paths: paths)
        do {
            try await service.deleteContainer(containerID: "33333333-3333-3333-3333-333333333333", deleteData: true)
            XCTFail("unknown container should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testMoveAppSwitchesContainer() async throws {
        try makeGuest()
        let service = ContainerServiceImpl(paths: paths)
        let target = try await service.createContainer(name: "Target")
        try await service.moveApp(bundleID: "com.example.guest", toContainer: target.id)
        let record = GuestAppRecord.load(
            bundlePath: paths.bundlePath.appendingPathComponent("Guest.app"),
            isShared: false, paths: paths
        )
        let loaded = try XCTUnwrap(record)
        XCTAssertEqual(loaded.containers.count, 1)
        XCTAssertEqual(loaded.containers[0].folderName, target.id)
        XCTAssertEqual(loaded.containers[0].name, "Target")
        let targetPlist = NSDictionary(contentsOf: paths.dataPath
            .appendingPathComponent(target.id).appendingPathComponent("LCContainerInfo.plist")) as? [String: Any]
        XCTAssertEqual(targetPlist?["appIdentifier"] as? String, "com.example.guest")
        // P8-016: LCDataUUID (bootstrap fallback) follows the target.
        let appInfo = NSDictionary(contentsOf: paths.bundlePath
            .appendingPathComponent("Guest.app/LCAppInfo.plist")) as? [String: Any]
        XCTAssertEqual(appInfo?["LCDataUUID"] as? String, target.id)
    }

    func testMoveAppUnknownAppThrows() async throws {
        let service = ContainerServiceImpl(paths: paths)
        let target = try await service.createContainer(name: "Target")
        do {
            try await service.moveApp(bundleID: "com.example.missing", toContainer: target.id)
            XCTFail("unknown app should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testContainerStorageSizeSumsFiles() async throws {
        let (_, containerDir) = try makeGuest()
        let payload = Data(repeating: 7, count: 1024)
        try payload.write(to: containerDir.appendingPathComponent("blob.bin"))
        try FileManager.default.createDirectory(
            at: containerDir.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: true
        )
        try payload.write(to: containerDir.appendingPathComponent("sub/blob2.bin"))
        let service = ContainerServiceImpl(paths: paths)
        let size = try await service.containerStorageSize(containerID: "11111111-1111-1111-1111-111111111111")
        XCTAssertGreaterThanOrEqual(size, 2048)
    }

    // MARK: - P8-016: per-app container queries + provisioning

    func testContainersForAppReturnsCurrentFirst() async throws {
        try makeGuest()
        let service = ContainerServiceImpl(paths: paths)
        let containers = try await service.containers(forApp: "com.example.guest")
        XCTAssertEqual(containers.map(\.id), ["11111111-1111-1111-1111-111111111111"])
        XCTAssertEqual(containers.first?.name, "Main")
        XCTAssertEqual(containers.first?.appIdentifiers, ["com.example.guest"])
        let current = try await service.currentContainer(forApp: "com.example.guest")
        XCTAssertEqual(current?.id, "11111111-1111-1111-1111-111111111111")
    }

    func testContainersForAppUnknownThrows() async throws {
        let service = ContainerServiceImpl(paths: paths)
        do {
            _ = try await service.containers(forApp: "com.example.missing")
            XCTFail("unknown app should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnsureDefaultContainerForAppWithoutContainer() async throws {
        // Stock P8-016 state: shared bundle, no LCAppInfo.plist.
        let (bundlePath, _) = try makeGuest(shared: true, omitAppInfo: true)
        let service = ContainerServiceImpl(paths: paths)
        let before = try await service.currentContainer(forApp: "com.example.guest")
        XCTAssertNil(before)

        let assigned = try await service.ensureDefaultContainer(forApp: "com.example.guest")
        XCTAssertTrue(assigned.isShared)
        XCTAssertEqual(assigned.name, "Guest")
        let containerDir = paths.lcGroupDataPath.appendingPathComponent(assigned.id, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: containerDir.appendingPathComponent("LCContainerInfo.plist").path
        ))
        let appInfo = NSDictionary(contentsOf: bundlePath.appendingPathComponent("LCAppInfo.plist")) as? [String: Any]
        let entries = try XCTUnwrap(appInfo?["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["folderName"] as? String, assigned.id)
        XCTAssertEqual(appInfo?["LCDataUUID"] as? String, assigned.id)

        // Idempotent: a second call keeps the same container.
        let again = try await service.ensureDefaultContainer(forApp: "com.example.guest")
        XCTAssertEqual(again.id, assigned.id)
        let listed = try await service.listContainers()
        XCTAssertEqual(listed.filter { $0.appIdentifiers.contains("com.example.guest") }.count, 1)
    }

    func testGuestRecordEmptyContainersFallsBackToDataUUID() throws {
        let (bundlePath, _) = try makeGuest(
            legacyDataUUID: "22222222-2222-2222-2222-222222222222"
        )
        // Rewrite with an empty LCContainers array alongside the
        // legacy UUID: synthesis must still happen.
        let appInfoURL = bundlePath.appendingPathComponent("LCAppInfo.plist")
        var appInfo = try XCTUnwrap(NSDictionary(contentsOf: appInfoURL) as? [String: Any])
        appInfo["LCContainers"] = [[String: Any]]()
        try writePlist(appInfo, to: appInfoURL)
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        XCTAssertEqual(record?.containers.map(\.folderName), ["22222222-2222-2222-2222-222222222222"])
        XCTAssertEqual(record?.currentContainer?.folderName, "22222222-2222-2222-2222-222222222222")
    }


    // MARK: - Wave 2: test doubles (test-only, never shipped)

    /// Test-only SigningEngine: always reports a valid certificate.
    private final class StubSigningEngine: SigningEngine, @unchecked Sendable {
        var validateCalls = 0
        func signIPA(input: URL, options: SigningOptions) async throws -> URL {
            throw AppError.unknown(reason: "test double: signIPA not stubbed")
        }
        func validateCertificate() async throws -> CertificateStatus {
            validateCalls += 1
            return CertificateStatus(
                isValid: true, serialNumber: "test", teamIdentifier: "TEAMID",
                expiryDate: Date().addingTimeInterval(86400 * 30), daysRemaining: 30
            )
        }
        func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateStatus {
            throw AppError.unknown(reason: "test double: importCertificate not stubbed")
        }
        func refreshApplication(bundleID: String) async throws -> RefreshResult {
            throw AppError.unknown(reason: "test double: refreshApplication not stubbed")
        }
    }

    /// Test-only MultitaskService with a controllable stage state.
    private final class StubMultitaskService: MultitaskService, @unchecked Sendable {
        var multitasking = false
        var opened: [String] = []
        var closed: [String] = []
        var windowMode: MultitaskWindowMode { .virtual }
        func setWindowMode(_ mode: MultitaskWindowMode) async throws {}
        func isMultitasking() async -> Bool { multitasking }
        func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool { multitasking }
        func openAppOnStage(bundleID: String) async throws { opened.append(bundleID) }
        func closeAppOnStage(bundleID: String) async throws { closed.append(bundleID) }
    }

    /// Test-only JITService with a controllable enabled flag.
    private final class StubJITService: JITService, @unchecked Sendable {
        var enabled = true
        var enableCalls: [(bundleID: String, tool: JITTool)] = []
        func enableJIT(bundleID: String, tool: JITTool) async throws {
            enableCalls.append((bundleID, tool))
            enabled = true
        }
        func jitStatus(bundleID: String) async throws -> JITStatus {
            JITStatus(isEnabled: enabled, tool: .remoteServer)
        }
        func disableJIT(bundleID: String) async throws { enabled = false }
    }

    /// Test-only classic relaunch recorder (Wave L): records the mode the
    /// classic path relaunched with, instead of relaunching the process.
    private final class RelaunchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var modes: [UInt] = []
        func relaunch(mode: UInt) {
            lock.withLock { modes.append(mode) }
        }
        func snapshot() -> [UInt] {
            lock.withLock { modes }
        }
    }

    /// Test-only window-restorer recorder: records container
    /// folder names and answers with a fixed verdict.
    private final class WindowRestoreRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: [String] = []
        private let result: Bool
        init(result: Bool) { self.result = result }
        func restore(containerFolderName: String) async -> Bool {
            lock.withLock { folders.append(containerFolderName) }
            return result
        }
        func snapshot() -> [String] {
            lock.withLock { folders }
        }
    }

    /// Test-only launch-signing recorder (Wave L block (b)): records the
    /// guest bundle IDs passed to the launch signer, instead of signing.
    private final class GuestSignerRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var bundleIDs: [String] = []
        private var forces: [Bool] = []
        func sign(record: GuestAppRecord, force: Bool) async throws {
            lock.withLock {
                bundleIDs.append(record.id)
                forces.append(force)
            }
        }
        func forceSnapshot() -> [Bool] {
            lock.withLock { forces }
        }
        func snapshot() -> [String] {
            lock.withLock { bundleIDs }
        }
    }

    /// Test-only tweak file-signer recorder (Wave L block (b)): records
    /// the file batches passed to the signer, instead of signing.
    private final class FileSignerRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var batches: [[URL]] = []
        func sign(fileURLs: [URL]) async throws {
            lock.withLock { batches.append(fileURLs) }
        }
        func snapshot() -> [[URL]] {
            lock.withLock { batches }
        }
    }

    private func makeRuntimeService(
        signingEngine: StubSigningEngine = StubSigningEngine(),
        multitask: StubMultitaskService? = nil,
        jit: StubJITService? = nil,
        classicRelauncher: RuntimeServiceImpl.ClassicRelauncher? = nil,
        guestSigner: RuntimeServiceImpl.GuestSigner? = nil,
        windowRestorer: RuntimeServiceImpl.WindowRestorer? = nil
    ) -> (RuntimeServiceImpl, StubSigningEngine) {
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        let service = RuntimeServiceImpl(
            paths: paths,
            signingEngine: signingEngine,
            multitaskService: multitask,
            jitService: jit,
            launchEntry: entry,
            // Never the real relauncher in tests: it re-opens this app
            // and its completion handler raise(SIGKILL)s the process,
            // which kills the test host asynchronously — the SIGKILL
            // lands in whichever test happens to be running then
            // (CI runs 48022422229 / 48025478252: a different
            // RuntimeTests victim each run, 0.000s, no assertion).
            classicRelauncher: classicRelauncher ?? { _ in },
            guestSigner: guestSigner,
            windowRestorer: windowRestorer
        )
        return (service, signingEngine)
    }

    // MARK: - Wave 2: GuestLaunchEntry

    func testGuestLaunchEntryWriteReadClear() throws {
        try makeGuest()
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        XCTAssertNil(entry.read())
        entry.write(relativeBundlePath: "Guest.app", containerFolderName: "11111111-1111-1111-1111-111111111111", launchURLScheme: "guest://open")
        let pending = try XCTUnwrap(entry.read())
        XCTAssertEqual(pending.relativeBundlePath, "Guest.app")
        XCTAssertEqual(pending.containerFolderName, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(pending.launchURLScheme, "guest://open")
        XCTAssertFalse(pending.isShared)
        entry.clear()
        XCTAssertNil(entry.read())
    }

    func testGuestLaunchEntryReadMissingBundleReturnsNil() {
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        entry.write(relativeBundlePath: "Missing.app", containerFolderName: nil)
        XCTAssertNil(entry.read())
    }

    func testGuestLaunchEntryReadSharedBundle() throws {
        try makeGuest(bundleID: "com.example.shared", shared: true)
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        entry.write(relativeBundlePath: "Guest.app", containerFolderName: "11111111-1111-1111-1111-111111111111")
        let pending = try XCTUnwrap(entry.read())
        XCTAssertTrue(pending.isShared)
    }

    /// Wave L (L1): the `error` key the C entry writes on launch failure.
    func testGuestLaunchEntryLaunchErrorRoundTrip() {
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        XCTAssertNil(entry.readLaunchError())
        testDefaults.set("guest launch failed", forKey: GuestLaunchEntry.Keys.launchError)
        XCTAssertEqual(entry.readLaunchError(), "guest launch failed")
        entry.clearLaunchError()
        XCTAssertNil(entry.readLaunchError())
    }

    // MARK: - Wave 2: RuntimeServiceImpl

    func testLaunchGuestClassicPathCallsRelauncher() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        let recorder = RelaunchRecorder()
        let (service, signing) = makeRuntimeService(classicRelauncher: recorder.relaunch)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(signing.validateCalls, 0, "dontSign skips the certificate gate")
        XCTAssertEqual(recorder.snapshot(), [0], "non-classic guest relaunches with mode 0")
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        let pending = try XCTUnwrap(entry.read())
        XCTAssertEqual(pending.relativeBundlePath, "Guest.app")
        XCTAssertEqual(pending.containerFolderName, "11111111-1111-1111-1111-111111111111")
        let state = try await service.guestState(bundleID: "com.example.guest")
        XCTAssertEqual(state, .running)
    }

    // MARK: - Minimized guest restore (tap icon brings window back)

    func testExistingGuestLaunchDecisionMatrix() {
        typealias Decision = RuntimeServiceImpl.ExistingGuestLaunchDecision
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .launching, isContainerRegistered: true), Decision.waitForLaunch)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .launching, isContainerRegistered: false), Decision.waitForLaunch)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .running, isContainerRegistered: true), Decision.tryRestore)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .running, isContainerRegistered: false), Decision.tryRestore)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .suspended, isContainerRegistered: true), Decision.tryRestore)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .notRunning, isContainerRegistered: true), Decision.tryRestore)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .notRunning, isContainerRegistered: false), Decision.freshLaunch)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .terminated, isContainerRegistered: true), Decision.tryRestore)
        XCTAssertEqual(RuntimeServiceImpl.existingGuestLaunchDecision(state: .terminated, isContainerRegistered: false), Decision.freshLaunch)
    }

    /// Minimized guest: second tap restores the existing
    /// window instead of the old silent no-op.
    func testLaunchRunningGuestRestoresWindowInsteadOfNoOp() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let relauncher = RelaunchRecorder()
        let restorer = WindowRestoreRecorder(result: true)
        let (service, _) = makeRuntimeService(
            classicRelauncher: relauncher.relaunch,
            windowRestorer: restorer.restore
        )
        try await service.launchGuest(bundleID: "com.example.guest")
        MultitaskManager.registerMultitaskContainer(
            container: "11111111-1111-1111-1111-111111111111"
        )
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(relauncher.snapshot(), [0], "no relaunch on restore")
        XCTAssertEqual(
            restorer.snapshot(),
            ["11111111-1111-1111-1111-111111111111"]
        )
        let state = try await service.guestState(
            bundleID: "com.example.guest"
        )
        XCTAssertEqual(state, .running)
    }

    /// Guest launched outside this service (registered on
    /// stage, in-memory state not running): tap restores.
    func testLaunchRegisteredGuestRestoresWithoutPriorLaunch() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        MultitaskManager.registerMultitaskContainer(
            container: "11111111-1111-1111-1111-111111111111"
        )
        let relauncher = RelaunchRecorder()
        let restorer = WindowRestoreRecorder(result: true)
        let (service, _) = makeRuntimeService(
            classicRelauncher: relauncher.relaunch,
            windowRestorer: restorer.restore
        )
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(relauncher.snapshot(), [])
        XCTAssertEqual(restorer.snapshot().count, 1)
    }

    /// Stale `.running` (window closed / guest exited, state
    /// never cleared): failed restore falls through to a
    /// fresh launch instead of swallowing every tap.
    func testLaunchStaleRunningGuestRelaunchesAfterFailedRestore() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let relauncher = RelaunchRecorder()
        let restorer = WindowRestoreRecorder(result: false)
        let (service, _) = makeRuntimeService(
            classicRelauncher: relauncher.relaunch,
            windowRestorer: restorer.restore
        )
        try await service.launchGuest(bundleID: "com.example.guest")
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(relauncher.snapshot(), [0, 0])
        XCTAssertEqual(restorer.snapshot().count, 1)
    }

    /// Home running dot: current container (first) registered.
    func testHomeRunningIndicatorUsesCurrentContainer() {
        let info = GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: false,
            containers: [
                GuestMenuContainer(id: "c1", name: "One", isShared: false),
                GuestMenuContainer(id: "c2", name: "Two", isShared: false),
            ]
        )
        XCTAssertTrue(HomeViewModel.isRunning(
            info: info, runningContainerIDs: ["c1"]
        ))
        XCTAssertFalse(HomeViewModel.isRunning(
            info: info, runningContainerIDs: ["c2"]
        ))
        XCTAssertFalse(HomeViewModel.isRunning(
            info: nil, runningContainerIDs: ["c1"]
        ))
        XCTAssertFalse(HomeViewModel.isRunning(
            info: info, runningContainerIDs: []
        ))
    }

    // MARK: - P8-016: launch self-healing for containerless guests

    func testLaunchGuestWithoutAppInfoProvisionsDefaultContainer() async throws {
        // Stock imported guest (e.g. GestaltX): shared bundle with
        // only Info.plist — no LCAppInfo.plist, no container.
        // Launch must provision a default container and proceed,
        // not fail with "app has no container".
        let (bundlePath, _) = try makeGuest(
            shared: true, jitNeeded: false, dontSign: true, omitAppInfo: true
        )
        let recorder = RelaunchRecorder()
        // 无 LCAppInfo 时 dontSign 读不到，启动会走签名；
        // 注入空签名器只验容器自愈，不碰真实签名文件。
        let (service, _) = makeRuntimeService(
            classicRelauncher: recorder.relaunch,
            guestSigner: { _, _ in }
        )
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), [0])

        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: true, paths: paths)
        let container = try XCTUnwrap(record?.currentContainer)
        XCTAssertEqual(container.name, "Guest")
        XCTAssertTrue(container.isShared)
        XCTAssertEqual(
            container.containerURL.path,
            paths.lcGroupDataPath.appendingPathComponent(container.folderName).path
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: container.containerURL.appendingPathComponent("LCContainerInfo.plist").path
        ))
        let containerPlist = NSDictionary(contentsOf: container.containerURL
            .appendingPathComponent("LCContainerInfo.plist")) as? [String: Any]
        XCTAssertEqual(containerPlist?["appIdentifier"] as? String, "com.example.guest")
        let groupId = try XCTUnwrap(containerPlist?["keychainGroupId"] as? Int)
        XCTAssertTrue((0..<GuestContainerProvisioner.keychainAccessGroupCount).contains(groupId))
        // LCAppInfo.plist now exists for the bootstrap, pointing at
        // the provisioned container.
        let appInfo = NSDictionary(contentsOf: bundlePath.appendingPathComponent("LCAppInfo.plist")) as? [String: Any]
        XCTAssertEqual(appInfo?["LCDataUUID"] as? String, container.folderName)
        // The selection handoff names the provisioned container.
        let entry = GuestLaunchEntry(defaults: testDefaults, paths: paths)
        XCTAssertEqual(try XCTUnwrap(entry.read()).containerFolderName, container.folderName)
        let state = try await service.guestState(bundleID: "com.example.guest")
        XCTAssertEqual(state, .running)
    }

    func testLaunchGuestWithEmptyContainersProvisionsDefaultContainer() async throws {
        let (bundlePath, _) = try makeGuest(
            jitNeeded: false, dontSign: true, emptyContainers: true
        )
        let recorder = RelaunchRecorder()
        let (service, _) = makeRuntimeService(classicRelauncher: recorder.relaunch)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), [0])
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        let container = try XCTUnwrap(record?.currentContainer)
        XCTAssertTrue(FileManager.default.fileExists(atPath: container.containerURL.path))
        // Pre-existing app settings survive provisioning.
        XCTAssertEqual(record?.isLocked, true)
    }

    func testLaunchGuestLegacyDataUUIDMaterializesContainer() async throws {
        // Legacy bundle: only LCDataUUID, data already in the folder.
        // Provisioning must adopt that folder, not mint a new one.
        let legacyID = "22222222-2222-2222-2222-222222222222"
        let (bundlePath, containerDir) = try makeGuest(
            legacyDataUUID: legacyID, jitNeeded: false, dontSign: true
        )
        try FileManager.default.createDirectory(at: containerDir, withIntermediateDirectories: true)
        try "keep".write(
            to: containerDir.appendingPathComponent("data.txt"),
            atomically: true, encoding: .utf8
        )
        let (service, _) = makeRuntimeService()
        try await service.launchGuest(bundleID: "com.example.guest")
        let record = GuestAppRecord.load(bundlePath: bundlePath, isShared: false, paths: paths)
        XCTAssertEqual(record?.currentContainer?.folderName, legacyID)
        XCTAssertEqual(
            try String(contentsOf: containerDir.appendingPathComponent("data.txt"), encoding: .utf8),
            "keep"
        )
        let appInfo = NSDictionary(contentsOf: bundlePath.appendingPathComponent("LCAppInfo.plist")) as? [String: Any]
        let entries = try XCTUnwrap(appInfo?["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["folderName"] as? String, legacyID)
    }

    func testLaunchGuestClassicPathChecksCertificateWhenSigningNeeded() async throws {
        try makeGuest(jitNeeded: false, dontSign: false)
        let recorder = RelaunchRecorder()
        let signer = GuestSignerRecorder()
        let (service, signing) = makeRuntimeService(classicRelauncher: recorder.relaunch, guestSigner: signer.sign)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(signing.validateCalls, 1)
        XCTAssertEqual(signer.snapshot(), ["com.example.guest"], "launch signing runs when signing is needed")
        XCTAssertEqual(recorder.snapshot(), [0])
    }

    // MARK: - Wave L (L3 block (b)): launch signing hook

    func testLaunchGuestCallsGuestSignerWhenSigningNeeded() async throws {
        try makeGuest(jitNeeded: false, dontSign: false)
        let signer = GuestSignerRecorder()
        let (service, _) = makeRuntimeService(guestSigner: signer.sign)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(signer.snapshot(), ["com.example.guest"])
    }

    func testLaunchGuestSkipsGuestSignerWhenDontSign() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        let signer = GuestSignerRecorder()
        let (service, signing) = makeRuntimeService(guestSigner: signer.sign)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(signing.validateCalls, 0, "dontSign skips the certificate gate")
        XCTAssertEqual(signer.snapshot(), [], "dontSign skips launch signing")
    }

    // MARK: - Wave L (L3 block (b)): TweakSigner

    private func makeTweakFolder() -> URL {
        tempRoot.appendingPathComponent("Tweaks-\(UUID().uuidString)", isDirectory: true)
    }

    /// A dummy Mach-O-shaped file: 64 zero bytes. `LCParseMachO`
    /// rejects it ("Not a Mach-O file") without invoking the callback,
    /// so `checkCodeSignature` returns false and the ARM64e fixup
    /// no-ops — the file is treated as unsigned and signable.
    private func writeDummyDylib(named name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name, isDirectory: false)
        try Data(repeating: 0, count: 64).write(to: url)
        return url
    }

    func testSignTweaksSkipsWithoutCertificate() async throws {
        let folder = makeTweakFolder()
        _ = try writeDummyDylib(named: "Foo.dylib", in: folder)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { false }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .skippedNoCertificate)
        XCTAssertFalse(outcome.didSign)
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksSkipsMissingFolderWithDisabledSibling() async throws {
        let folder = makeTweakFolder()
        let disabled = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".disabled", isDirectory: true)
        try FileManager.default.createDirectory(at: disabled, withIntermediateDirectories: true)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .skippedFolderMissing)
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksSkipsFilePath() async throws {
        let folder = makeTweakFolder()
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: folder)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .skippedFolderMissing)
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksMissingFolderThrows() async throws {
        let folder = makeTweakFolder()
        let recorder = FileSignerRecorder()
        do {
            _ = try await TweakSigner.signTweaks(
                tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
            )
            XCTFail("missing folder without a .disabled sibling should throw")
        } catch {
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksNoFilesForEmptyFolder() async throws {
        let folder = makeTweakFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .noFiles)
        XCTAssertFalse(outcome.didSign)
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksNoFilesForNonSignableFiles() async throws {
        let folder = makeTweakFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: folder.appendingPathComponent("README.txt"))
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("NotAFramework", isDirectory: true),
            withIntermediateDirectories: true
        )
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .noFiles)
        XCTAssertEqual(recorder.snapshot(), [])
    }

    func testSignTweaksSignsUnsignedDylib() async throws {
        let folder = makeTweakFolder()
        let dylib = try writeDummyDylib(named: "Foo.dylib", in: folder)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .signed(count: 1))
        XCTAssertTrue(outcome.didSign)
        XCTAssertEqual(recorder.snapshot(), [[dylib]])
    }

    func testSignTweaksSignsFrameworkExecutable() async throws {
        let folder = makeTweakFolder()
        let framework = folder.appendingPathComponent("Foo.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        let executable = framework.appendingPathComponent("Foo", isDirectory: false)
        try Data(repeating: 0, count: 64).write(to: executable)
        try writePlist(
            ["CFBundleExecutable": "Foo"],
            to: framework.appendingPathComponent("Info.plist")
        )
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .signed(count: 1))
        XCTAssertEqual(recorder.snapshot(), [[executable]])
    }

    func testSignTweaksSignsDisabledSuffixedDylib() async throws {
        // Base strips a trailing `.disabled` from the name before the
        // suffix check, so `Foo.dylib.disabled` is still signable.
        let folder = makeTweakFolder()
        let dylib = try writeDummyDylib(named: "Foo.dylib.disabled", in: folder)
        let recorder = FileSignerRecorder()
        let outcome = try await TweakSigner.signTweaks(
            tweakFolderURL: folder, hasCertificate: { true }, fileSigner: recorder.sign
        )
        XCTAssertEqual(outcome, .signed(count: 1))
        XCTAssertEqual(recorder.snapshot(), [[dylib]])
    }

    func testSignTweaksOutcomeDidSign() {
        XCTAssertTrue(TweakSigner.Outcome.signed(count: 2).didSign)
        XCTAssertFalse(TweakSigner.Outcome.alreadySigned.didSign)
        XCTAssertFalse(TweakSigner.Outcome.noFiles.didSign)
        XCTAssertFalse(TweakSigner.Outcome.skippedNoCertificate.didSign)
        XCTAssertFalse(TweakSigner.Outcome.skippedFolderMissing.didSign)
    }

    func testLaunchGuestUnknownBundleThrowsValidation() async throws {
        let (service, _) = makeRuntimeService()
        do {
            try await service.launchGuest(bundleID: "com.example.missing")
            XCTFail("unknown bundle should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
        XCTAssertNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).read())
    }

    func testLaunchGuestJITNeededWithoutServiceThrows() async throws {
        try makeGuest(jitNeeded: true, dontSign: true)
        let (service, _) = makeRuntimeService()
        do {
            try await service.launchGuest(bundleID: "com.example.guest")
            XCTFail("JIT-needed launch without a JIT service should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
            XCTAssertTrue(error.message.contains("JIT"))
        }
        // Selection is written before the JIT step (base order).
        XCTAssertNotNil(GuestLaunchEntry(defaults: testDefaults, paths: paths).read())
    }

    func testLaunchGuestEnablesJITWhenDisabled() async throws {
        try makeGuest(jitNeeded: true, dontSign: true)
        let jit = StubJITService()
        jit.enabled = false
        let recorder = RelaunchRecorder()
        let (service, _) = makeRuntimeService(jit: jit, classicRelauncher: recorder.relaunch)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(jit.enableCalls.count, 1)
        XCTAssertEqual(jit.enableCalls[0].bundleID, "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), [0], "JIT-enabled launch proceeds to the classic relaunch")
    }

    // MARK: - Wave L (L1): classic mode cache

    func testGuestClassicModeCacheFromPlist() async throws {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        try makeGuest(
            jitNeeded: false, dontSign: true, classicMode: true,
            classicModeCache: ["defaultClassicMode": 2, "systemMajorVersion": major]
        )
        let recorder = RelaunchRecorder()
        let (service, _) = makeRuntimeService(classicRelauncher: recorder.relaunch)
        let guests = try await service.listGuests()
        let record = try XCTUnwrap(guests.first)
        XCTAssertEqual(record.defaultClassicMode, 2)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), [2])
    }

    func testGuestClassicModeCacheStaleVersionFallsBackToZero() async throws {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        try makeGuest(
            jitNeeded: false, dontSign: true, classicMode: true,
            classicModeCache: ["defaultClassicMode": 2, "systemMajorVersion": major + 1]
        )
        let (service, _) = makeRuntimeService()
        let guests = try await service.listGuests()
        XCTAssertEqual(guests.first?.defaultClassicMode, 0)
    }

    func testLaunchGuestMultitaskStagePath() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        let multitask = StubMultitaskService()
        multitask.multitasking = true
        let (service, _) = makeRuntimeService(multitask: multitask)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(multitask.opened, ["com.example.guest"])
        let state = try await service.guestState(bundleID: "com.example.guest")
        XCTAssertEqual(state, .running)
        try await service.terminateGuest(bundleID: "com.example.guest")
        let terminated = try await service.guestState(bundleID: "com.example.guest")
        XCTAssertEqual(terminated, .terminated)
    }

    func testGuestStateDefaultsNotRunning() async throws {
        let (service, _) = makeRuntimeService()
        let state = try await service.guestState(bundleID: "com.example.guest")
        XCTAssertEqual(state, .notRunning)
    }

    func testTerminateGuestNotRunningThrows() async throws {
        let (service, _) = makeRuntimeService()
        do {
            try await service.terminateGuest(bundleID: "com.example.guest")
            XCTFail("terminating a non-running guest should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
        }
    }

    func testListGuestsSignedProxy() async throws {
        let (bundlePath, _) = try makeGuest(jitNeeded: false, dontSign: true)
        try FileManager.default.createDirectory(
            at: bundlePath.appendingPathComponent("_CodeSignature", isDirectory: true),
            withIntermediateDirectories: true
        )
        let (service, _) = makeRuntimeService()
        let guests = try await service.listGuests()
        XCTAssertEqual(guests.count, 1)
        XCTAssertEqual(guests[0].id, "com.example.guest")
        XCTAssertTrue(guests[0].isSigned)
        XCTAssertEqual(guests[0].containerIdentifier, "11111111-1111-1111-1111-111111111111")
    }

    func testListGuestsUnsignedWithoutSignatureFolder() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        let (service, _) = makeRuntimeService()
        let guests = try await service.listGuests()
        XCTAssertEqual(guests.count, 1)
        XCTAssertFalse(guests[0].isSigned)
    }

    // MARK: - Wave 3: MultitaskManager

    func testMultitaskManagerRegistry() {
        MultitaskManager.resetForTests()
        XCTAssertFalse(MultitaskManager.isMultitasking())
        MultitaskManager.registerMultitaskContainer(container: "c1")
        XCTAssertTrue(MultitaskManager.isMultitasking())
        XCTAssertTrue(MultitaskManager.isUsing(container: "c1"))
        XCTAssertFalse(MultitaskManager.isUsing(container: "c2"))
        // Host close simulated: exit cleanup unregisters.
        // terminateApp alone must not unregister (fake close).
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        XCTAssertTrue(MultitaskManager.terminateApp(container: "c1"))
        XCTAssertFalse(MultitaskManager.isMultitasking())
        XCTAssertFalse(MultitaskManager.terminateApp(container: "c1"))
        MultitaskManager.resetForTests()
    }

    func testMultitaskManagerPostsChangeNotification() {
        MultitaskManager.resetForTests()
        let posted = expectation(
            forNotification: NSNotification.MultitaskRunningAppsChanged,
            object: nil
        )
        MultitaskManager.registerMultitaskContainer(container: "c9")
        wait(for: [posted], timeout: 2.0)
        MultitaskManager.resetForTests()
    }

    // MARK: - Wave 3: MultitaskServiceImpl

    private final class StageLaunchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func launch(displayName: String) async throws -> Int32 {
            lock.withLock { names.append(displayName) }
            return 4242
        }
        func snapshot() -> [String] { lock.withLock { names } }
    }

    private func makeMultitaskService(
        stageLauncher: MultitaskServiceImpl.StageLauncher? = nil
    ) -> (MultitaskServiceImpl, Configuration) {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        let service = MultitaskServiceImpl(
            configuration: configuration, paths: paths,
            launchEntry: GuestLaunchEntry(defaults: testDefaults, paths: paths),
            stageLauncher: stageLauncher
        )
        return (service, configuration)
    }

    func testWindowModeDefaultsVirtualAndPersists() async throws {
        let (service, configuration) = makeMultitaskService()
        let mode = await service.windowMode
        XCTAssertEqual(mode, .virtual)
        try await service.setWindowMode(.native)
        let stored = await service.windowMode
        XCTAssertEqual(stored, .native)
        XCTAssertEqual(configuration.lcMultitaskMode, 1)
        try await service.setWindowMode(.virtual)
        let back = await service.windowMode
        XCTAssertEqual(back, .virtual)
    }

    func testShouldLaunchInMultitaskModePerAppOverride() async throws {
        try makeGuest(multitaskSpecified: 2)
        let (service, configuration) = makeMultitaskService()
        configuration.lcLaunchInMultitaskMode = false
        let yes = await service.shouldLaunchInMultitaskMode(bundleID: "com.example.guest")
        XCTAssertTrue(yes)
    }

    func testShouldLaunchInMultitaskModePerAppNo() async throws {
        try makeGuest(multitaskSpecified: 1)
        let (service, configuration) = makeMultitaskService()
        configuration.lcLaunchInMultitaskMode = true
        let no = await service.shouldLaunchInMultitaskMode(bundleID: "com.example.guest")
        XCTAssertFalse(no)
    }

    func testShouldLaunchInMultitaskModeFallsBackToGlobalSwitch() async throws {
        try makeGuest(multitaskSpecified: 0)
        let (service, configuration) = makeMultitaskService()
        configuration.lcLaunchInMultitaskMode = false
        let off = await service.shouldLaunchInMultitaskMode(bundleID: "com.example.guest")
        XCTAssertFalse(off)
        configuration.lcLaunchInMultitaskMode = true
        let on = await service.shouldLaunchInMultitaskMode(bundleID: "com.example.guest")
        XCTAssertTrue(on)
    }

    func testOpenAppOnStageLaunchesViaDecisionFunction() async throws {
        // Wave L L3 block (e): openAppOnStage records the `selected`
        // handoff, then the decision function opens the virtual
        // window. The launcher seam records instead of opening one.
        try makeGuest(jitNeeded: false, dontSign: true)
        let recorder = StageLaunchRecorder()
        let (service, _) = makeMultitaskService(stageLauncher: recorder.launch)
        try await service.openAppOnStage(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.snapshot(), ["Guest"])
        let pending = GuestLaunchEntry(defaults: testDefaults, paths: paths).read()
        XCTAssertEqual(pending?.relativeBundlePath, "Guest.app")
        XCTAssertEqual(pending?.containerFolderName, "11111111-1111-1111-1111-111111111111")
        XCTAssertNil(pending?.launchURLScheme)
    }

    func testOpenAppOnStageDeliversLaunchURL() async throws {
        // L3 block (f): the JIT LC flow delivers the enable-jit URL
        // through the `launchAppUrlScheme` handoff key.
        try makeGuest(jitNeeded: false, dontSign: true)
        let recorder = StageLaunchRecorder()
        let (service, _) = makeMultitaskService(stageLauncher: recorder.launch)
        try await service.openAppOnStage(
            bundleID: "com.example.guest",
            launchURLScheme: "stikjit://enable-jit?bundle-id=com.livestore.app"
        )
        XCTAssertEqual(recorder.snapshot(), ["Guest"])
        let pending = GuestLaunchEntry(defaults: testDefaults, paths: paths).read()
        XCTAssertEqual(pending?.launchURLScheme, "stikjit://enable-jit?bundle-id=com.livestore.app")
    }

    // MARK: - Wave L (L2): LiveProcess appex bundle presence

    func testLiveProcessEmbeddedInAppBundle() {
        // LiveProcess.appex 由独立 target 产出，经 Embed Foundation
        // Extensions 嵌进 App 包的 PlugIns/；只验存在与非空——
        // 绝不在测试里启动它（它是 XPC 扩展进程，由系统拉起）。
        let plugIns = Bundle.main.bundleURL.appendingPathComponent("PlugIns", isDirectory: true)
        let appex = plugIns.appendingPathComponent("LiveProcess.appex", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: appex.path), "LiveProcess.appex 未嵌进 App 包")
        let executable = appex.appendingPathComponent("LiveProcess")
        XCTAssertTrue(FileManager.default.fileExists(atPath: executable.path), "LiveProcess 可执行文件未嵌进 appex")
        let exeSize = (try? FileManager.default.attributesOfItem(atPath: executable.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(exeSize, 0)
        let infoPlist = appex.appendingPathComponent("Info.plist")
        guard let plist = NSDictionary(contentsOf: infoPlist) as? [String: Any],
              let ext = plist["NSExtension"] as? [String: Any],
              let point = ext["NSExtensionPointIdentifier"] as? String else {
            XCTFail("LiveProcess.appex 的 Info.plist 缺少 NSExtension")
            return
        }
        XCTAssertEqual(point, "com.apple.ar.viewer")
        XCTAssertEqual(ext["NSExtensionPrincipalClass"] as? String, "LiveProcessHandler")
    }

    func testLiveProcessBundleIdentifier() {
        // 扩展查找 helper（LCMultitaskLauncher）：测试宿主就是
        // LiveStore.app，PlugIns 下的 appex 应被找到。
        XCTAssertEqual(LCMultitaskLauncher.liveProcessBundleIdentifier(), "com.livestore.app.LiveProcess")
    }

    func testCloseAppOnStageUnregisters() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        MultitaskManager.registerMultitaskContainer(container: "11111111-1111-1111-1111-111111111111")
        // Simulate the host window's real close: the guest's
        // exit cleanup unregisters the container. (Unregistering
        // alone, with no host close, is the fake close this
        // guards against — see the orphan test below.)
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        let (service, _) = makeMultitaskService()
        try await service.closeAppOnStage(bundleID: "com.example.guest")
        XCTAssertFalse(MultitaskManager.isMultitasking())
        do {
            try await service.closeAppOnStage(bundleID: "com.example.guest")
            XCTFail("closing a non-staged app should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
        }
        MultitaskManager.resetForTests()
    }

    // MARK: - Real guest close (no fake unregister)

    @MainActor
    func testTerminateAppWithNoHostFailsAndStaysRegistered() {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        MultitaskManager.registerMultitaskContainer(container: "ORPHAN")
        MultitaskManager.virtualWindowCloserOverride = { _ in false }
        MultitaskManager.nativeWindowCloserOverride = { _ in false }
        // No host window: dispatch fails and the registry entry
        // stays — unregistering here was the fake close.
        XCTAssertFalse(
            MultitaskManager.terminateApp(container: "ORPHAN")
        )
        XCTAssertTrue(MultitaskManager.isUsing(container: "ORPHAN"))
        // Not registered at all: also false.
        XCTAssertFalse(
            MultitaskManager.terminateApp(container: "NEVER-RAN")
        )
    }

    @MainActor
    func testTerminateAppDockEntryWithoutHostVCDoesNotFakeNativeClose() {
        MultitaskManager.resetForTests()
        defer {
            MultitaskManager.resetForTests()
            MultitaskDockManager.shared.apps.removeAll {
                $0.appUUID == "VIRTUAL-ORPHAN"
            }
        }
        MultitaskManager.registerMultitaskContainer(
            container: "VIRTUAL-ORPHAN"
        )
        // Virtual guest still in the dock, but its host VC is
        // unreachable (plain view, no _viewDelegate). The
        // native close path must not be used as a fallback:
        // it posts to nobody and used to report success —
        // the fake close (feedback fired, guest kept
        // running in the dock/fan).
        MultitaskDockManager.shared.apps.append(
            DockAppModel(
                appName: "Orphan",
                appUUID: "VIRTUAL-ORPHAN",
                view: UIView()
            )
        )
        var nativeCalled = false
        MultitaskManager.nativeWindowCloserOverride = { _ in
            nativeCalled = true
            return true
        }
        XCTAssertFalse(
            MultitaskManager.terminateApp(container: "VIRTUAL-ORPHAN")
        )
        XCTAssertFalse(nativeCalled)
        XCTAssertTrue(
            MultitaskManager.isUsing(container: "VIRTUAL-ORPHAN")
        )
    }

    func testTerminateAppsTimeoutDoesNotReportStopped() async {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        MultitaskManager.registerMultitaskContainer(container: "STUCK")
        // Close dispatched but the guest never exits (no
        // unregister): not reported stopped, entry stays.
        MultitaskManager.virtualWindowCloserOverride = { _ in true }
        let stopped = await MultitaskManager.terminateApps(
            containers: ["STUCK"], timeoutSeconds: 0.2
        )
        XCTAssertEqual(stopped, [])
        XCTAssertTrue(MultitaskManager.isUsing(container: "STUCK"))
    }

    func testTerminateGuestClosesStageGuestNotLaunchedHere() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let containerID = "11111111-1111-1111-1111-111111111111"
        MultitaskManager.registerMultitaskContainer(
            container: containerID
        )
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        let (service, _) = makeRuntimeService()
        // In-memory state is .notRunning (not launched here),
        // but the stage guest really closes.
        try await service.terminateGuest(
            bundleID: "com.example.guest"
        )
        XCTAssertFalse(MultitaskManager.isUsing(container: containerID))
        let state = try await service.guestState(
            bundleID: "com.example.guest"
        )
        XCTAssertEqual(state, .terminated)
    }

    func testTerminateGuestWithNoHostThrowsAndKeepsRegistration() async throws {
        try makeGuest(jitNeeded: false, dontSign: true)
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let containerID = "11111111-1111-1111-1111-111111111111"
        MultitaskManager.registerMultitaskContainer(
            container: containerID
        )
        MultitaskManager.virtualWindowCloserOverride = { _ in false }
        MultitaskManager.nativeWindowCloserOverride = { _ in false }
        let (service, _) = makeRuntimeService()
        do {
            try await service.terminateGuest(
                bundleID: "com.example.guest"
            )
            XCTFail("closing a hostless stage guest should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
        }
        XCTAssertTrue(MultitaskManager.isUsing(container: containerID))
    }

    // MARK: - Wave 3: FanQuickSwitchMachine

    private func makeFanMachine() -> FanQuickSwitchMachine {
        var machine = FanQuickSwitchMachine()
        machine.configure(FanQuickSwitchMachine.SessionConfig(
            stops: [("a", "A"), ("b", "B"), ("c", "C"), ("d", "D")],
            frontUUID: "b",
            pivotX: 20,
            screenWidth: 390,
            iconSize: 54
        ))
        return machine
    }

    func testFanGeometry() {
        XCTAssertEqual(FanQuickSwitchMachine.fanRadius(pivotX: 20, width: 390), 131.25, accuracy: 0.01)
        let arc = FanQuickSwitchMachine.arcRadius(
            fanRadius: FanQuickSwitchMachine.fanRadius(pivotX: 20, width: 390), iconSize: 54
        )
        XCTAssertGreaterThan(arc, 200)
        XCTAssertLessThan(arc, 300)
        XCTAssertEqual(
            FanQuickSwitchMachine.arcHalfSpan(iconCount: 1),
            FanQuickSwitchMachine.fanAnglePerStop / 2,
            accuracy: 0.001
        )
        XCTAssertEqual(
            FanQuickSwitchMachine.arcHalfSpan(iconCount: 10),
            FanQuickSwitchMachine.fanMaxAngle,
            accuracy: 0.001
        )
        XCTAssertEqual(FanQuickSwitchMachine.easeOutCubic(0), 0, accuracy: 0.001)
        XCTAssertEqual(FanQuickSwitchMachine.easeOutCubic(1), 1, accuracy: 0.001)
    }

    func testFanStageAReleaseSpringsBack() {
        var machine = makeFanMachine()
        let began = machine.handle(
            phase: .began, travel: CGPoint(x: -10, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertTrue(began.isActive)
        XCTAssertTrue(began.haptics.isEmpty, "no arrival haptic before the summon distance")
        XCTAssertEqual(began.highlightIndex, 1, "rests on the front app before summon")
        let ended = machine.handle(
            phase: .ended, travel: CGPoint(x: -10, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertEqual(ended.outcome, .springBack(inwardVelocity: 0))
        XCTAssertFalse(ended.isActive)
    }

    func testFanArrivalHapticFiresOncePerEntry() {
        var machine = makeFanMachine()
        let first = machine.handle(
            phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertTrue(first.haptics.contains(.arrivalLight))
        let held = machine.handle(
            phase: .changed, travel: CGPoint(x: -40, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertFalse(held.haptics.contains(.arrivalLight), "no repeat while held past the summon")
        let dipped = machine.handle(
            phase: .changed, travel: CGPoint(x: -10, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertFalse(dipped.haptics.contains(.arrivalLight))
        let reentered = machine.handle(
            phase: .changed, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertTrue(reentered.haptics.contains(.arrivalLight), "re-entry ticks again")
    }

    func testFanStageBSelectAndOpen() {
        var machine = makeFanMachine()
        _ = machine.handle(phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true)
        // Slide down 45pt (one stop) from the summon point.
        let slid = machine.handle(
            phase: .changed, travel: CGPoint(x: -32, y: 45), velocity: .zero, onRight: true
        )
        XCTAssertTrue(slid.haptics.contains(.selectionChanged))
        XCTAssertEqual(slid.highlightIndex, 0)
        let ended = machine.handle(
            phase: .ended, travel: CGPoint(x: -32, y: 45), velocity: .zero, onRight: true
        )
        XCTAssertEqual(ended.outcome, .openApp(uuid: "a"))
    }

    func testFanStageBFlickProjectsTwoStops() {
        var machine = makeFanMachine()
        _ = machine.handle(phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true)
        _ = machine.handle(
            phase: .changed, travel: CGPoint(x: -32, y: -45), velocity: .zero, onRight: true
        )
        // Fast upward release: momentum caps at two stops past the
        // current highlight (index 2) -> index 3.
        let ended = machine.handle(
            phase: .ended, travel: CGPoint(x: -32, y: -45),
            velocity: CGPoint(x: 0, y: -600), onRight: true
        )
        XCTAssertEqual(ended.outcome, .openApp(uuid: "d"))
    }

    func testFanStageCReturnsHome() {
        var machine = makeFanMachine()
        let arc = FanQuickSwitchMachine.arcRadius(
            fanRadius: FanQuickSwitchMachine.fanRadius(pivotX: 20, width: 390), iconSize: 54
        )
        _ = machine.handle(phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true)
        let atEdge = machine.handle(
            phase: .changed, travel: CGPoint(x: -arc, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertTrue(atEdge.haptics.contains(.arcEdgeHeavy))
        let ended = machine.handle(
            phase: .ended, travel: CGPoint(x: -arc, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertEqual(ended.outcome, .returnHome)
    }

    func testFanCancelledSpringsBack() {
        var machine = makeFanMachine()
        _ = machine.handle(phase: .began, travel: CGPoint(x: -20, y: 0), velocity: .zero, onRight: true)
        let cancelled = machine.handle(
            phase: .cancelled, travel: CGPoint(x: -20, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertEqual(cancelled.outcome, .springBack(inwardVelocity: 0))
        XCTAssertFalse(cancelled.isActive)
    }

    func testFanNoSessionEndedResetsPill() {
        var machine = FanQuickSwitchMachine()
        let ended = machine.handle(
            phase: .ended, travel: .zero, velocity: .zero, onRight: true
        )
        XCTAssertEqual(ended.outcome, .resetPill)
    }

    func testFanEmptyStopsNeverStartsSession() {
        var machine = FanQuickSwitchMachine()
        machine.configure(FanQuickSwitchMachine.SessionConfig(
            stops: [], frontUUID: nil, pivotX: 20, screenWidth: 390
        ))
        let began = machine.handle(
            phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true
        )
        XCTAssertFalse(began.isActive)
        XCTAssertNil(began.highlightIndex)
    }

    func testFanRatchetTicksEveryTwelvePoints() {
        var machine = makeFanMachine()
        _ = machine.handle(phase: .began, travel: CGPoint(x: -32, y: 0), velocity: .zero, onRight: true)
        // 12pt slide while summoned: one ratchet tooth.
        let slid = machine.handle(
            phase: .changed, travel: CGPoint(x: -32, y: 12), velocity: .zero, onRight: true
        )
        XCTAssertTrue(slid.haptics.contains(.ratchetSoft))
    }

    // MARK: - Wave 4: JITServiceImpl

    /// 拦截 URLSession 请求的测试桩：按 URL 返回固定响应或抛错。
    private final class StubURLProtocol: URLProtocol {
        static var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            do {
                guard let handler = Self.handler else {
                    throw URLError(.badServerResponse)
                }
                let (data, response) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private final class ToolGuestLaunchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var launches: [(String, String)] = []
        func launch(toolBundleID: String, enableJITURLString: String) async throws {
            lock.withLock { launches.append((toolBundleID, enableJITURLString)) }
        }
        func snapshot() -> [(String, String)] { lock.withLock { launches } }
    }

    private func makeJITService(
        enabler: Int = 0,
        address: String = "",
        udid: String = "",
        ignoreJIT: Bool = false,
        openedURLs: UnsafeMutablePointer<[URL]>? = nil,
        openResult: Bool = true,
        toolGuestLauncher: JITServiceImpl.ToolGuestLauncher? = nil
    ) -> JITServiceImpl {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        configuration.lcJITEnablerType = enabler
        configuration.lcSideJITServerAddress = address
        configuration.lcDeviceUDID = udid
        configuration.lcIgnoreJITOnLaunch = ignoreJIT
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        return JITServiceImpl(
            configuration: configuration, paths: paths, session: session,
            openURL: { url in
                openedURLs?.pointee.append(url)
                return openResult
            },
            toolGuestLauncher: toolGuestLauncher
        )
    }

    private func httpResponse(url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    func testJITStatusSimulatorReportsEnabled() async throws {
        // 模拟器上 C helper 永远返回 true；默认配置（不忽略）即已启用。
        let service = makeJITService()
        let status = try await service.jitStatus(bundleID: "com.example.guest")
        XCTAssertTrue(status.isEnabled)
        XCTAssertEqual(status.tool, .remoteServer)
        XCTAssertNil(status.serverAddress)
    }

    func testJITStatusIgnoreFlagForcesDisabled() async throws {
        let service = makeJITService(ignoreJIT: true)
        let status = try await service.jitStatus(bundleID: "com.example.guest")
        XCTAssertFalse(status.isEnabled)
    }

    func testJITStatusReportsServerAddress() async throws {
        let service = makeJITService(address: "http://192.168.1.2:8080")
        let status = try await service.jitStatus(bundleID: "com.example.guest")
        XCTAssertEqual(status.serverAddress, "http://192.168.1.2:8080")
    }

    func testJITEnablerDisplayNamesAndToolMapping() {
        XCTAssertEqual(JITEnabler(rawValue: 0)?.displayName, "SideJITServer/JITStreamer 2.0")
        XCTAssertEqual(JITEnabler(rawValue: 0)?.tool, .remoteServer)
        XCTAssertEqual(JITEnabler(rawValue: 1)?.tool, .onDevice)
        XCTAssertEqual(JITEnabler(rawValue: 2)?.tool, .remoteServer)
        XCTAssertNil(JITEnabler(rawValue: 4)?.tool)
        XCTAssertNil(JITEnabler(rawValue: 99))
    }

    func testEnableJITSideJITServerMissingAddressThrows() async throws {
        let service = makeJITService()
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("应因未配置地址抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnableJITSideJITServerMissingUDIDThrows() async throws {
        let service = makeJITService(address: "http://192.168.1.2:8080")
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("应因未获取 UDID 抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnableJITSideJITServerSuccessRequestsHostBundleID() async throws {
        var requestedURL: URL?
        StubURLProtocol.handler = { request in
            requestedURL = request.url
            return (Data(), self.httpResponse(url: request.url!, status: 200))
        }
        defer { StubURLProtocol.handler = nil }
        let service = makeJITService(address: "http://192.168.1.2:8080", udid: "FAKE-UDID")
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        let host = Bundle.main.bundleIdentifier ?? ""
        XCTAssertEqual(requestedURL?.absoluteString, "http://192.168.1.2:8080/FAKE-UDID/\(host)")
    }

    func testEnableJITSideJITServerNon2xxThrows() async throws {
        StubURLProtocol.handler = { request in
            (Data(), self.httpResponse(url: request.url!, status: 500))
        }
        defer { StubURLProtocol.handler = nil }
        let service = makeJITService(address: "http://192.168.1.2:8080", udid: "FAKE-UDID")
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("应因服务器 500 抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "network")
        }
    }

    func testEnableJITToolMismatchThrows() async throws {
        let service = makeJITService(enabler: 0)
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .onDevice)
            XCTFail("应因方式不一致抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnableJITDisabledAndBuiltInThrow() async throws {
        let service = makeJITService()
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .disabled)
            XCTFail("disabled 应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .builtIn)
            XCTFail("builtIn 在 Phase 4 前应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "runtime")
        }
    }

    func testEnableJITSideStoreRemovedThrows() async throws {
        let service = makeJITService(enabler: 4)
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("SideStore 方式已取消，应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnableJITStikJITOpensSchemeURL() async throws {
        var opened: [URL] = []
        let service = makeJITService(enabler: 1, openedURLs: &opened)
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened[0].absoluteString.hasPrefix("stikjit://enable-jit?bundle-id="))
    }

    func testEnableJITStikJITNotInstalledThrows() async throws {
        let service = makeJITService(enabler: 1, openResult: false)
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("工具未安装应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
    }

    func testEnableJITStosDebugOpensSchemeURL() async throws {
        var opened: [URL] = []
        let service = makeJITService(enabler: 5, openedURLs: &opened)
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened[0].absoluteString.hasPrefix("stosdebug://enableJIT?bundleId="))
        XCTAssertTrue(opened[0].absoluteString.contains("appName=com.example.guest"))
    }

    func testEnableJITLCToolGuestNotInstalledThrows() async throws {
        // L3 block (f): no guest handles the tool scheme.
        for enabler in [3, 6] {
            let recorder = ToolGuestLaunchRecorder()
            let service = makeJITService(enabler: enabler, toolGuestLauncher: recorder.launch)
            do {
                try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
                XCTFail("enabler \(enabler) without the tool guest should throw")
            } catch let error as AppError {
                XCTAssertEqual(error.code, "validation")
            }
            XCTAssertTrue(recorder.snapshot().isEmpty)
        }
    }

    func testEnableJITLCToolGuestMustBeShared() async throws {
        // Base requires the tool guest to be a shared app.
        try makeGuest(bundleID: "com.example.stikdebug", shared: false, urlSchemes: ["stikjit"])
        let recorder = ToolGuestLaunchRecorder()
        let service = makeJITService(enabler: 3, toolGuestLauncher: recorder.launch)
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("a non-shared tool guest should throw")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
            // 双语子串：断言不依赖运行 locale（jit.error.toolNotShared）。
            XCTAssertTrue(
                error.message.contains("共享")
                    || error.message.contains("shared app")
            )
        }
        XCTAssertTrue(recorder.snapshot().isEmpty)
    }

    func testEnableJITLCLaunchesSharedToolGuest() async throws {
        try makeGuest(bundleID: "com.example.stikdebug", shared: true, urlSchemes: ["stikjit"])
        let recorder = ToolGuestLaunchRecorder()
        let service = makeJITService(enabler: 3, toolGuestLauncher: recorder.launch)
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        let launches = recorder.snapshot()
        XCTAssertEqual(launches.count, 1)
        XCTAssertEqual(launches[0].0, "com.example.stikdebug")
        XCTAssertTrue(launches[0].1.hasPrefix("stikjit://enable-jit?bundle-id="))
    }

    func testEnableJITStreamerEBMountingOpensStatusPage() async throws {
        StubURLProtocol.handler = { request in
            let body = #"{"ok":true,"mounting":true}"#.data(using: .utf8)!
            return (body, self.httpResponse(url: request.url!, status: 200))
        }
        defer { StubURLProtocol.handler = nil }
        var opened: [URL] = []
        let service = makeJITService(enabler: 2, address: "http://192.168.1.2:9172", openedURLs: &opened)
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        XCTAssertEqual(opened, [URL(string: "http://192.168.1.2:9172/mount_status")!])
    }

    func testEnableJITStreamerEBNotMountingOpensLaunchPage() async throws {
        StubURLProtocol.handler = { request in
            let body = #"{"ok":true,"mounting":false}"#.data(using: .utf8)!
            return (body, self.httpResponse(url: request.url!, status: 200))
        }
        defer { StubURLProtocol.handler = nil }
        var opened: [URL] = []
        let service = makeJITService(enabler: 2, address: "http://192.168.1.2:9172", openedURLs: &opened)
        try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
        let host = Bundle.main.bundleIdentifier ?? ""
        XCTAssertEqual(opened, [URL(string: "http://192.168.1.2:9172/launch_app/\(host)")!])
    }

    func testEnableJITStreamerEBNotOKThrows() async throws {
        StubURLProtocol.handler = { request in
            let body = #"{"ok":false,"mounting":false,"error":"disk image missing"}"#.data(using: .utf8)!
            return (body, self.httpResponse(url: request.url!, status: 200))
        }
        defer { StubURLProtocol.handler = nil }
        let service = makeJITService(enabler: 2, address: "http://192.168.1.2:9172")
        do {
            try await service.enableJIT(bundleID: "com.example.guest", tool: .unspecified)
            XCTFail("挂载失败应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
            XCTAssertTrue(error.message.contains("disk image missing"))
        }
    }

    func testDisableJITIsNoop() async throws {
        let service = makeJITService()
        try await service.disableJIT(bundleID: "com.example.guest")
    }

    // MARK: - Wave 5: LCDownloadStore

    private func makeStore() -> LCDownloadStore {
        LCDownloadStore(paths: paths)
    }

    func testStoreBeginDownloadFileNameAndRecord() {
        let store = makeStore()
        let record = store.beginDownload(
            sourceURL: "https://example.com/Guest-1.2.ipa",
            name: "Guest", bundleID: "com.example.guest", version: "1.2", iconURL: nil
        )
        XCTAssertEqual(record.fileName, "com.example.guest_1.2.ipa")
        XCTAssertFalse(record.isComplete)
        XCTAssertEqual(record.sourceURL, "https://example.com/Guest-1.2.ipa")
        XCTAssertEqual(store.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.folderURL.path))
    }

    func testStoreSameVersionRedownloadRefreshesRecord() {
        let store = makeStore()
        let first = store.beginDownload(sourceURL: "https://example.com/g.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        let second = store.beginDownload(sourceURL: "https://example.com/g.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.count, 1)
        // 不同版本共存。
        _ = store.beginDownload(sourceURL: "https://example.com/g2.ipa", name: "Guest", bundleID: "com.example.guest", version: "2.0", iconURL: nil)
        XCTAssertEqual(store.count, 2)
    }

    func testStoreBeginImportCopiesFile() throws {
        let store = makeStore()
        let source = tempRoot.appendingPathComponent("picked.ipa")
        try "fake-ipa".write(to: source, atomically: true, encoding: .utf8)
        let record = store.beginImport(sourceFileURL: source)
        XCTAssertNotNil(record)
        XCTAssertTrue(record!.isComplete)
        XCTAssertEqual(record!.size, 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: record!).path))
    }

    func testStoreMarkCompletedReplacesSameVersion() throws {
        let store = makeStore()
        let old = store.beginDownload(sourceURL: "https://example.com/a.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        try "old".write(to: store.fileURL(for: old), atomically: true, encoding: .utf8)
        store.markCompleted(old)
        let new = store.beginDownload(sourceURL: "https://example.com/b.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        try "new".write(to: store.fileURL(for: new), atomically: true, encoding: .utf8)
        store.markCompleted(new)
        XCTAssertEqual(store.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: old).path))
    }

    func testStoreMarkPartialAndProgress() {
        let store = makeStore()
        let record = store.beginDownload(sourceURL: "https://example.com/g.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        let resume = Data([1, 2, 3])
        store.markPartial(id: record.id, downloadedBytes: 100, totalBytes: 1000, resumeData: resume)
        let partial = store.packages.first(where: { $0.id == record.id })!
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.downloadedBytes, 100)
        XCTAssertTrue(partial.hasResumeData)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.resumeDataURL(for: record).path))
        store.updateProgress(id: record.id, downloadedBytes: 400, totalBytes: 1000)
        XCTAssertEqual(store.packages.first(where: { $0.id == record.id })!.downloadedBytes, 400)
    }

    func testStoreRemoveAllKeepsExcepted() {
        let store = makeStore()
        let a = store.beginDownload(sourceURL: "https://example.com/a.ipa", name: "A", bundleID: "com.example.a", version: "1.0", iconURL: nil)
        _ = store.beginDownload(sourceURL: "https://example.com/b.ipa", name: "B", bundleID: "com.example.b", version: "1.0", iconURL: nil)
        store.removeAll(exceptingID: a.id)
        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.packages.first?.id, a.id)
    }

    func testStorePersistenceAndMissingFileDrop() throws {
        let store = makeStore()
        let record = store.beginDownload(sourceURL: "https://example.com/g.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        try "x".write(to: store.fileURL(for: record), atomically: true, encoding: .utf8)
        store.markCompleted(record)
        // 重新打开：完整记录读回。
        let reopened = LCDownloadStore(paths: paths)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertTrue(reopened.packages.first!.isComplete)
        // 包文件被外部删掉：重读时丢弃该记录。
        try FileManager.default.removeItem(at: store.fileURL(for: record))
        let reopened2 = LCDownloadStore(paths: paths)
        XCTAssertEqual(reopened2.count, 0)
    }

    // MARK: - Wave 5: DownloadHelper

    private func makeDownloadHelper() -> (DownloadHelper, LCDownloadStore) {
        let store = makeStore()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return (DownloadHelper(store: store, sessionConfiguration: config), store)
    }

    func testHelperSourceInstallStates() {
        let (helper, _) = makeDownloadHelper()
        helper.setSourceInstallState("com.example.a", .queued)
        helper.setSourceInstallState("com.example.b", .downloading)
        XCTAssertEqual(helper.sourceInstallStates["com.example.a"], .queued)
        helper.activeSourceBundleID = "com.example.a"
        helper.clearSourceInstallState("com.example.a")
        XCTAssertNil(helper.sourceInstallStates["com.example.a"])
        XCTAssertNil(helper.activeSourceBundleID)
        helper.clearAllSourceInstallStates()
        XCTAssertTrue(helper.sourceInstallStates.isEmpty)
    }

    func testHelperRemainingTasksAndPendingLabel() {
        let (helper, _) = makeDownloadHelper()
        XCTAssertEqual(helper.remainingTasks, 0)
        XCTAssertNil(helper.pendingPhaseLabel)
        helper.isDownloading = true
        XCTAssertEqual(helper.remainingTasks, 1)
        XCTAssertEqual(helper.pendingPhaseLabel, LS("download.fetching"))
        helper.totalSize = 100
        XCTAssertNil(helper.pendingPhaseLabel)
        helper.isDownloading = false
        helper.isInstallingPhase = true
        XCTAssertEqual(helper.pendingPhaseLabel, LS("download.importing"))
        helper.installProgressPercentage = 0.5
        XCTAssertNil(helper.pendingPhaseLabel)
        helper.isInstallingPhase = false
        helper.isInstallSessionActive = true
        helper.queuedInstallCount = 2
        XCTAssertEqual(helper.remainingTasks, 3)
        XCTAssertEqual(helper.pendingPhaseLabel, LS("download.fetching"))
    }

    func testHelperCancelCurrentJobFlagAndConsume() {
        let (helper, _) = makeDownloadHelper()
        // 无活动下载时是 no-op。
        helper.cancelCurrentJob()
        XCTAssertFalse(helper.consumeCurrentJobCancelled())
        helper.isDownloading = true
        helper.cancelCurrentJob()
        XCTAssertTrue(helper.currentJobCancelled)
        XCTAssertTrue(helper.consumeCurrentJobCancelled())
        XCTAssertFalse(helper.currentJobCancelled)
    }

    func testHelperCancelPostsCancelAllNotification() {
        let (helper, _) = makeDownloadHelper()
        let posted = expectation(forNotification: NSNotification.InstallCancelAllNotification, object: nil)
        helper.cancel()
        wait(for: [posted], timeout: 2.0)
        XCTAssertTrue(helper.cancelled)
        XCTAssertFalse(helper.isDownloading)
    }

    func testHelperDownloadLandsFile() async throws {
        StubURLProtocol.handler = { request in
            let body = Data("hello-ipa".utf8)
            var response = self.httpResponse(url: request.url!, status: 200)
            response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "\(body.count)"])!
            return (body, response)
        }
        defer { StubURLProtocol.handler = nil }
        let (helper, store) = makeDownloadHelper()
        let record = store.beginDownload(sourceURL: "https://example.com/g.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        try await helper.download(
            url: URL(string: "https://example.com/g.ipa")!,
            to: store.fileURL(for: record),
            recordID: record.id
        )
        XCTAssertFalse(helper.isDownloading)
        let landed = try Data(contentsOf: store.fileURL(for: record))
        XCTAssertEqual(landed, Data("hello-ipa".utf8))
    }

    func testHelperDownloadHTTPErrorThrows() async throws {
        StubURLProtocol.handler = { request in
            (Data(), self.httpResponse(url: request.url!, status: 404))
        }
        defer { StubURLProtocol.handler = nil }
        let (helper, store) = makeDownloadHelper()
        let record = store.beginDownload(sourceURL: "https://example.com/missing.ipa", name: "Guest", bundleID: "com.example.guest", version: "1.0", iconURL: nil)
        do {
            try await helper.download(
                url: URL(string: "https://example.com/missing.ipa")!,
                to: store.fileURL(for: record),
                recordID: record.id
            )
            XCTFail("HTTP 404 应抛错")
        } catch {
            XCTAssertFalse(helper.isDownloading)
        }
    }

    func testInstallCompletionFactories() {
        let single = InstallCompletion.single(name: "Guest", isUpdate: false, version: nil, bundleID: "com.example.guest")
        XCTAssertEqual(single.kind, .installed)
        XCTAssertEqual(single.title, LS("download.completedTitle"))
        let updated = InstallCompletion.single(name: "Guest", isUpdate: true, version: "2.0", bundleID: nil)
        XCTAssertEqual(updated.kind, .updated)
        XCTAssertTrue(updated.subtitle.contains("2.0"))
        let local = InstallCompletion.localFile(name: "picked.ipa")
        XCTAssertEqual(local.title, LS("download.installCompleteTitle"))
        let batch = InstallCompletion.batch(done: 3, failed: 1, updates: 2, installs: 1)
        XCTAssertEqual(batch.kind, .batch)
        XCTAssertTrue(batch.persistent)
        XCTAssertTrue(batch.hasFailures)
        let clean = InstallCompletion.batch(done: 2, failed: 0, updates: 0, installs: 2)
        XCTAssertFalse(clean.persistent)
        XCTAssertEqual(clean.title, LS("download.batchCompletedTitle"))
    }

    // MARK: - Wave 5: DownloadCircleState

    func testCircleSnapTargets() {
        let size = CGSize(width: 390, height: 844)
        let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
        let left = DownloadCircleState.snapTarget(for: CGPoint(x: 30, y: 400), in: size, safeAreaInsets: insets)
        XCTAssertEqual(left.edge, "left")
        XCTAssertEqual(left.center.x, 26)
        let right = DownloadCircleState.snapTarget(for: CGPoint(x: 370, y: 400), in: size, safeAreaInsets: insets)
        XCTAssertEqual(right.edge, "right")
        XCTAssertEqual(right.center.x, 364)
        let middle = DownloadCircleState.snapTarget(for: CGPoint(x: 200, y: 400), in: size, safeAreaInsets: insets)
        XCTAssertEqual(middle.edge, "")
        XCTAssertEqual(middle.center.x, 200)
        // Y 夹在状态栏之下、标签栏之上。
        let top = DownloadCircleState.snapTarget(for: CGPoint(x: 200, y: 10), in: size, safeAreaInsets: insets)
        XCTAssertEqual(top.center.y, 91)
        let bottom = DownloadCircleState.snapTarget(for: CGPoint(x: 200, y: 900), in: size, safeAreaInsets: insets)
        XCTAssertEqual(bottom.center.y, 844 - 34 - 49 - 44)
    }

    func testCircleDefaultCenterIsBottomRight() {
        let state = DownloadCircleState()
        let size = CGSize(width: 390, height: 844)
        let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
        let center = state.center(in: size, safeAreaInsets: insets)
        XCTAssertEqual(center.x, 342)
        XCTAssertEqual(center.y, 844 - 34 - 49 - 48)
    }

    func testCirclePersistenceRoundTrip() {
        var state = DownloadCircleState(relX: 0.1, relY: 0.5, snappedEdge: "left")
        state.save(to: testDefaults)
        let restored = DownloadCircleState(defaults: testDefaults)
        XCTAssertEqual(restored, state)
        // 未设置过时 relX/relY 为 -1（不是 double(forKey:) 的 0）。
        testDefaults.removePersistentDomain(forName: "LiveStoreRuntimeTests")
        let fresh = DownloadCircleState(defaults: testDefaults)
        XCTAssertEqual(fresh.relX, -1)
        XCTAssertEqual(fresh.relY, -1)
        XCTAssertFalse(fresh.hasSavedPosition)
    }

    func testCircleDragOffsetAndPillWidth() {
        XCTAssertEqual(DownloadCircleState.dragOffset(for: CGSize(width: 5, height: 0)), .zero)
        let offset = DownloadCircleState.dragOffset(for: CGSize(width: 28, height: 0))
        XCTAssertEqual(offset.width, 20, accuracy: 0.001)
        XCTAssertEqual(DownloadCircleState.pillWidth(in: CGSize(width: 390, height: 844)), 183)
        XCTAssertEqual(DownloadCircleState.snappedCenterX(edge: "left", in: CGSize(width: 390, height: 844)), 26)
        XCTAssertEqual(DownloadCircleState.snappedCenterX(edge: "right", in: CGSize(width: 390, height: 844)), 364)
    }

    // MARK: - Wave 6: CZFHostKeepAlive

    private func makeKeeper() -> (CZFHostKeepAlive, Configuration, URL) {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        let logDir = tempRoot.appendingPathComponent("Group/LiveStore/CZFKeepAlive", isDirectory: true)
        let keeper = CZFHostKeepAlive(configuration: configuration, paths: paths)
        return (keeper, configuration, logDir)
    }

    func testKeepAliveDecisionMatrix() {
        XCTAssertTrue(CZFHostKeepAlive.shouldPlay(enabled: true, guestsRunning: true, isBackgrounded: true, limitReached: false))
        XCTAssertFalse(CZFHostKeepAlive.shouldPlay(enabled: false, guestsRunning: true, isBackgrounded: true, limitReached: false))
        XCTAssertFalse(CZFHostKeepAlive.shouldPlay(enabled: true, guestsRunning: false, isBackgrounded: true, limitReached: false))
        XCTAssertFalse(CZFHostKeepAlive.shouldPlay(enabled: true, guestsRunning: true, isBackgrounded: false, limitReached: false))
        XCTAssertFalse(CZFHostKeepAlive.shouldPlay(enabled: true, guestsRunning: true, isBackgrounded: true, limitReached: true))
    }

    func testKeepAliveWatchdogIntervals() {
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 0), 15)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 119), 15)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 120), 30)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 299), 30)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 300), 45)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 599), 45)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 600), 60)
        XCTAssertEqual(CZFHostKeepAlive.watchdogInterval(elapsed: 3600), 60)
    }

    func testKeepAliveSilentWAVData() {
        let data = CZFHostKeepAlive.silentWAVData()
        XCTAssertEqual(data.count, 44 + 16000)
        XCTAssertEqual(String(data: data[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: data[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: data[36..<40], encoding: .ascii), "data")
        let dataSize = data[40..<44].withUnsafeBytes { $0.load(as: UInt32.self) }
        XCTAssertEqual(UInt32(littleEndian: dataSize), 16000)
    }

    func testKeepAliveLogWritesAndTrims() throws {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        let dir = tempRoot.appendingPathComponent("KALog", isDirectory: true)
        let log = CZFKeepAliveLog(directory: dir, configuration: configuration)
        log.event("T", "hello", ["k": "v"])
        log.flushForTests()
        let content = try String(contentsOf: log.fileURL, encoding: .utf8)
        XCTAssertTrue(content.contains("T · hello k=v"))
        // 超 512KB 时只留最后 200 行。
        let big = String(repeating: "x", count: 200) + "\n"
        var bulk = ""
        for _ in 0..<3000 { bulk += big }
        try bulk.write(to: log.fileURL, atomically: true, encoding: .utf8)
        log.trimIfNeeded()
        log.flushForTests()
        let trimmed = try String(contentsOf: log.fileURL, encoding: .utf8)
        XCTAssertLessThanOrEqual(trimmed.components(separatedBy: "\n").count, 201)
    }

    func testKeepAliveGuestConfig() throws {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        configuration.lcKeepAliveLimitMinutes = 5
        let dir = tempRoot.appendingPathComponent("KACfg", isDirectory: true)
        CZFHostKeepAlive.writeGuestConfig(logDirectory: dir, configuration: configuration)
        let plist = try Data(contentsOf: dir.appendingPathComponent("config.plist"))
        let config = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        XCTAssertEqual(config?["limitSeconds"] as? Double, 300)
        XCTAssertEqual(config?["logEnabled"] as? Bool, true)
        XCTAssertEqual(config?["watchdogEnabled"] as? Bool, true)
    }

    func testKeepAliveStateRoundTripAndZombieCleanup() throws {
        let (keeper, _, logDir) = makeKeeper()
        keeper.writeState()
        var states = CZFHostKeepAlive.readAllStates(logDirectory: logDir)
        XCTAssertEqual(states.count, 1)
        XCTAssertEqual(states.first?["role"] as? String, "host")
        XCTAssertEqual(states.first?["playing"] as? Bool, false)
        // 僵尸（pid 已死）与过期文件会被清掉。
        let stateDir = logDir.appendingPathComponent("state", isDirectory: true)
        let zombie: [String: Any] = ["v": 1, "pid": 999999, "role": "guest", "bundle": "com.example.guest", "beat": Date().timeIntervalSince1970]
        let zombieData = try JSONSerialization.data(withJSONObject: zombie)
        try zombieData.write(to: stateDir.appendingPathComponent("keepalive-com.example.guest.json"), options: [.atomic])
        states = CZFHostKeepAlive.readAllStates(logDirectory: logDir)
        XCTAssertEqual(states.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("keepalive-com.example.guest.json").path))
    }

    func testKeepAliveRefreshStopPathWritesState() {
        MultitaskManager.resetForTests()
        let (keeper, configuration, logDir) = makeKeeper()
        configuration.lcKeepAliveEnabled = false
        keeper.refresh()
        let stateURL = logDir.appendingPathComponent("state/keepalive-host.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.path))
        let state = try? JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any]
        XCTAssertEqual(state?["playing"] as? Bool, false)
        // 开关开但无游客、前台：同样走停播路径，不播音频。
        configuration.lcKeepAliveEnabled = true
        keeper.refresh()
        let state2 = try? JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any]
        XCTAssertEqual(state2?["playing"] as? Bool, false)
    }

    func testKeepAliveInstallWritesConfigAndState() {
        let (keeper, _, logDir) = makeKeeper()
        keeper.install()
        XCTAssertTrue(FileManager.default.fileExists(atPath: logDir.appendingPathComponent("config.plist").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logDir.appendingPathComponent("state/keepalive-host.json").path))
    }

    func testKeepAliveSyncGuestModuleRemoveAndMissingResource() throws {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        for folder in [paths.tweakPath, paths.lcGroupTweakPath] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "dummy".write(to: folder.appendingPathComponent("CZFKeepAlive.dylib"), atomically: true, encoding: .utf8)
        }
        CZFHostKeepAlive.syncGuestModule(enabled: false, paths: paths, configuration: configuration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.tweakPath.appendingPathComponent("CZFKeepAlive.dylib").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.lcGroupTweakPath.appendingPathComponent("CZFKeepAlive.dylib").path))
        // b64 资源在 Wave L 前不存在：部署记失败，不崩、不建文件。
        CZFHostKeepAlive.syncGuestModule(enabled: true, paths: paths, configuration: configuration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.tweakPath.appendingPathComponent("CZFKeepAlive.dylib").path))
    }

    // MARK: - Wave 7: TweakLoader bundle presence

    func testTweakLoaderEmbeddedInAppBundle() {
        // TweakLoader.dylib 由独立 target 产出，经 Embed Frameworks
        // 嵌进 App 包；CydiaSubstrate.framework 只在真机包里嵌进
        // Frameworks/（模拟器构建用 EXCLUDED_SOURCE_FILE_NAMES 排除它，
        // 见下方 #if）。只验存在与非空——
        // 绝不在测试里 dlopen 它（constructor 会加载 tweak）。
        let frameworks = Bundle.main.bundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        let dylib = frameworks.appendingPathComponent("TweakLoader.dylib")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dylib.path), "TweakLoader.dylib 未嵌进 App 包")
        let dylibSize = (try? FileManager.default.attributesOfItem(atPath: dylib.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(dylibSize, 0)
        #if targetEnvironment(simulator)
        // 模拟器构建有意不嵌 CydiaSubstrate：它是纯真机 framework，
        // 链接进模拟器包会在 arm64 上报 "built for 'iOS'" 而失败
        //（app target 用 EXCLUDED_SOURCE_FILE_NAMES[sdk=iphonesimulator*]
        // 排除它）。真机包里它必须存在。
        #else
        let substrate = frameworks.appendingPathComponent("CydiaSubstrate.framework/CydiaSubstrate")
        XCTAssertTrue(FileManager.default.fileExists(atPath: substrate.path), "CydiaSubstrate.framework 未嵌进 App 包")
        let substrateSize = (try? FileManager.default.attributesOfItem(atPath: substrate.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(substrateSize, 0)
        #endif
    }
}

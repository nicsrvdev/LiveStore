// GuestBackendTests.swift — W4 guest backend contract
//
// Covers: GuestLaunchMode dispatch (single / multitask /
// smallWindow override), forceResignGuest guards, the
// ContainerService management additions, per-app settings
// round-trip and the tweak-folder catalog. Fixtures live under
// a temporary directory; no keychain, no network.

import Foundation
import Security
import XCTest
@testable import LiveStore

final class GuestBackendTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreGuestBackendTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        suiteName = "LiveStoreGuestBackendTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        if let tempRoot { try? FileManager.default.removeItem(at: tempRoot) }
        defaults?.removePersistentDomain(forName: suiteName)
        tempRoot = nil
        paths = nil
        defaults = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: dict, format: .binary, options: 0
        )
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
    }

    private func readPlist(_ url: URL) -> [String: Any] {
        NSDictionary(contentsOf: url) as? [String: Any] ?? [:]
    }

    @discardableResult
    private func makeGuest(
        bundleID: String = "com.example.guest",
        appName: String = "Guest",
        containerID: String = "11111111-1111-1111-1111-111111111111",
        dontSign: Bool = true,
        classicMode: Bool = false,
        extraAppInfo: [String: Any] = [:]
    ) throws -> (bundlePath: URL, containerDir: URL) {
        let bundlePath = paths.bundlePath
            .appendingPathComponent("\(appName).app", isDirectory: true)
        try writePlist(
            ["CFBundleIdentifier": bundleID, "CFBundleDisplayName": appName],
            to: bundlePath.appendingPathComponent("Info.plist")
        )
        var appInfo: [String: Any] = [
            "LCBundleIdentifier": bundleID,
            "isJITNeeded": false,
            "classicMode": classicMode,
            "dontSign": dontSign,
            "LCContainers": [["folderName": containerID, "name": "Main"]],
            "LCDataUUID": containerID,
        ]
        for (key, value) in extraAppInfo { appInfo[key] = value }
        try writePlist(appInfo, to: bundlePath.appendingPathComponent("LCAppInfo.plist"))
        let containerDir = paths.dataPath.appendingPathComponent(containerID, isDirectory: true)
        try writePlist(
            ["appIdentifier": bundleID, "name": "Main", "keychainGroupId": 3,
             "isolateAppGroup": false, "spoofIdentifierForVendor": false],
            to: containerDir.appendingPathComponent("LCContainerInfo.plist")
        )
        return (bundlePath, containerDir)
    }

    private final class StubSigningEngine: SigningEngine, @unchecked Sendable {
        var validateCalls = 0
        func signIPA(input: URL, options: SigningOptions) async throws -> URL {
            throw AppError.unknown(reason: "test double")
        }
        func validateCertificate() async throws -> CertificateStatus {
            validateCalls += 1
            return CertificateStatus(
                isValid: true, serialNumber: "test", teamIdentifier: "TEAMID",
                expiryDate: Date().addingTimeInterval(86400 * 30), daysRemaining: 30
            )
        }
        func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateStatus {
            throw AppError.unknown(reason: "test double")
        }
        func refreshApplication(bundleID: String) async throws -> RefreshResult {
            throw AppError.unknown(reason: "test double")
        }
    }

    private final class StubMultitaskService: MultitaskService, @unchecked Sendable {
        var shouldStage = false
        var opened: [String] = []
        var windowMode: MultitaskWindowMode { .virtual }
        func setWindowMode(_ mode: MultitaskWindowMode) async throws {}
        func isMultitasking() async -> Bool { !opened.isEmpty }
        func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool { shouldStage }
        func openAppOnStage(bundleID: String) async throws { opened.append(bundleID) }
        func closeAppOnStage(bundleID: String) async throws {}
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var relaunches: [UInt] = []
        private var signForces: [Bool] = []
        func relaunch(mode: UInt) { lock.withLock { relaunches.append(mode) } }
        func sign(record: GuestAppRecord, force: Bool) async throws {
            lock.withLock { signForces.append(force) }
        }
        var relaunchSnapshot: [UInt] { lock.withLock { relaunches } }
        var signForceSnapshot: [Bool] { lock.withLock { signForces } }
    }

    private func makeRuntime(
        multitask: StubMultitaskService? = nil,
        recorder: Recorder = Recorder()
    ) -> RuntimeServiceImpl {
        RuntimeServiceImpl(
            paths: paths,
            signingEngine: StubSigningEngine(),
            multitaskService: multitask,
            launchEntry: GuestLaunchEntry(defaults: defaults, paths: paths),
            classicRelauncher: recorder.relaunch,
            guestSigner: recorder.sign,
            launchDefaults: defaults
        )
    }

    // MARK: - Launch modes

    func testSingleModeForcesClassicEvenWhenStagePreferred() async throws {
        try makeGuest()
        let multitask = StubMultitaskService()
        multitask.shouldStage = true
        let recorder = Recorder()
        let service = makeRuntime(multitask: multitask, recorder: recorder)
        try await service.launchGuest(bundleID: "com.example.guest", mode: .single)
        XCTAssertEqual(recorder.relaunchSnapshot, [0])
        XCTAssertTrue(multitask.opened.isEmpty)
    }

    func testMultitaskModeForcesStageAndClearsStaleOverride() async throws {
        try makeGuest()
        defaults.set(false, forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride)
        defaults.set(1.0, forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverrideStamp)
        let multitask = StubMultitaskService()
        multitask.shouldStage = false
        let recorder = Recorder()
        let service = makeRuntime(multitask: multitask, recorder: recorder)
        try await service.launchGuest(bundleID: "com.example.guest", mode: .multitask)
        XCTAssertEqual(multitask.opened, ["com.example.guest"])
        XCTAssertTrue(recorder.relaunchSnapshot.isEmpty)
        XCTAssertNil(defaults.object(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride))
        XCTAssertNil(defaults.object(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverrideStamp))
    }

    func testSmallWindowWritesOneShotNonMaximizedOverride() async throws {
        try makeGuest()
        let multitask = StubMultitaskService()
        let service = makeRuntime(multitask: multitask)
        let before = Date.timeIntervalSinceReferenceDate
        try await service.launchGuest(bundleID: "com.example.guest", mode: .smallWindow)
        XCTAssertEqual(multitask.opened, ["com.example.guest"])
        XCTAssertEqual(
            defaults.object(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride) as? Bool,
            false
        )
        let stamp = defaults.double(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverrideStamp)
        XCTAssertGreaterThanOrEqual(stamp, before)
        XCTAssertLessThan(stamp - before, 30)
    }

    func testMultitaskModeRejectsClassicOnlyGuest() async throws {
        try makeGuest(classicMode: true)
        let service = makeRuntime(multitask: StubMultitaskService())
        do {
            try await service.launchGuest(bundleID: "com.example.guest", mode: .smallWindow)
            XCTFail("classic-only guest must not enter the stage")
        } catch {
            XCTAssertNil(defaults.object(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride))
        }
    }

    func testMultitaskModeWithoutStageServiceThrows() async throws {
        try makeGuest()
        let service = makeRuntime(multitask: nil)
        do {
            try await service.launchGuest(bundleID: "com.example.guest", mode: .multitask)
            XCTFail("missing stage service must throw, not fall back to classic")
        } catch {}
    }

    func testDefaultLaunchKeepsPreferenceDecision() async throws {
        try makeGuest()
        let multitask = StubMultitaskService()
        multitask.shouldStage = true
        let service = makeRuntime(multitask: multitask)
        try await service.launchGuest(bundleID: "com.example.guest")
        XCTAssertEqual(multitask.opened, ["com.example.guest"])
    }

    // MARK: - Force resign

    func testForceResignSignsWithForce() async throws {
        try makeGuest(dontSign: false)
        let recorder = Recorder()
        let service = makeRuntime(recorder: recorder)
        try await service.forceResignGuest(bundleID: "com.example.guest")
        XCTAssertEqual(recorder.signForceSnapshot, [true])
    }

    func testForceResignRejectsRunningGuest() async throws {
        try makeGuest(dontSign: false)
        let recorder = Recorder()
        let service = makeRuntime(recorder: recorder)
        try await service.launchGuest(bundleID: "com.example.guest", mode: .single)
        XCTAssertEqual(recorder.signForceSnapshot, [false], "launch signs without force")
        do {
            try await service.forceResignGuest(bundleID: "com.example.guest")
            XCTFail("running guest must be refused")
        } catch {}
        XCTAssertEqual(recorder.signForceSnapshot, [false])
    }

    func testForceResignRejectsDontSignGuest() async throws {
        try makeGuest(dontSign: true)
        let recorder = Recorder()
        let service = makeRuntime(recorder: recorder)
        do {
            try await service.forceResignGuest(bundleID: "com.example.guest")
            XCTFail("dontSign guest must be refused, not silently signed")
        } catch {}
        XCTAssertTrue(recorder.signForceSnapshot.isEmpty)
    }

    func testForceResignUnknownGuestThrows() async throws {
        let service = makeRuntime()
        do {
            try await service.forceResignGuest(bundleID: "com.example.missing")
            XCTFail("unknown guest must throw")
        } catch {}
    }

    // MARK: - Container management

    private func makeContainers(
        deleter: ContainerServiceImpl.KeychainItemDeleter? = nil
    ) -> ContainerServiceImpl {
        ContainerServiceImpl(paths: paths, keychainItemDeleter: deleter)
    }

    func testRenameContainerSyncsPlistAndAppEntry() async throws {
        let (_, containerDir) = try makeGuest()
        let service = makeContainers()
        try await service.renameContainer(
            containerID: "11111111-1111-1111-1111-111111111111", name: " Renamed "
        )
        let plist = readPlist(containerDir.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(plist["name"] as? String, "Renamed")
        let record = GuestAppRecord.scanAll(paths: paths).first
        XCTAssertEqual(record?.containers.first?.name, "Renamed")
    }

    func testContainerSettingsUpdatesAndSpoofMinting() async throws {
        let (_, containerDir) = try makeGuest()
        let service = makeContainers()
        let id = "11111111-1111-1111-1111-111111111111"
        try await service.setIsolateAppGroup(true, containerID: id)
        try await service.setSpoofIdentifierForVendor(true, containerID: id)
        var plist = readPlist(containerDir.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(plist["isolateAppGroup"] as? Bool, true)
        XCTAssertEqual(plist["spoofIdentifierForVendor"] as? Bool, true)
        let spoofed = try XCTUnwrap(plist["spoofedIdentifierForVendor"] as? String)
        XCTAssertFalse(spoofed.isEmpty)
        // Disabling keeps the identifier; re-enabling reuses it.
        try await service.setSpoofIdentifierForVendor(false, containerID: id)
        try await service.setSpoofIdentifierForVendor(true, containerID: id)
        plist = readPlist(containerDir.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(plist["spoofedIdentifierForVendor"] as? String, spoofed)
    }

    func testUnbindContainerKeepsDataAndFixesDataUUID() async throws {
        let (bundlePath, containerDir) = try makeGuest()
        let service = makeContainers()
        let id = "11111111-1111-1111-1111-111111111111"
        try await service.unbindContainer(bundleID: "com.example.guest", containerID: id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: containerDir.path), "data kept")
        let appInfo = readPlist(bundlePath.appendingPathComponent("LCAppInfo.plist"))
        XCTAssertEqual((appInfo["LCContainers"] as? [[String: Any]])?.count, 0)
        XCTAssertNil(appInfo["LCDataUUID"])
        // The unbound container now shows up as unused.
        let unused = try await service.unusedContainers()
        XCTAssertEqual(unused.map(\.id), [id])
    }

    func testDeleteContainerDataKeepsInfoPlist() async throws {
        let (_, containerDir) = try makeGuest()
        let dataFile = containerDir.appendingPathComponent("Library/file.txt")
        try FileManager.default.createDirectory(
            at: dataFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: dataFile)
        let service = makeContainers()
        try await service.deleteContainerData(
            containerID: "11111111-1111-1111-1111-111111111111"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataFile.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: containerDir.appendingPathComponent("LCContainerInfo.plist").path
        ))
    }

    func testClearKeychainUsesFolderLabelAndThrowsOnFailure() async throws {
        try makeGuest()
        var labels: [String] = []
        let ok = makeContainers { label in
            labels.append(label)
            return [errSecSuccess, errSecItemNotFound]
        }
        try await ok.clearKeychain(containerID: "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(labels, ["11111111-1111-1111-1111-111111111111"])
        let failing = makeContainers { _ in [errSecAuthFailed] }
        do {
            try await failing.clearKeychain(containerID: "11111111-1111-1111-1111-111111111111")
            XCTFail("keychain failure must throw")
        } catch {}
    }

    func testUnusedScanAndBindHealsKeychainGroup() async throws {
        try makeGuest()
        // Orphan container with a legacy -1 group.
        let orphanID = "22222222-2222-2222-2222-222222222222"
        let orphanDir = paths.dataPath.appendingPathComponent(orphanID, isDirectory: true)
        try writePlist(
            ["appIdentifier": "com.example.old", "name": "Orphan", "keychainGroupId": -1],
            to: orphanDir.appendingPathComponent("LCContainerInfo.plist")
        )
        let service = makeContainers()
        let unused = try await service.unusedContainers()
        XCTAssertEqual(unused.map(\.id), [orphanID])
        XCTAssertEqual(unused.first?.name, "Orphan")

        try await service.bindContainer(bundleID: "com.example.guest", containerID: orphanID)
        let plist = readPlist(orphanDir.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(plist["appIdentifier"] as? String, "com.example.guest")
        let group = try XCTUnwrap(plist["keychainGroupId"] as? Int)
        XCTAssertTrue((0..<128).contains(group))
        XCTAssertNotEqual(group, 3, "must not reuse the bound container's group")
        let record = GuestAppRecord.scanAll(paths: paths).first
        XCTAssertEqual(record?.containers.map(\.folderName), [
            "11111111-1111-1111-1111-111111111111", orphanID,
        ])
        // Binding again is a no-op; binding to another app throws.
        try await service.bindContainer(bundleID: "com.example.guest", containerID: orphanID)
        try makeGuest(
            bundleID: "com.example.other", appName: "Other",
            containerID: "33333333-3333-3333-3333-333333333333"
        )
        do {
            try await service.bindContainer(bundleID: "com.example.other", containerID: orphanID)
            XCTFail("container bound to another app must throw")
        } catch {}
    }

    func testImportExternalContainer() async throws {
        let (bundlePath, _) = try makeGuest()
        let external = tempRoot.appendingPathComponent("ExternalData", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let service = makeContainers()
        let info = try await service.importExternalContainer(
            bundleID: "com.example.guest", folderURL: external
        )
        XCTAssertEqual(info.id, "ExternalData")
        // Empty folder gets a container plist with a real group.
        let plist = readPlist(external.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(plist["appIdentifier"] as? String, "com.example.guest")
        let group = try XCTUnwrap(plist["keychainGroupId"] as? Int)
        XCTAssertTrue((0..<128).contains(group))
        let appInfo = readPlist(bundlePath.appendingPathComponent("LCAppInfo.plist"))
        let entries = try XCTUnwrap(appInfo["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertNotNil(entries.last?["bookmarkData"] as? Data)
    }

    // MARK: - Per-app settings

    func testRecordParsesSelectedLanguageAndRemark() throws {
        try makeGuest(extraAppInfo: [
            "LCSelectedLanguage": "zh-Hans",
            "remark": "note",
            "hideLiveStore": true,
            "LCOrientationLock": 2,
        ])
        let record = try XCTUnwrap(GuestAppRecord.scanAll(paths: paths).first)
        XCTAssertEqual(record.selectedLanguage, "zh-Hans")
        XCTAssertEqual(record.remark, "note")
        XCTAssertTrue(record.hideLiveStore)
        XCTAssertEqual(record.orientationLock, 2)
    }

    func testSettingsRoundTripPreservesUnmodelledKeys() throws {
        let (bundlePath, _) = try makeGuest(extraAppInfo: [
            "LCPatchRevision": 7,
            "LCSelectedLanguage": "en",
        ])
        var settings = try GuestAppSettingsStore.load(
            bundleID: "com.example.guest", paths: paths
        )
        XCTAssertEqual(settings.selectedLanguage, "en")
        settings.selectedLanguage = nil
        settings.remark = "hello"
        settings.isHidden = true
        settings.tweakFolder = "MyTweaks"
        try GuestAppSettingsStore.save(
            settings, bundleID: "com.example.guest", paths: paths
        )
        let appInfo = readPlist(bundlePath.appendingPathComponent("LCAppInfo.plist"))
        XCTAssertNil(appInfo["LCSelectedLanguage"], "empty language removes the key")
        XCTAssertEqual(appInfo["remark"] as? String, "hello")
        XCTAssertEqual(appInfo["isHidden"] as? Bool, true)
        XCTAssertEqual(appInfo["LCTweakFolder"] as? String, "MyTweaks")
        XCTAssertEqual(appInfo["LCPatchRevision"] as? Int, 7, "unmodelled keys preserved")
        XCTAssertNotNil(appInfo["LCContainers"])
        let reloaded = try GuestAppSettingsStore.load(
            bundleID: "com.example.guest", paths: paths
        )
        XCTAssertEqual(reloaded, settings)
    }

    func testTweakFolderCatalog() throws {
        for name in ["Alpha", "Beta.disabled", ".hidden"] {
            try FileManager.default.createDirectory(
                at: paths.tweakPath.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        try FileManager.default.createDirectory(
            at: paths.lcGroupTweakPath.appendingPathComponent("Alpha", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: paths.lcGroupTweakPath.appendingPathComponent("Gamma", isDirectory: true),
            withIntermediateDirectories: true
        )
        // A plain file is not a tweak folder.
        try FileManager.default.createDirectory(
            at: paths.tweakPath, withIntermediateDirectories: true
        )
        try Data().write(to: paths.tweakPath.appendingPathComponent("file.txt"))
        XCTAssertEqual(
            TweakFolderCatalog.listTweakFolders(paths: paths),
            ["Alpha", "Beta", "Gamma"]
        )
    }
}

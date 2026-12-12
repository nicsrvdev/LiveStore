// PairingFileTests.swift — LiveStore Phase 7 Wave 1a
//
// 配对文件接缝测试：PairingFileStore 存取/校验拒绝/删除（临时目录
// 注入）、connect 幂等启动 core（CoreOperations 计数替身，不真启动
// minimuxer）、导入立即应用（已启动 reinitialize / 未启动 connect 启动）、
// 深链 pairing 路由。

import Foundation
import XCTest

@testable import LiveStore

/// 合法的 rppairing 配对文件内容（文本 plist）。
private func makeRPPairingContent(identifier: String = "test-identifier") -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>private_key</key>
        <data>AAECAw==</data>
        <key>public_key</key>
        <data>BAUG</data>
        <key>identifier</key>
        <string>\(identifier)</string>
    </dict>
    </plist>
    """
}

/// core 操作计数替身。
private final class CoreRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _startContents: [String] = []
    private var _reinitializeContents: [String] = []
    private var _stopCount = 0
    var udid = "00008150-TESTUDID"

    var startContents: [String] { lock.withLock { _startContents } }
    var reinitializeContents: [String] { lock.withLock { _reinitializeContents } }
    var stopCount: Int { lock.withLock { _stopCount } }

    func operations() -> MinimuxerLoopbackProvider.CoreOperations {
        MinimuxerLoopbackProvider.CoreOperations(
            start: { [self] content, _, _ in
                lock.withLock { _startContents.append(content) }
            },
            stop: { [self] in
                lock.withLock { _stopCount += 1 }
            },
            reinitializePairingData: { [self] content in
                lock.withLock { _reinitializeContents.append(content) }
            },
            fetchUDID: { [self] in udid },
            isPairingFileLoaded: { [self] in !startContents.isEmpty }
        )
    }
}

final class PairingFileStoreTests: XCTestCase {

    private var tempDirectory: URL!
    private var suiteName: String!
    private var configuration: Configuration!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairingFileTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        configuration = Configuration(standard: suite, appGroup: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeStore() -> PairingFileStore {
        PairingFileStore(directory: tempDirectory, configuration: configuration)
    }

    func testSaveLoadDeleteRoundTrip() throws {
        let store = makeStore()
        XCTAssertFalse(store.hasPairingFile)
        XCTAssertNil(store.load())

        let content = makeRPPairingContent()
        try store.save(content: content)
        XCTAssertTrue(store.hasPairingFile)
        XCTAssertEqual(store.load(), content)

        try store.delete()
        XCTAssertFalse(store.hasPairingFile)
        XCTAssertNil(store.load())
        // 无文件时删除为无操作成功。
        try store.delete()
    }

    /// P8-068：配对文件须首次解锁后锁屏可读（原 Complete
    /// 锁屏不可读，锁屏续签 core 起不来）；存量 Complete
    /// 文件首次读到时自愈降级。模拟器不强制保护级别，
    /// 属性读不到时跳过。
    func testSaveUsesAfterFirstUnlockProtectionAndHealsLegacy() throws {
        let store = makeStore()
        try store.save(content: makeRPPairingContent())
        let fm = FileManager.default
        func protection(of url: URL) -> FileProtectionType? {
            (try? fm.attributesOfItem(atPath: url.path))?[
                .protectionKey
            ] as? FileProtectionType
        }
        guard protection(of: store.fileURL) != nil else {
            throw XCTSkip("simulator does not report file protection")
        }
        XCTAssertEqual(
            protection(of: store.fileURL),
            .completeUntilFirstUserAuthentication
        )
        // 模拟旧版 Complete 落盘，load 后应自愈。
        try fm.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: store.fileURL.path
        )
        guard protection(of: store.fileURL) == .complete else {
            throw XCTSkip("simulator ignores protection changes")
        }
        XCTAssertNotNil(store.load())
        XCTAssertEqual(
            protection(of: store.fileURL),
            .completeUntilFirstUserAuthentication
        )
    }

    func testSaveRejectsInvalidContentAndWritesNothing() {
        let store = makeStore()
        XCTAssertThrowsError(try store.save(content: "not a plist"))
        XCTAssertThrowsError(try store.save(content: """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>foo</key><string>bar</string></dict></plist>
            """))
        XCTAssertFalse(store.hasPairingFile)
    }

    func testInvalidSaveDoesNotOverwriteExisting() throws {
        let store = makeStore()
        let content = makeRPPairingContent()
        try store.save(content: content)
        XCTAssertThrowsError(try store.save(content: "garbage"))
        XCTAssertEqual(store.load(), content)
    }

    func testPreferredProtocolMapping() throws {
        let store = makeStore()
        XCTAssertNil(store.preferredProtocol)

        configuration.preferredPairingProtocol = "rppairing"
        XCTAssertEqual(store.preferredProtocol, .rppairing)

        configuration.preferredPairingProtocol = "unknown"
        XCTAssertNil(store.preferredProtocol)

        configuration.preferredPairingProtocol = "bogus"
        XCTAssertNil(store.preferredProtocol)
    }

    func testPreferredLockdownRejectsRPPairingFile() {
        configuration.preferredPairingProtocol = "lockdown"
        let store = makeStore()
        XCTAssertThrowsError(try store.save(content: makeRPPairingContent()))
        XCTAssertFalse(store.hasPairingFile)
    }
}

final class PairingConnectTests: XCTestCase {

    private var tempDirectory: URL!
    private var suiteName: String!
    private var configuration: Configuration!
    private var store: PairingFileStore!
    private var recorder: CoreRecorder!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairingConnectTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        configuration = Configuration(standard: suite, appGroup: suite)
        store = PairingFileStore(directory: tempDirectory, configuration: configuration)
        recorder = CoreRecorder()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeProvider() -> MinimuxerLoopbackProvider {
        MinimuxerLoopbackProvider(
            configuration: configuration,
            pairingFileStore: store,
            mountPath: tempDirectory.path,
            core: recorder.operations()
        )
    }

    func testConnectWithoutPairingFileDoesNotStartCore() async throws {
        let provider = makeProvider()
        try await provider.connect()
        XCTAssertTrue(recorder.startContents.isEmpty)
        XCTAssertFalse(provider.hasStoredPairingFile)
    }

    func testConnectStartsCoreOnceAndWritesUDID() async throws {
        let content = makeRPPairingContent()
        try store.save(content: content)
        let provider = makeProvider()

        try await provider.connect()
        try await provider.connect()

        XCTAssertEqual(recorder.startContents, [content])
        XCTAssertEqual(configuration.lcDeviceUDID, recorder.udid)
    }

    /// P8-011：core 未启动时导入也必须立即应用（走 connect 启动），
    /// 不能只落盘等下次连接——启动时无配对文件没有任何路径再触发。
    func testImportBeforeStartAppliesImmediately() async throws {
        let provider = makeProvider()
        let content = makeRPPairingContent()
        try await provider.importPairingFile(content: content)
        XCTAssertTrue(provider.hasStoredPairingFile)
        XCTAssertEqual(recorder.startContents, [content])
        XCTAssertTrue(recorder.reinitializeContents.isEmpty)
        XCTAssertTrue(provider.isPairingFileLoaded)

        // 已应用后再 connect 不重复启动。
        try await provider.connect()
        XCTAssertEqual(recorder.startContents, [content])
    }

    /// P8-011 补充：重启后已存配对文件未加载时，ensure 自动
    /// connect 应用，不用重新导入；重复调用不重复启动。
    func testEnsurePairingFileAppliedStartsCoreFromStoredFile() async throws {
        let content = makeRPPairingContent()
        try store.save(content: content)
        let provider = makeProvider()
        XCTAssertFalse(provider.isPairingFileLoaded)

        try await provider.ensurePairingFileApplied()
        XCTAssertEqual(recorder.startContents, [content])
        XCTAssertTrue(provider.isPairingFileLoaded)

        try await provider.ensurePairingFileApplied()
        XCTAssertEqual(recorder.startContents, [content])
    }

    func testImportWhileStartedReinitializes() async throws {
        try store.save(content: makeRPPairingContent(identifier: "first"))
        let provider = makeProvider()
        try await provider.connect()

        let updated = makeRPPairingContent(identifier: "second")
        try await provider.importPairingFile(content: updated)

        XCTAssertEqual(recorder.startContents.count, 1)
        XCTAssertEqual(recorder.reinitializeContents, [updated])
        XCTAssertEqual(store.load(), updated)
    }

    func testDeleteWhileStartedStopsCore() async throws {
        try store.save(content: makeRPPairingContent())
        let provider = makeProvider()
        try await provider.connect()

        try await provider.deletePairingFile()

        XCTAssertFalse(provider.hasStoredPairingFile)
        XCTAssertEqual(recorder.stopCount, 1)
    }

    func testImportInvalidContentThrowsAndKeepsState() async throws {
        let provider = makeProvider()
        do {
            try await provider.importPairingFile(content: "garbage")
            XCTFail("非法配对内容应抛错")
        } catch {
            // 预期：校验失败明确抛错。
        }
        XCTAssertFalse(provider.hasStoredPairingFile)
        XCTAssertTrue(recorder.startContents.isEmpty)
    }
}

final class PairingDeepLinkTests: XCTestCase {

    /// 记录配对导入调用的替身。
    private final class ImportRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        var shouldThrow = false

        var urls: [URL] { lock.withLock { _urls } }

        func handle(_ url: URL) throws {
            lock.withLock { _urls.append(url) }
            if shouldThrow {
                throw AppError.validation(reason: "invalid pairing file")
            }
        }
    }

    private func makeService(
        recorder: ImportRecorder
    ) -> LiveStoreAutomationService {
        LiveStoreAutomationService(pairingImportHandler: { url in
            try recorder.handle(url)
        })
    }

    func testPairingHostRoutesFileURLToImporter() async {
        let recorder = ImportRecorder()
        let service = makeService(recorder: recorder)
        let fileURL = URL(fileURLWithPath: "/tmp/pairing.plist")
        let encoded = fileURL.absoluteString
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let url = URL(string: "livestore://pairing?url=\(encoded)")!

        let handled = await service.handleDeepLink(url)

        XCTAssertTrue(handled)
        XCTAssertEqual(recorder.urls, [fileURL])
    }

    func testPairingHostWithoutFileURLReturnsFalse() async {
        let recorder = ImportRecorder()
        let service = makeService(recorder: recorder)

        let handled = await service.handleDeepLink(URL(string: "livestore://pairing")!)

        XCTAssertFalse(handled)
        XCTAssertTrue(recorder.urls.isEmpty)
    }

    func testPlistFileURLRoutesToImporter() async {
        let recorder = ImportRecorder()
        let service = makeService(recorder: recorder)
        let fileURL = URL(fileURLWithPath: "/tmp/pairing.plist")

        let handled = await service.handleDeepLink(fileURL)

        XCTAssertTrue(handled)
        XCTAssertEqual(recorder.urls, [fileURL])
    }

    func testImporterFailureReturnsFalse() async {
        let recorder = ImportRecorder()
        recorder.shouldThrow = true
        let service = makeService(recorder: recorder)
        let fileURL = URL(fileURLWithPath: "/tmp/pairing.plist")

        let handled = await service.handleDeepLink(fileURL)

        XCTAssertFalse(handled)
        XCTAssertEqual(recorder.urls, [fileURL])
    }
}

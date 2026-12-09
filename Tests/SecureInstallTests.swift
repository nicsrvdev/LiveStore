// SecureInstallTests.swift — LiveStore Phase 2 Wave 3
//
// 安全安装原语的单元测试：SecureArchive（S3）、BundleIDValidator（S4）、
// KeychainGroupRegistry（S5）、IPAServiceImpl。
// 全部用例均为 hermetic：临时目录 + 测试专属钥匙串服务名，
// tearDown 清理临时目录与钥匙串测试条目，不碰真实凭据。
// 测试用 zip 由本文件的 TestZipWriter 以 stored 方式逐字节写出，
// 不依赖打包器实现本身。

import Foundation
import Security
import XCTest

@testable import LiveStore

final class SecureInstallTests: XCTestCase {

    private var tmpDir: URL!
    private var registryService: String!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreSecureInstallTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        registryService = "com.livestore.app.tests.keychain-group-registry.\(UUID().uuidString)"
    }

    override func tearDown() {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
        if let registryService {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: registryService,
                kSecAttrAccount as String: KeychainGroupRegistry.defaultKeychainAccount,
            ]
            SecItemDelete(query as CFDictionary)
        }
        tmpDir = nil
        registryService = nil
        super.tearDown()
    }

    // MARK: - BundleIDValidator

    func testBundleIDValidatorAcceptsValid() throws {
        try BundleIDValidator.validate("com.example.app")
        XCTAssertEqual(try BundleIDValidator.sanitizedPathComponent(for: "com.example.app"), "com.example.app")
    }

    func testBundleIDValidatorRejectsInvalid() {
        for bad in ["com/example", "..", "", "com.example/app", "com.example app", "com.example_app", ".", "a..b"] {
            XCTAssertThrowsError(try BundleIDValidator.validate(bad), "应当拒绝 \(bad)")
            XCTAssertThrowsError(try BundleIDValidator.sanitizedPathComponent(for: bad), "应当拒绝 \(bad)")
        }
    }

    // MARK: - SecureArchive

    func testSecureArchiveRejectsDotDotEntry() async {
        let zipURL = tmpDir.appendingPathComponent("dotdot.zip")
        try? TestZipWriter.write(entries: [
            TestZipWriter.Entry(name: "good.txt", data: Data("good".utf8)),
            TestZipWriter.Entry(name: "../evil.txt", data: Data("evil".utf8)),
        ], to: zipURL)
        let destination = tmpDir.appendingPathComponent("out-dotdot", isDirectory: true)
        await assertThrowsAppError(code: "validation") {
            try await SecureArchive.extract(archiveURL: zipURL, to: destination)
        }
        // 两遍校验：非法条目在写盘前即中止，合法条目也不应被写出，
        // 穿越目标更不应出现。
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("good.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("evil.txt").path))
    }

    func testSecureArchiveRejectsAbsolutePath() async {
        let escaped = tmpDir.appendingPathComponent("evil-absolute.txt")
        let zipURL = tmpDir.appendingPathComponent("absolute.zip")
        try? TestZipWriter.write(entries: [
            TestZipWriter.Entry(name: escaped.path, data: Data("evil".utf8)),
        ], to: zipURL)
        let destination = tmpDir.appendingPathComponent("out-absolute", isDirectory: true)
        await assertThrowsAppError(code: "validation") {
            try await SecureArchive.extract(archiveURL: zipURL, to: destination)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: escaped.path))
    }

    func testSecureArchiveRejectsSymlinkEntry() async {
        let zipURL = tmpDir.appendingPathComponent("symlink.zip")
        try? TestZipWriter.write(entries: [
            TestZipWriter.Entry(
                name: "link",
                data: Data("target.txt".utf8),
                externalAttributes: 0o120777 << 16
            ),
        ], to: zipURL)
        let destination = tmpDir.appendingPathComponent("out-symlink", isDirectory: true)
        await assertThrowsAppError(code: "validation") {
            try await SecureArchive.extract(archiveURL: zipURL, to: destination)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("link").path))
    }

    func testSecureArchiveExtractsValidArchive() async throws {
        let zipURL = tmpDir.appendingPathComponent("valid.zip")
        try TestZipWriter.write(entries: [
            TestZipWriter.Entry(name: "hello.txt", data: Data("hello".utf8)),
            TestZipWriter.Entry(name: "sub/world.txt", data: Data("world".utf8)),
            TestZipWriter.Entry(name: "emptydir/", data: Data(), externalAttributes: 0o040755 << 16),
        ], to: zipURL)
        let destination = tmpDir.appendingPathComponent("out-valid", isDirectory: true)
        try await SecureArchive.extract(archiveURL: zipURL, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("hello.txt")), Data("hello".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sub/world.txt")), Data("world".utf8))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("emptydir").path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    /// P8-010 回归：IPA 形态的目录条目 Payload/ 与嵌套文件不得被
    /// 路径标准化不对称误杀（真机 /var → /private/var）。
    func testSecureArchiveExtractsPayloadDirectoryEntries() async throws {
        let zipURL = tmpDir.appendingPathComponent("payload.ipa")
        try TestZipWriter.write(entries: [
            TestZipWriter.Entry(name: "Payload/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/Info.plist", data: Data("plist".utf8)),
        ], to: zipURL)
        let destination = tmpDir.appendingPathComponent("out-payload", isDirectory: true)
        try await SecureArchive.extract(archiveURL: zipURL, to: destination)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Payload/Example.app/Info.plist")),
            Data("plist".utf8)
        )
    }

    /// P8-010 回归：目标目录本身是符号链接时，合法条目应解压到
    /// 链接指向的真实目录，而不是被前缀断言拒绝。
    func testSecureArchiveExtractsIntoSymlinkedDestination() async throws {
        let realDestination = tmpDir.appendingPathComponent("real-out", isDirectory: true)
        try FileManager.default.createDirectory(at: realDestination, withIntermediateDirectories: true)
        let linkedDestination = tmpDir.appendingPathComponent("linked-out", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: linkedDestination, withDestinationURL: realDestination
        )
        let zipURL = tmpDir.appendingPathComponent("linked.zip")
        try TestZipWriter.write(entries: [
            TestZipWriter.Entry(name: "Payload/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/hello.txt", data: Data("hello".utf8)),
        ], to: zipURL)
        try await SecureArchive.extract(archiveURL: zipURL, to: linkedDestination)
        XCTAssertEqual(
            try Data(contentsOf: realDestination.appendingPathComponent("Payload/hello.txt")),
            Data("hello".utf8)
        )
    }

    // MARK: - PathContainment（P8-012）

    /// P8-012 回归：目录已存在、子路径尚不存在时包含判定应通过
    /// （真机 /var 与 /private/var 标准化不对称误杀容器落盘路径）。
    func testPathContainmentAcceptsNonexistentChildOfExistingDirectory() throws {
        let applications = tmpDir.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let guestApp = applications.appendingPathComponent("dev.example.app", isDirectory: true)
        XCTAssertTrue(PathContainment.isPath(guestApp, under: applications))
        XCTAssertFalse(PathContainment.isPath(applications, under: applications))
        XCTAssertTrue(PathContainment.isPath(applications, under: applications, allowEqual: true))
    }

    /// P8-012 回归：基准目录经符号链接到达时，尚不存在的子路径
    /// 仍应判为包含；经符号链接子目录逃逸到目录外仍须拒绝。
    func testPathContainmentResolvesSymlinkedBaseAndRejectsEscape() throws {
        let realBase = tmpDir.appendingPathComponent("real-apps", isDirectory: true)
        try FileManager.default.createDirectory(at: realBase, withIntermediateDirectories: true)
        let linkedBase = tmpDir.appendingPathComponent("linked-apps", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedBase, withDestinationURL: realBase)
        let guestApp = linkedBase.appendingPathComponent("dev.example.app", isDirectory: true)
        XCTAssertTrue(PathContainment.isPath(guestApp, under: linkedBase))
        XCTAssertTrue(PathContainment.isPath(guestApp, under: realBase))

        let outside = tmpDir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let escapeLink = realBase.appendingPathComponent("escape", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outside)
        let escaped = escapeLink.appendingPathComponent("evil.app", isDirectory: true)
        XCTAssertFalse(PathContainment.isPath(escaped, under: realBase))
        XCTAssertFalse(PathContainment.isPath(
            realBase.appendingPathComponent("../outside/evil.app", isDirectory: true),
            under: realBase
        ))
    }

    // MARK: - IPAServiceImpl

    func testParseIPAReadsMetadata() async throws {
        let service = IPAServiceImpl(temporaryDirectory: tmpDir)
        let ipaURL = tmpDir.appendingPathComponent("Example.ipa")
        try TestZipWriter.write(entries: ipaEntries(), to: ipaURL)
        let metadata = try await service.parseIPA(at: ipaURL)
        XCTAssertEqual(metadata.bundleIdentifier, "com.example.app")
        XCTAssertEqual(metadata.displayName, "Example")
        XCTAssertEqual(metadata.version, "1.2.3")
        XCTAssertEqual(metadata.buildNumber, "45")
        XCTAssertEqual(metadata.minimumOSVersion, "17.0")
        XCTAssertEqual(metadata.iconData, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        XCTAssertEqual(metadata.entitlementsSummary, ["application-identifier", "get-task-allow"])
        XCTAssertEqual(metadata.appExtensionBundleIDs, ["com.example.app.widget"])
    }

    func testParseAppBundleRequiresBundleID() async {
        let service = IPAServiceImpl(temporaryDirectory: tmpDir)
        let appURL = tmpDir.appendingPathComponent("NoID.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleName": "NoID"]
        let infoData = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try? infoData?.write(to: appURL.appendingPathComponent("Info.plist"))
        await assertThrowsAppError(code: "validation") {
            try await service.parseAppBundle(at: appURL)
        }
    }

    func testCreateIPARoundTrip() async throws {
        let service = IPAServiceImpl(temporaryDirectory: tmpDir)
        let appURL = tmpDir.appendingPathComponent("Create.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.create", "CFBundleName": "Create"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: appURL.appendingPathComponent("Info.plist"))
        try Data("nested".utf8).write(to: appURL.appendingPathComponent("nested.txt"))
        let subURL = appURL.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subURL, withIntermediateDirectories: true)
        try Data("inner".utf8).write(to: subURL.appendingPathComponent("inner.txt"))

        let ipaURL = try await service.createIPA(from: appURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ipaURL.path))
        XCTAssertEqual(ipaURL.pathExtension, "ipa")

        let extracted = tmpDir.appendingPathComponent("roundtrip", isDirectory: true)
        try await SecureArchive.extract(archiveURL: ipaURL, to: extracted)
        let extractedInfo = extracted
            .appendingPathComponent("Payload/Create.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: extractedInfo), infoData)
        XCTAssertEqual(
            try Data(contentsOf: extracted.appendingPathComponent("Payload/Create.app/nested.txt")),
            Data("nested".utf8))
        XCTAssertEqual(
            try Data(contentsOf: extracted.appendingPathComponent("Payload/Create.app/Sub/inner.txt")),
            Data("inner".utf8))
    }

    func testExportSignedIPAFromInstalledLayout() async throws {
        let appsDir = tmpDir.appendingPathComponent("Apps", isDirectory: true)
        let service = IPAServiceImpl(appsDirectory: appsDir, temporaryDirectory: tmpDir)
        let appURL = appsDir
            .appendingPathComponent("com.example.app", isDirectory: true)
            .appendingPathComponent("App.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.app", "CFBundleName": "Example"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: appURL.appendingPathComponent("Info.plist"))

        let ipaURL = try await service.exportSignedIPA(bundleID: "com.example.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ipaURL.path))
        let extracted = tmpDir.appendingPathComponent("exported", isDirectory: true)
        try await SecureArchive.extract(archiveURL: ipaURL, to: extracted)
        XCTAssertEqual(
            try Data(contentsOf: extracted.appendingPathComponent("Payload/App.app/Info.plist")),
            infoData)
    }

    func testExportSignedIPARejectsTraversalAndMissing() async {
        let appsDir = tmpDir.appendingPathComponent("Apps", isDirectory: true)
        let service = IPAServiceImpl(appsDirectory: appsDir, temporaryDirectory: tmpDir)
        await assertThrowsAppError(code: "validation") {
            try await service.exportSignedIPA(bundleID: "../escape")
        }
        await assertThrowsAppError(code: "validation") {
            try await service.exportSignedIPA(bundleID: "com.example/app")
        }
        await assertThrowsAppError(code: "storage") {
            try await service.exportSignedIPA(bundleID: "com.example.missing")
        }
    }

    // MARK: - KeychainGroupRegistry

    func testKeychainGroupRegistryRoundTrip() throws {
        try requireKeychainAvailable()
        let registry = makeRegistry()
        try registry.register(bundleID: "com.example.app", groupID: "TEAMID.com.example.app")
        try registry.register(bundleID: "com.example.other", groupID: "TEAMID.com.example.other")
        XCTAssertEqual(registry.groupID(for: "com.example.app"), "TEAMID.com.example.app")
        XCTAssertEqual(registry.groupID(for: "com.example.other"), "TEAMID.com.example.other")
        XCTAssertNil(registry.groupID(for: "com.example.unknown"))
        XCTAssertNil(registry.groupID(for: "bad/id"))
    }

    func testKeychainGroupRegistryRejectsTamperedFile() throws {
        try requireKeychainAvailable()
        let registry = makeRegistry()
        try registry.register(bundleID: "com.example.app", groupID: "TEAMID.com.example.app")
        XCTAssertEqual(registry.groupID(for: "com.example.app"), "TEAMID.com.example.app")

        let fileURL = registryBase()
            .appendingPathComponent(KeychainGroupRegistry.directoryName, isDirectory: true)
            .appendingPathComponent(KeychainGroupRegistry.fileName)
        var data = try Data(contentsOf: fileURL)
        XCTAssertGreaterThan(data.count, 4)
        data[data.count / 2] ^= 0xFF
        try data.write(to: fileURL)

        // 篡改一字节即验签失败，按“无映射”处理。
        XCTAssertNil(registry.groupID(for: "com.example.app"))
        // 宿主重新下发即可恢复。
        try registry.register(bundleID: "com.example.app", groupID: "TEAMID.com.example.app")
        XCTAssertEqual(registry.groupID(for: "com.example.app"), "TEAMID.com.example.app")
    }

    func testKeychainGroupRegistryRejectsInvalidIDs() throws {
        let registry = makeRegistry()
        XCTAssertThrowsError(try registry.register(bundleID: "com/example", groupID: "TEAMID.com.example.app"))
        XCTAssertThrowsError(try registry.register(bundleID: "com.example.app", groupID: ""))
    }

    // MARK: - 私有辅助

    private func registryBase() -> URL {
        tmpDir.appendingPathComponent("registry", isDirectory: true)
    }

    private func makeRegistry() -> KeychainGroupRegistry {
        KeychainGroupRegistry(
            baseDirectory: registryBase(),
            keychainService: registryService,
            keychainAccount: KeychainGroupRegistry.defaultKeychainAccount
        )
    }

    /// 断言异步闭包抛出指定 code 的 AppError。
    private func assertThrowsAppError(code: String, block: () async throws -> Void) async {
        do {
            try await block()
            XCTFail("应当抛出 AppError(\(code))")
        } catch let error as AppError {
            XCTAssertEqual(error.code, code, "错误码应为 \(code)，实际为 \(error.code)")
        } catch {
            XCTFail("应当抛出 AppError，实际为 \(error)")
        }
    }

    /// 最小 IPA 的 zip 条目：Payload/Example.app，含图标、扩展与 Entitlements。
    private func ipaEntries() -> [TestZipWriter.Entry] {
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleDisplayName": "Example",
            "CFBundleName": "Example",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "45",
            "MinimumOSVersion": "17.0",
            "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]],
        ]
        let infoData = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let widgetInfo: [String: Any] = ["CFBundleIdentifier": "com.example.app.widget"]
        let widgetInfoData = try? PropertyListSerialization.data(fromPropertyList: widgetInfo, format: .xml, options: 0)
        let entitlements: [String: Any] = [
            "application-identifier": "TEAMID.com.example.app",
            "get-task-allow": true,
        ]
        let entitlementsData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        return [
            TestZipWriter.Entry(name: "Payload/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/Info.plist", data: infoData ?? Data()),
            TestZipWriter.Entry(
                name: "Payload/Example.app/AppIcon60x60@2x.png",
                data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])),
            TestZipWriter.Entry(name: "Payload/Example.app/Example.entitlements", data: entitlementsData ?? Data()),
            TestZipWriter.Entry(name: "Payload/Example.app/PlugIns/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/PlugIns/ExampleWidget.appex/", data: Data(), externalAttributes: 0o040755 << 16),
            TestZipWriter.Entry(name: "Payload/Example.app/PlugIns/ExampleWidget.appex/Info.plist", data: widgetInfoData ?? Data()),
        ]
    }
}

// MARK: - 测试用最小 zip 写出器（stored，不压缩）

/// 仅供测试使用的 zip 写出器：本地头 + 中央目录 + EOCD，stored 方式，
/// 含正确 CRC32，可由 SideSign 的 Archive.Reader 读回。
private enum TestZipWriter {

    struct Entry {
        var name: String
        var data: Data
        var externalAttributes: UInt32 = 0o100644 << 16
    }

    static func write(entries: [Entry], to url: URL) throws {
        var out = Data()
        var central: [(entry: Entry, offset: UInt32, crc: UInt32)] = []
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            let offset = UInt32(out.count)
            appendLE32(0x04034B50, to: &out)
            appendLE16(20, to: &out)
            appendLE16(0x0800, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0x0021, to: &out)
            appendLE32(crc, to: &out)
            appendLE32(UInt32(entry.data.count), to: &out)
            appendLE32(UInt32(entry.data.count), to: &out)
            appendLE16(UInt16(nameData.count), to: &out)
            appendLE16(0, to: &out)
            out.append(nameData)
            out.append(entry.data)
            central.append((entry, offset, crc))
        }
        let cdStart = UInt32(out.count)
        for (entry, offset, crc) in central {
            let nameData = Data(entry.name.utf8)
            appendLE32(0x02014B50, to: &out)
            appendLE16(0x031E, to: &out)
            appendLE16(20, to: &out)
            appendLE16(0x0800, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0x0021, to: &out)
            appendLE32(crc, to: &out)
            appendLE32(UInt32(entry.data.count), to: &out)
            appendLE32(UInt32(entry.data.count), to: &out)
            appendLE16(UInt16(nameData.count), to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE32(entry.externalAttributes, to: &out)
            appendLE32(offset, to: &out)
            out.append(nameData)
        }
        let cdSize = UInt32(out.count) - cdStart
        appendLE32(0x06054B50, to: &out)
        appendLE16(0, to: &out)
        appendLE16(0, to: &out)
        appendLE16(UInt16(central.count), to: &out)
        appendLE16(UInt16(central.count), to: &out)
        appendLE32(cdSize, to: &out)
        appendLE32(cdStart, to: &out)
        appendLE16(0, to: &out)
        try out.write(to: url)
    }

    private static func appendLE16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendLE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

/// CRC32（IEEE），与 zip 规范一致。
private enum CRC32 {
    static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            table[i] = c
        }
        return table
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

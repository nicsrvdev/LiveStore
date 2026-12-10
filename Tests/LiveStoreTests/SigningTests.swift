import Combine
import XCTest
@testable import LiveStore

/// Wave 2 签名核心的单元测试：Keychain 存储往返，以及适配器 / 证书服务 /
// 签名引擎的错误路径（无门户会话、无证书、无效数据、缺失文件）。
/// 不用真实证书与门户会话；Keychain 测试用一次性 UUID 标识，用后删除。
final class SigningTests: XCTestCase {

    /// 始终返回“未登录”的门户会话提供方。
    private final class NoPortalSessionProvider: PortalSessionProvider {
        func currentPortalSession() async throws -> PortalSession? { nil }
    }

    private func makeStore() -> KeychainCertificateStore {
        KeychainCertificateStore()
    }

    private func makeAdapter(store: any CertificateStore) -> SideSignAdapterImpl {
        SideSignAdapterImpl(store: store)
    }

    private func makeCertificateService(
        store: any CertificateStore,
        adapter: any SideSignServiceProvider
    ) -> CertificateServiceImpl {
        CertificateServiceImpl(
            store: store,
            adapter: adapter,
            portalSessionProvider: NoPortalSessionProvider()
        )
    }

    private func makeEngine(
        service: any CertificateService,
        adapter: any SideSignServiceProvider
    ) -> SigningEngineImpl {
        SigningEngineImpl(certificateService: service, adapter: adapter)
    }

    // MARK: - KeychainCertificateStore

    func testKeychainStoreSaveLoadDeleteRoundTrip() async throws {
        try requireKeychainAvailable()
        let store = makeStore()
        let identifier = "test-\(UUID().uuidString)"
        let p12Data = Data("fake-p12-bytes".utf8)
        let password = "test-password"
        // 清理必须被等待：defer 体内不能 await，改用 async teardown block，
        // 由测试 runner 在测试结束后等待执行；包一层 Task 会让删除在测试
        // 结束后才跑（甚至跑不完），证书就残留在 Keychain 里。
        addTeardownBlock { try? await store.deleteCertificate(identifier: identifier) }

        try await store.saveCertificate(p12Data: p12Data, password: password, identifier: identifier)
        let loadedData = try await store.loadCertificate(identifier: identifier)
        XCTAssertEqual(loadedData, p12Data)
        let loadedPassword = try await store.loadCertificatePassword(identifier: identifier)
        XCTAssertEqual(loadedPassword, password)

        try await store.deleteCertificate(identifier: identifier)
        let identifiers = try await store.listCertificateIdentifiers()
        XCTAssertFalse(identifiers.contains(identifier))
    }

    func testKeychainStoreSaveOverwritesExistingIdentifier() async throws {
        try requireKeychainAvailable()
        let store = makeStore()
        let identifier = "test-\(UUID().uuidString)"
        // 清理必须被等待：defer 体内不能 await，改用 async teardown block，
        // 由测试 runner 在测试结束后等待执行；包一层 Task 会让删除在测试
        // 结束后才跑（甚至跑不完），证书就残留在 Keychain 里。
        addTeardownBlock { try? await store.deleteCertificate(identifier: identifier) }

        try await store.saveCertificate(p12Data: Data("first".utf8), password: "one", identifier: identifier)
        try await store.saveCertificate(p12Data: Data("second".utf8), password: "two", identifier: identifier)
        let loadedData = try await store.loadCertificate(identifier: identifier)
        XCTAssertEqual(loadedData, Data("second".utf8))
        let loadedPassword = try await store.loadCertificatePassword(identifier: identifier)
        XCTAssertEqual(loadedPassword, "two")
    }

    func testKeychainStoreLoadUnknownIdentifierThrowsStorageError() async {
        let store = makeStore()
        do {
            _ = try await store.loadCertificate(identifier: "no-such-\(UUID().uuidString)")
            XCTFail("应抛出 AppError，实际未抛出")
        } catch {
            guard let appError = error as? AppError else {
                XCTFail("应抛出 AppError，实际为 \(error)")
                return
            }
            XCTAssertEqual(appError.code, "storage")
        }
    }

    func testKeychainStoreListIdentifiersDoesNotContainUnknownIdentifier() async throws {
        try requireKeychainAvailable()
        let store = makeStore()
        let identifiers = try await store.listCertificateIdentifiers()
        XCTAssertFalse(identifiers.contains("no-such-\(UUID().uuidString)"))
    }

    // MARK: - SideSignAdapterImpl

    func testAdapterParseInvalidP12ThrowsSigningError() async {
        let adapter = makeAdapter(store: makeStore())
        do {
            _ = try await adapter.parseCertificate(p12Data: Data("not-a-p12".utf8))
            XCTFail("应抛出 AppError，实际未抛出")
        } catch {
            guard let appError = error as? AppError else {
                XCTFail("应抛出 AppError，实际为 \(error)")
                return
            }
            XCTAssertEqual(appError.code, "signing")
        }
    }

    func testAdapterValidateUnknownCertificateThrows() async {
        let adapter = makeAdapter(store: makeStore())
        do {
            _ = try await adapter.validateCertificate(certificateIdentifier: "no-such-\(UUID().uuidString)")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    // MARK: - CertificateServiceImpl

    func testCertificateServiceGenerateWithoutSessionThrows() async {
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        do {
            _ = try await service.generateCertificate()
            XCTFail("应抛出 AppError，实际未抛出")
        } catch {
            guard let appError = error as? AppError else {
                XCTFail("应抛出 AppError，实际为 \(error)")
                return
            }
            XCTAssertEqual(appError.code, "signing")
            XCTAssertTrue(appError.message.contains("Apple"), "错误应说明需要 Apple 开发者账号会话，实际：\(appError.message)")
        }
    }

    func testCertificateServiceRevokeWithoutSessionThrows() async {
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        do {
            _ = try await service.revokeCertificate(certificateID: "no-such")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testCertificateServiceSetActiveUnknownThrows() async {
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        do {
            _ = try await service.setActiveCertificate(certificateID: "no-such-\(UUID().uuidString)")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testCertificateServiceStatusUnknownThrows() async {
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        do {
            _ = try await service.certificateStatus(certificateID: "no-such-\(UUID().uuidString)")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testCertificateServiceExportUnknownThrows() async {
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        do {
            _ = try await service.exportCertificate(certificateID: "no-such-\(UUID().uuidString)")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testCertificateServiceListDoesNotThrow() async throws {
        try requireKeychainAvailable()
        let store = makeStore()
        let service = makeCertificateService(store: store, adapter: makeAdapter(store: store))
        let certificates = try await service.listCertificates()
        XCTAssertFalse(certificates.contains { $0.id == "no-such-\(UUID().uuidString)" })
        let signable = try await service.listSignableCertificates()
        XCTAssertTrue(signable.count <= certificates.count)
    }

    // MARK: - SigningEngineImpl

    func testSigningEngineSignIPAMissingFileThrows() async {
        let store = makeStore()
        let adapter = makeAdapter(store: store)
        let engine = makeEngine(
            service: makeCertificateService(store: store, adapter: adapter),
            adapter: adapter
        )
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).ipa")
        do {
            _ = try await engine.signIPA(input: missing, options: SigningOptions())
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testSigningEngineSignIPAUnsupportedExtensionThrows() async throws {
        let store = makeStore()
        let adapter = makeAdapter(store: store)
        let engine = makeEngine(
            service: makeCertificateService(store: store, adapter: adapter),
            adapter: adapter
        )
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dummy-\(UUID().uuidString).txt")
        try Data("dummy".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        do {
            _ = try await engine.signIPA(input: fileURL, options: SigningOptions())
            XCTFail("应抛出 AppError，实际未抛出")
        } catch {
            guard let appError = error as? AppError else {
                XCTFail("应抛出 AppError，实际为 \(error)")
                return
            }
            XCTAssertEqual(appError.code, "validation")
        }
    }

    func testSigningEngineValidateWithoutActiveCertificateThrows() async {
        let store = makeStore()
        let adapter = makeAdapter(store: store)
        // 用独立的 UserDefaults suite 存活动标识，与本机真实状态隔离：
        // 该 suite 里没有活动证书，校验必须失败而不是静默通过。
        let testDefaults = UserDefaults(suiteName: "com.livestore.tests.signing") ?? .standard
        testDefaults.removeObject(forKey: "activeCertificateIdentifier")
        let service = CertificateServiceImpl(
            store: store,
            adapter: adapter,
            portalSessionProvider: NoPortalSessionProvider(),
            activeIdentifierDefaults: testDefaults
        )
        let engine = SigningEngineImpl(certificateService: service, adapter: adapter)
        do {
            _ = try await engine.validateCertificate()
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    // MARK: - P8-020 客人签名（未登录 + 导入证书）

    /// 内存证书存储替身：只记标识 → 字节，不碰 Keychain。
    private final class InMemoryCertificateStore: CertificateStore, @unchecked Sendable {
        private let lock = NSLock()
        private var certificates: [String: Data] = [:]
        private var passwords: [String: String] = [:]

        func saveCertificate(p12Data: Data, password: String, identifier: String) async throws {
            lock.withLock {
                certificates[identifier] = p12Data
                passwords[identifier] = password
            }
        }

        func loadCertificate(identifier: String) async throws -> Data {
            guard let data = lock.withLock({ certificates[identifier] }) else {
                throw AppError.storage(reason: "no such certificate")
            }
            return data
        }

        func loadCertificatePassword(identifier: String) async throws -> String {
            guard let password = lock.withLock({ passwords[identifier] }) else {
                throw AppError.storage(reason: "no such certificate")
            }
            return password
        }

        func deleteCertificate(identifier: String) async throws {
            lock.withLock {
                certificates.removeValue(forKey: identifier)
                passwords.removeValue(forKey: identifier)
            }
        }

        func listCertificateIdentifiers() async throws -> [String] {
            lock.withLock { Array(certificates.keys) }
        }
    }

    /// 记录门户会话被索要次数的提供方（始终未登录）。
    private final class RecordingNoPortalSessionProvider: PortalSessionProvider, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var callCount = 0

        func currentPortalSession() async throws -> PortalSession? {
            lock.withLock { callCount += 1 }
            return nil
        }
    }

    /// 记录客人签名步入参的替身。
    private final class GuestSignRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(appURL: URL, certificateIdentifier: String, hostBundleIdentifier: String, teamIdentifier: String, profileBundleIdentifier: String)] = []

        func record(appURL: URL, certificateIdentifier: String, hostBundleIdentifier: String, teamIdentifier: String, profileBundleIdentifier: String) {
            lock.withLock {
                calls.append((appURL, certificateIdentifier, hostBundleIdentifier, teamIdentifier, profileBundleIdentifier))
            }
        }
    }

    /// 造一个无内置描述文件的客人 .app（P8-020 的现场形态）。
    private func makeGuestApp() throws -> URL {
        let appURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Guest-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: appURL) }
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.guest",
            "CFBundleName": "Guest",
            "CFBundleExecutable": "Guest",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: appURL.appendingPathComponent("Info.plist"))
        return appURL
    }

    /// 造一份宿主描述文件（XML plist 形态，解析器按 CMS 内嵌 plist 读）。
    private func makeHostProfile(expiration: Date) throws -> URL {
        let plist: [String: Any] = [
            "Name": "Host Test Profile",
            "UUID": "12345678-1234-1234-1234-1234567890AB",
            "TeamIdentifier": ["TESTTEAM01"],
            "TeamName": "Test Team",
            "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": expiration,
            "Entitlements": [
                "application-identifier": "TESTTEAM01.com.example.host",
                "com.apple.developer.team-identifier": "TESTTEAM01",
                "get-task-allow": true,
            ],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        // 真实 mobileprovision 是 CMS 签名包裹 plist，解析器靠
        // 扫描 <?xml 边界定位；裸 plist 以 <?xml 开头会让
        // Scanner.scanUpToString 返回 nil。加一段 CMS 式前缀。
        let data = Data([0x30, 0x82, 0x00, 0x00]) + plistData
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("embedded-\(UUID().uuidString).mobileprovision")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 未登录 + 已导入证书 + 客人无内置描述文件：用宿主描述文件签，
    /// 全程不索要门户会话（P8-020 回归）。
    func testGuestSigningWithoutSignInUsesHostProfile() async throws {
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("imported-cert".utf8), password: "", identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()
        let hostProfileURL = try makeHostProfile(expiration: Date().addingTimeInterval(7 * 24 * 3600))
        let portal = RecordingNoPortalSessionProvider()
        let recorder = GuestSignRecorder()
        let adapter = SideSignAdapterImpl(
            store: store,
            portalSessionProvider: portal,
            hostProvisioningProfileURLProvider: { hostProfileURL },
            // 宿主 ID 原值含重签后缀，裸签 identifier 不得剥离。
            hostBundleIdentifierProvider: { "com.example.host.MPM5N98R49" },
            guestBundleSignerOverride: { appURL, certificateIdentifier, hostBundleIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
                    hostBundleIdentifier: hostBundleIdentifier,
                    teamIdentifier: profile.teamIdentifier,
                    profileBundleIdentifier: profile.bundleIdentifier
                )
            }
        )

        try await adapter.signGuestAppBundle(appURL: guestURL, certificateIdentifier: "cert-1")

        XCTAssertEqual(recorder.calls.count, 1)
        XCTAssertEqual(
            recorder.calls.first?.hostBundleIdentifier,
            "com.example.host.MPM5N98R49",
            "客人裸签 identifier 必须是宿主 bundle ID 原值"
        )
        XCTAssertEqual(recorder.calls.first?.appURL, guestURL)
        XCTAssertEqual(recorder.calls.first?.certificateIdentifier, "cert-1")
        XCTAssertEqual(recorder.calls.first?.teamIdentifier, "TESTTEAM01")
        XCTAssertEqual(recorder.calls.first?.profileBundleIdentifier, "com.example.host")
        XCTAssertEqual(portal.callCount, 0, "客人签名不得索要门户会话")
    }

    /// 无证书时先报无证书，签名步不执行。
    func testGuestSigningWithoutCertificateThrows() async throws {
        let store = InMemoryCertificateStore()
        let guestURL = try makeGuestApp()
        let hostProfileURL = try makeHostProfile(expiration: Date().addingTimeInterval(7 * 24 * 3600))
        let recorder = GuestSignRecorder()
        let adapter = SideSignAdapterImpl(
            store: store,
            portalSessionProvider: NoPortalSessionProvider(),
            hostProvisioningProfileURLProvider: { hostProfileURL },
            guestBundleSignerOverride: { appURL, certificateIdentifier, hostBundleIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
                    hostBundleIdentifier: hostBundleIdentifier,
                    teamIdentifier: profile.teamIdentifier,
                    profileBundleIdentifier: profile.bundleIdentifier
                )
            }
        )

        do {
            try await adapter.signGuestAppBundle(appURL: guestURL, certificateIdentifier: "missing")
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        XCTAssertTrue(recorder.calls.isEmpty)
    }

    /// 宿主无内置描述文件（模拟器 / 未签名包）：诚实报错，
    /// 不回落门户下载、不提示登录。
    func testGuestSigningWithoutHostProfileThrows() async throws {
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("imported-cert".utf8), password: "", identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()
        let portal = RecordingNoPortalSessionProvider()
        let recorder = GuestSignRecorder()
        let adapter = SideSignAdapterImpl(
            store: store,
            portalSessionProvider: portal,
            hostProvisioningProfileURLProvider: { nil },
            guestBundleSignerOverride: { appURL, certificateIdentifier, hostBundleIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
                    hostBundleIdentifier: hostBundleIdentifier,
                    teamIdentifier: profile.teamIdentifier,
                    profileBundleIdentifier: profile.bundleIdentifier
                )
            }
        )

        do {
            try await adapter.signGuestAppBundle(appURL: guestURL, certificateIdentifier: "cert-1")
            XCTFail("应抛出错误，实际未抛出")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "signing")
        }
        XCTAssertTrue(recorder.calls.isEmpty)
        XCTAssertEqual(portal.callCount, 0, "宿主描述文件缺失时也不得回落门户")
    }

    /// 宿主描述文件不可解析 / 已过期：与缺失区分报错。
    func testGuestSigningWithUnreadableOrExpiredHostProfileThrowsDistinctly() async throws {
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("imported-cert".utf8), password: "", identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()

        func guestError(hostProfileURL: URL?) async -> String? {
            let adapter = SideSignAdapterImpl(
                store: store,
                portalSessionProvider: NoPortalSessionProvider(),
                hostProvisioningProfileURLProvider: { hostProfileURL },
                guestBundleSignerOverride: { _, _, _, _ in }
            )
            do {
                try await adapter.signGuestAppBundle(appURL: guestURL, certificateIdentifier: "cert-1")
                return nil
            } catch let error as AppError {
                return error.message
            } catch {
                return "\(error)"
            }
        }

        let garbageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("embedded-\(UUID().uuidString).mobileprovision")
        try Data("not a profile".utf8).write(to: garbageURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: garbageURL) }
        let expiredURL = try makeHostProfile(expiration: Date().addingTimeInterval(-3600))

        let missing = await guestError(hostProfileURL: nil)
        let unreadable = await guestError(hostProfileURL: garbageURL)
        let expired = await guestError(hostProfileURL: expiredURL)
        XCTAssertNotNil(missing)
        XCTAssertNotNil(unreadable)
        XCTAssertNotNil(expired)
        XCTAssertNotEqual(missing, unreadable)
        XCTAssertNotEqual(missing, expired)
        XCTAssertNotEqual(unreadable, expired)
    }

    /// 侧载路径不受影响：取门户描述文件未登录仍明确失败；
    /// 侧载签名不借用宿主描述文件蒙混（证书字节无效时如实失败，
    /// 不因宿主描述文件存在而成功）。
    func testSideloadPathsUnaffectedByHostProfile() async throws {
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("not-a-real-p12".utf8), password: "", identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()
        let hostProfileURL = try makeHostProfile(expiration: Date().addingTimeInterval(7 * 24 * 3600))
        let adapter = SideSignAdapterImpl(
            store: store,
            portalSessionProvider: NoPortalSessionProvider(),
            hostProvisioningProfileURLProvider: { hostProfileURL },
            guestBundleSignerOverride: { _, _, _, _ in }
        )

        do {
            _ = try await adapter.fetchProvisioningProfiles(targets: [.mainApp("com.example.guest")])
            XCTFail("未登录取门户描述文件应抛出错误，实际未抛出")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "signing")
        }

        do {
            try await adapter.signAppBundle(
                appURL: guestURL, certificateIdentifier: "cert-1", entitlements: nil
            )
            XCTFail("侧载签名不应借宿主描述文件成功，实际未抛出")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    /// Bridge 路由：客人启动签名走客人入口，不走侧载入口；
    /// 无活动证书时报错且不调用适配器。
    func testGuestSigningBridgeRoutesToGuestEntry() async throws {
        final class RoutingAdapter: SideSignServiceProvider, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var guestCalls: [URL] = []
            private(set) var sideloadCalls: [URL] = []

            func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {
                lock.withLock { sideloadCalls.append(appURL) }
            }
            func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws {
                lock.withLock { guestCalls.append(appURL) }
            }
            func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws {}
            func validateCertificate(certificateIdentifier: String) async throws -> Bool { true }
            func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus {
                CertificateStatus(isValid: true, serialNumber: "1", teamIdentifier: nil,
                                  expiryDate: nil, daysRemaining: nil, reason: nil)
            }
            func fetchProvisioningProfiles(
                targets: [ProvisioningProfileFetchTarget]
            ) async throws -> [FetchedProvisioningProfile] {
                []
            }
        }
        final class StubCertificateService: CertificateService, @unchecked Sendable {
            var records: [CertificateRecord]
            init(records: [CertificateRecord]) { self.records = records }
            func listCertificates() async throws -> [CertificateRecord] { records }
            func listSignableCertificates() async throws -> [CertificateRecord] { records }
            func certificateStatus(certificateID: String) async throws -> CertificateStatus {
                CertificateStatus(isValid: true, serialNumber: certificateID, teamIdentifier: nil,
                                  expiryDate: nil, daysRemaining: nil, reason: nil)
            }
            func nextCertificateExpiry() async throws -> Date? { nil }
            func generateCertificate() async throws -> CertificateRecord {
                throw AppError.signing(reason: "n/a")
            }
            func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateRecord {
                throw AppError.signing(reason: "n/a")
            }
            func exportCertificate(certificateID: String) async throws -> URL {
                throw AppError.signing(reason: "n/a")
            }
            func deleteCertificate(certificateID: String) async throws {}
            func setActiveCertificate(certificateID: String) async throws {}
            func revokeCertificate(certificateID: String) async throws {}
        }

        let guestURL = try makeGuestApp()
        let adapter = RoutingAdapter()
        let bridge = GuestSigningBridge(
            adapter: adapter,
            certificateService: StubCertificateService(
                records: [CertificateRecord(id: "cert-1", isActive: true)]
            )
        )
        let signed = expectation(description: "guest signed")
        bridge.signAppBundle(at: guestURL) { success, error in
            XCTAssertTrue(success)
            XCTAssertNil(error)
            signed.fulfill()
        }
        await fulfillment(of: [signed], timeout: 5)
        XCTAssertEqual(adapter.guestCalls, [guestURL])
        XCTAssertTrue(adapter.sideloadCalls.isEmpty)

        let noCertBridge = GuestSigningBridge(
            adapter: adapter,
            certificateService: StubCertificateService(records: [])
        )
        let failed = expectation(description: "no active certificate")
        noCertBridge.signAppBundle(at: guestURL) { success, error in
            XCTAssertFalse(success)
            XCTAssertNotNil(error)
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 5)
        XCTAssertEqual(adapter.guestCalls, [guestURL], "无活动证书时不得再调用适配器")
    }

    // MARK: - P8-022 客人裸签结构

    /// 造一个最小 arm64 `MH_DYLIB` 切片（客人主程序 patch 后
    /// 的形态）：__TEXT vmsize 0x8000（filesize 0x4000）、
    /// __LINKEDIT 在 0x4000、已有 LC_CODE_SIGNATURE 占位指向
    /// 0x4100。全部小端。
    private func makeGuestMachO() -> Data {
        var data = Data(count: 0x4100)
        func write32(_ value: UInt32, at offset: Int) {
            data.replaceSubrange(
                offset..<(offset + 4),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) }
            )
        }
        func write64(_ value: UInt64, at offset: Int) {
            data.replaceSubrange(
                offset..<(offset + 8),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) }
            )
        }
        func writeName(_ name: String, at offset: Int) {
            let bytes = Data(name.utf8)
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        // mach_header_64
        write32(0xFEED_FACF, at: 0)
        write32(0x0100_000C, at: 4) // CPU_TYPE_ARM64
        write32(0, at: 8)
        write32(6, at: 12) // MH_DYLIB
        write32(3, at: 16) // ncmds
        write32(72 + 72 + 16, at: 20) // sizeofcmds
        // LC_SEGMENT_64 __TEXT
        write32(0x19, at: 32)
        write32(72, at: 36)
        writeName("__TEXT", at: 40)
        write64(0, at: 56) // vmaddr
        write64(0x8000, at: 64) // vmsize
        write64(0, at: 72) // fileoff
        write64(0x4000, at: 80) // filesize
        // LC_SEGMENT_64 __LINKEDIT
        write32(0x19, at: 104)
        write32(72, at: 108)
        writeName("__LINKEDIT", at: 112)
        write64(0x8000, at: 128) // vmaddr
        write64(0x4000, at: 136) // vmsize
        write64(0x4000, at: 144) // fileoff
        write64(0x100, at: 152) // filesize
        // LC_CODE_SIGNATURE
        write32(0x1D, at: 176)
        write32(16, at: 180)
        write32(0x4100, at: 184) // dataoff
        write32(0, at: 188) // datasize
        return data
    }

    /// 客人主可执行裸签后的结构必须与 ZSign 已验证语义一致：
    /// SuperBlob 只有 CodeDirectory / requirements / CMS，
    /// identifier 是宿主 bundle ID 原值，team 是证书 OU，
    /// 无 entitlements / DER 槽，特殊槽只有 requirements，
    /// execSegFlags 为 0、execSegBase 为 0、execSegLimit 为
    /// __TEXT vmsize，尾垫 16 计入 LC_CODE_SIGNATURE datasize。
    /// 带 app entitlements 的 MH_DYLIB 是 1.0 (14) AMFI EPERM
    /// 的现场形态，不得回潮。
    func testGuestMainExecutableBareSigningStructure() throws {
        let signed = try GuestSignatureSupport.signGuestMachO(
            binaryData: makeGuestMachO(),
            hostBundleIdentifier: "com.example.host.MPM5N98R49",
            teamIdentifier: "TESTTEAM01",
            cmsSign: { _ in
                // Realistic CMS blob wrapper: magic + length + payload,
                // so the structure inspector can parse its length.
                var blob = Data([0xFA, 0xDE, 0x0B, 0x01, 0, 0, 0, 72])
                blob += Data(repeating: 0xAB, count: 64)
                return blob
            }
        )

        let structure = try XCTUnwrap(
            GuestSignatureSupport.inspectSignature(binaryData: signed)
        )
        XCTAssertEqual(structure.superBlobTypes, [0, 2, 0x10000])
        XCTAssertEqual(structure.identifier, "com.example.host.MPM5N98R49")
        XCTAssertEqual(structure.teamIdentifier, "TESTTEAM01")
        XCTAssertEqual(structure.flags, 0)
        XCTAssertEqual(structure.execSegFlags, 0)
        XCTAssertEqual(structure.execSegBase, 0)
        XCTAssertEqual(structure.execSegLimit, 0x8000, "__TEXT vmsize，不是 filesize")
        XCTAssertEqual(structure.specialSlots, [2], "特殊槽只有 requirements")
        XCTAssertNil(
            structure.entitlementsApplicationIdentifier,
            "裸签不得带 entitlements"
        )
        XCTAssertTrue(structure.hasCMS)
        XCTAssertEqual(structure.codeDirectoryVersion, 0x20400)
        XCTAssertEqual(structure.hashType, 2, "SHA-256 CodeDirectory")
        XCTAssertEqual(structure.pageSizeShift, 12, "4096 字节代码页，与 ZSign 一致")
        XCTAssertEqual(
            structure.requirementsText,
            "identifier \"com.example.host.MPM5N98R49\" "
                + "and anchor apple generic "
                + "and certificate leaf[subject.OU] = \"TESTTEAM01\" "
                + "and certificate 1[field.1.2.840.113635.100.6.2.1] exists",
            "无 CN 时 requirements 反编译应为团队形态"
        )

        // LC_CODE_SIGNATURE datasize = SuperBlob 长度 + 16 尾垫，
        // 且文件恰好在 datasize 处结束、尾垫全零。
        func littleEndianUInt32(at offset: Int) -> UInt32 {
            signed.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        func bigEndianUInt32(at offset: Int) -> UInt32 {
            signed.withUnsafeBytes {
                UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        let dataOffset = Int(littleEndianUInt32(at: 184))
        let dataSize = Int(littleEndianUInt32(at: 188))
        XCTAssertEqual(dataOffset, 0x4100)
        XCTAssertEqual(signed.count, dataOffset + dataSize)
        let superBlobLength = Int(bigEndianUInt32(at: dataOffset + 4))
        XCTAssertEqual(dataSize, superBlobLength + 16, "尾垫 16 必须计入 datasize")
        XCTAssertTrue(
            signed.suffix(16).allSatisfy { $0 == 0 },
            "SuperBlob 尾垫 16 字节应全零"
        )
    }

    /// 指定要求 superblob 的条目类型必须是 3
    /// （kSecDesignatedRequirementType），不是 CodeSignKit 的 1
    /// （kSecHostRequirementType）；表达式是 ZSign 形态：
    /// identifier + anchor apple generic +
    /// leaf[subject.CN] = 证书 CN + 中间证书扩展存在条款。
    /// matchEqual 后缀必须是 1：写 0（matchExists）会让后面的
    /// 比较字符串被当作操作码解析，requirement blob 畸形，
    /// AMFI 以 EPERM 拒绝（1.0 (15) 现场）。
    func testDesignatedRequirementsBlobUsesDesignatedType() throws {
        let blob = GuestSignatureSupport.designatedRequirementsBlob(
            identifier: "com.example.host.MPM5N98R49",
            subjectCommonName: "Apple Development: Test (TESTTEAM01)"
        )
        func bigEndianUInt32(at offset: Int) -> UInt32 {
            blob.withUnsafeBytes {
                UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        XCTAssertEqual(bigEndianUInt32(at: 0), 0xfade_0c01, "CSMAGIC_REQUIREMENTS")
        XCTAssertEqual(Int(bigEndianUInt32(at: 4)), blob.count)
        XCTAssertEqual(bigEndianUInt32(at: 8), 1, "一条 requirement")
        XCTAssertEqual(bigEndianUInt32(at: 12), 3, "kSecDesignatedRequirementType")
        XCTAssertEqual(bigEndianUInt32(at: 16), 20, "requirement 偏移")
        XCTAssertEqual(bigEndianUInt32(at: 20), 0xfade_0c00, "CSMAGIC_REQUIREMENT")
        let text = String(decoding: blob, as: UTF8.self)
        XCTAssertTrue(text.contains("com.example.host.MPM5N98R49"))
        XCTAssertTrue(text.contains("subject.CN"))
        XCTAssertTrue(text.contains("Apple Development: Test (TESTTEAM01)"))
        // opCertField(11) … "subject.CN" 后紧跟 matchEqual(1)，
        // 不是 matchExists(0)。
        let field = Data("subject.CN".utf8)
        let fieldRange = try XCTUnwrap(blob.range(of: field))
        let matchOffset = fieldRange.upperBound + 2 // 4 字节对齐填充
        XCTAssertEqual(
            bigEndianUInt32(at: matchOffset), 1,
            "matchEqual 后缀必须是 1"
        )
        // 中间证书扩展 OID 的 DER 内容字节在 blob 内。
        XCTAssertNotNil(blob.range(of: Data([
            0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x06, 0x02, 0x01,
        ])))
    }

    /// CMS SignerInfo 签名算法 OID 归一化：只改 SignerInfo 的
    /// sha256WithRSAEncryption（…1.1.11）为 rsaEncryption
    /// （…1.1.1），证书链内的同 OID 不动；不可解析输入原样返回。
    func testCMSSignatureAlgorithmNormalization() {
        func tlv(_ tag: UInt8, _ content: Data) -> Data {
            var data = Data([tag, UInt8(content.count)])
            data += content
            return data
        }
        let sha256WithRSA = Data([
            0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B,
        ])
        let algorithm = tlv(0x30, sha256WithRSA + Data([0x05, 0x00]))
        // 证书占位：SEQUENCE 内含同一算法 OID，必须保持不变。
        let certificate = tlv(0x30, algorithm)
        let signerInfo = tlv(
            0x30,
            tlv(0x02, Data([1])) // version
                + tlv(0x30, Data()) // sid
                + algorithm // digestAlgorithm（占位）
                + tlv(0xA0, Data()) // signedAttrs
                + algorithm // signatureAlgorithm
                + tlv(0x04, Data([0xAA])) // signature
        )
        let signedData = tlv(
            0x30,
            tlv(0x02, Data([1]))
                + tlv(0x31, algorithm)
                + tlv(0x30, Data())
                + tlv(0xA0, certificate)
                + tlv(0x31, signerInfo)
        )
        let contentInfo = tlv(
            0x30,
            Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02])
                + tlv(0xA0, signedData)
        )
        var blob = Data([0xFA, 0xDE, 0x0B, 0x01, 0, 0, 0, 0])
        blob += contentInfo
        blob.replaceSubrange(4..<8, with: Data([
            0, 0, UInt8(blob.count >> 8), UInt8(blob.count & 0xFF),
        ]))

        let normalized = GuestSignatureSupport
            .normalizingCMSSignatureAlgorithm(blob)
        XCTAssertEqual(normalized.count, blob.count, "OID 等长，长度不变")
        // 三处 …1.1.11 中只有 SignerInfo 签名算法一处变成 …1.1.1。
        let rsaEncryption = Data([
            0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01,
        ])
        var occurrences = 0
        var searchFrom = normalized.startIndex
        while let range = normalized.range(
            of: rsaEncryption, in: searchFrom..<normalized.endIndex
        ) {
            occurrences += 1
            searchFrom = range.upperBound
        }
        XCTAssertEqual(occurrences, 1)
        XCTAssertEqual(
            GuestSignatureSupport.normalizingCMSSignatureAlgorithm(Data([1, 2, 3])),
            Data([1, 2, 3]),
            "不可解析输入原样返回"
        )
    }

    /// 证书签发者 CN 从 DER 本体解析：合成最小证书
    /// SEQUENCE { SEQUENCE { [0] version, serial, signature,
    /// issuer Name } }，issuer 含 CN=Test Issuer CA。
    func testIssuerCommonNameParsedFromCertificateDER() {
        func tlv(_ tag: UInt8, _ content: Data) -> Data {
            var data = Data([tag, UInt8(content.count)])
            data += content
            return data
        }
        let cnAttribute = tlv(
            0x30,
            tlv(0x06, Data([0x55, 0x04, 0x03]))
                + tlv(0x0C, Data("Test Issuer CA".utf8))
        )
        let issuer = tlv(0x30, tlv(0x31, cnAttribute))
        let tbs = tlv(
            0x30,
            tlv(0xA0, tlv(0x02, Data([2])))
                + tlv(0x02, Data([1]))
                + tlv(0x30, Data())
                + issuer
        )
        let certificate = tlv(0x30, tbs)
        XCTAssertEqual(
            GuestSignatureSupport.issuerCommonName(certificateDER: certificate),
            "Test Issuer CA"
        )
        XCTAssertNil(
            GuestSignatureSupport.issuerCommonName(certificateDER: Data([0x30, 0x00]))
        )
    }

    /// 带 `__TEXT,__info_plist` section 且已有签名分配的客人
    /// 主可执行：ZSign 封存 section 哈希到特殊槽 1、原地签
    /// 名保留 LC_CODE_SIGNATURE datasize 与 __LINKEDIT
    /// vmsize（16 KiB 倍数）、文件不截断。旧形态槽 1 为零、
    /// datasize/filesize 收缩、vmsize 按 4096 重算，均与
    /// ZSign/codesign 产出不一致（P8-022 深查对齐项）。
    func testGuestSigningSealsInfoPlistSectionAndPreservesAllocation() throws {
        var data = Data(count: 0x6000)
        func write32(_ value: UInt32, at offset: Int) {
            data.replaceSubrange(
                offset..<(offset + 4),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) }
            )
        }
        func write64(_ value: UInt64, at offset: Int) {
            data.replaceSubrange(
                offset..<(offset + 8),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) }
            )
        }
        func writeName(_ name: String, at offset: Int) {
            let bytes = Data(name.utf8)
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        write32(0xFEED_FACF, at: 0)
        write32(0x0100_000C, at: 4)
        write32(6, at: 12) // MH_DYLIB
        write32(3, at: 16)
        write32(72 + 80 + 72 + 16, at: 20)
        // LC_SEGMENT_64 __TEXT + 1 section
        write32(0x19, at: 32)
        write32(72 + 80, at: 36)
        writeName("__TEXT", at: 40)
        write64(0x8000, at: 64) // vmsize
        write64(0x4000, at: 80) // filesize
        write32(1, at: 96) // nsects
        // section_64 __info_plist at 104
        writeName("__info_plist", at: 104)
        writeName("__TEXT", at: 120)
        write64(0x40, at: 104 + 40) // size
        write32(0x1000, at: 104 + 48) // offset
        data.replaceSubrange(
            0x1000..<0x1040, with: Data(repeating: 0x3C, count: 0x40)
        )
        // LC_SEGMENT_64 __LINKEDIT at 184
        write32(0x19, at: 184)
        write32(72, at: 188)
        writeName("__LINKEDIT", at: 192)
        write64(0x8000, at: 208) // vmaddr
        write64(0x4000, at: 216) // vmsize
        write64(0x4000, at: 224) // fileoff
        write64(0x2000, at: 232) // filesize
        // LC_CODE_SIGNATURE at 256, allocation 0x4100..<0x6000
        write32(0x1D, at: 256)
        write32(16, at: 260)
        write32(0x4100, at: 264)
        write32(0x1F00, at: 268)

        let signed = try GuestSignatureSupport.signGuestMachO(
            binaryData: data,
            hostBundleIdentifier: "com.example.host",
            teamIdentifier: "TESTTEAM01",
            subjectCommonName: "Apple Development: Test (TESTTEAM01)",
            cmsSign: { _ in
                var blob = Data([0xFA, 0xDE, 0x0B, 0x01, 0, 0, 0, 72])
                blob += Data(repeating: 0xAB, count: 64)
                return blob
            }
        )
        let structure = try XCTUnwrap(
            GuestSignatureSupport.inspectSignature(binaryData: signed)
        )
        XCTAssertEqual(
            structure.specialSlots, [1, 2],
            "__info_plist section 哈希封存槽 1，requirements 槽 2"
        )
        XCTAssertEqual(
            structure.requirementsText,
            "identifier \"com.example.host\" "
                + "and anchor apple generic "
                + "and certificate leaf[subject.CN] = "
                + "\"Apple Development: Test (TESTTEAM01)\" "
                + "and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
        )
        func littleEndianUInt32(at offset: Int) -> UInt32 {
            signed.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(
                    fromByteOffset: offset, as: UInt32.self
                ))
            }
        }
        func littleEndianUInt64(at offset: Int) -> UInt64 {
            signed.withUnsafeBytes {
                UInt64(littleEndian: $0.loadUnaligned(
                    fromByteOffset: offset, as: UInt64.self
                ))
            }
        }
        XCTAssertEqual(
            littleEndianUInt32(at: 268), 0x1F00,
            "datasize 保留原签名分配，不收缩"
        )
        XCTAssertEqual(signed.count, 0x6000, "文件不截断")
        XCTAssertEqual(
            littleEndianUInt64(at: 216), 0x4000,
            "__LINKEDIT vmsize 保留原值（16 KiB 倍数）"
        )
        XCTAssertEqual(
            littleEndianUInt64(at: 232), 0x2000,
            "__LINKEDIT filesize 与原分配一致"
        )
    }

    /// subject CN 为 BMPString（UTF-16BE）时按 tag 解码，
    /// 不是把原始字节当 UTF-8（会乱码进 requirements，
    /// AMFI 拒绝）；OU 同理从 DER 取。
    func testSubjectCNAndOUDecodedFromCertificateDER() {
        func tlv(_ tag: UInt8, _ content: Data) -> Data {
            var data = Data([tag, UInt8(content.count)])
            data += content
            return data
        }
        let cn = "Apple Development: Test (TESTTEAM01)"
        var bmp = Data()
        for unit in cn.utf16 {
            bmp.append(UInt8(unit >> 8))
            bmp.append(UInt8(unit & 0xFF))
        }
        let cnAttribute = tlv(
            0x30, tlv(0x06, Data([0x55, 0x04, 0x03])) + tlv(0x1E, bmp)
        )
        let ouAttribute = tlv(
            0x30,
            tlv(0x06, Data([0x55, 0x04, 0x0B]))
                + tlv(0x0C, Data("TESTTEAM01".utf8))
        )
        let subject = tlv(0x30, tlv(0x31, cnAttribute) + tlv(0x31, ouAttribute))
        let issuer = tlv(0x30, Data())
        let validity = tlv(0x30, Data())
        let tbs = tlv(
            0x30,
            tlv(0xA0, tlv(0x02, Data([2])))
                + tlv(0x02, Data([1]))
                + tlv(0x30, Data())
                + issuer + validity + subject
        )
        let certificate = tlv(0x30, tbs)
        XCTAssertEqual(
            GuestSignatureSupport.subjectCommonName(
                certificateDER: certificate
            ),
            cn
        )
        XCTAssertEqual(
            GuestSignatureSupport.subjectOrganizationalUnit(
                certificateDER: certificate
            ),
            "TESTTEAM01"
        )
    }

    // MARK: - 登录后证书同步（P8 证书同步）

    /// 可编程证书服务替身：只实现同步逻辑用到的三条路径，
    /// 记录 generate / setActive 调用次数。
    private final class SyncStubCertificateService: CertificateService, @unchecked Sendable {
        var records: [CertificateRecord]
        var generateError: Error?
        var syncDelayNanoseconds: UInt64 = 0
        private(set) var generateCallCount = 0
        private(set) var setActiveCallCount = 0
        private(set) var syncCallCount = 0

        init(records: [CertificateRecord]) {
            self.records = records
        }

        func listCertificates() async throws -> [CertificateRecord] { records }
        func listSignableCertificates() async throws -> [CertificateRecord] {
            let now = Date()
            return records.filter {
                !$0.isRevoked && ($0.expiryDate == nil || $0.expiryDate! > now)
            }
        }
        func certificateStatus(certificateID: String) async throws -> CertificateStatus {
            throw AppError.storage(reason: "stub")
        }
        func nextCertificateExpiry() async throws -> Date? { nil }
        func generateCertificate() async throws -> CertificateRecord {
            generateCallCount += 1
            if let generateError { throw generateError }
            let record = CertificateRecord(
                id: "generated", teamIdentifier: "TEAM1",
                expiryDate: Date().addingTimeInterval(86_400), isActive: true
            )
            records = [record]
            return record
        }
        func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateRecord {
            throw AppError.storage(reason: "stub")
        }
        func exportCertificate(certificateID: String) async throws -> URL {
            throw AppError.storage(reason: "stub")
        }
        func deleteCertificate(certificateID: String) async throws {}
        func setActiveCertificate(certificateID: String) async throws {
            setActiveCallCount += 1
            records = records.map {
                var record = $0
                record.isActive = record.id == certificateID
                return record
            }
        }
        func revokeCertificate(certificateID: String) async throws {}
        func syncCertificateFromPortal(
            expectedTeamIdentifier: String?
        ) async throws -> CertificateSyncOutcome {
            syncCallCount += 1
            if syncDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: syncDelayNanoseconds)
            }
            return try await CertificateSyncLogic.sync(
                service: self,
                expectedTeamIdentifier: expectedTeamIdentifier
            )
        }
    }

    private func syncRecord(
        id: String, team: String? = "TEAM1",
        active: Bool = false, expired: Bool = false
    ) -> CertificateRecord {
        CertificateRecord(
            id: id, teamIdentifier: team,
            expiryDate: Date().addingTimeInterval(expired ? -86_400 : 86_400),
            isActive: active
        )
    }

    func testSyncKeepsExistingActiveCertificateWithoutGenerating() async throws {
        let service = SyncStubCertificateService(
            records: [syncRecord(id: "a", active: true)]
        )
        let outcome = try await service.syncCertificateFromPortal(
            expectedTeamIdentifier: "TEAM1"
        )
        XCTAssertEqual(outcome.record.id, "a")
        XCTAssertEqual(service.generateCallCount, 0)
    }

    func testSyncActivatesExistingCertificateWhenNoneActive() async throws {
        let service = SyncStubCertificateService(
            records: [syncRecord(id: "a")]
        )
        let outcome = try await service.syncCertificateFromPortal(
            expectedTeamIdentifier: "TEAM1"
        )
        XCTAssertEqual(outcome.record.id, "a")
        XCTAssertTrue(outcome.record.isActive)
        XCTAssertEqual(service.generateCallCount, 0)
        XCTAssertEqual(service.setActiveCallCount, 1)
    }

    func testSyncGeneratesWhenNoLocalCertificate() async throws {
        let service = SyncStubCertificateService(records: [])
        let outcome = try await service.syncCertificateFromPortal(
            expectedTeamIdentifier: "TEAM1"
        )
        XCTAssertEqual(outcome.record.id, "generated")
        XCTAssertEqual(service.generateCallCount, 1)
    }

    func testSyncGeneratesWhenOnlyExpiredOrOtherTeamCertificate() async throws {
        let expired = SyncStubCertificateService(
            records: [syncRecord(id: "old", active: true, expired: true)]
        )
        _ = try await expired.syncCertificateFromPortal(
            expectedTeamIdentifier: "TEAM1"
        )
        XCTAssertEqual(expired.generateCallCount, 1)

        let otherTeam = SyncStubCertificateService(
            records: [syncRecord(id: "x", team: "OTHER", active: true)]
        )
        _ = try await otherTeam.syncCertificateFromPortal(
            expectedTeamIdentifier: "TEAM1"
        )
        XCTAssertEqual(otherTeam.generateCallCount, 1)
    }

    func testSyncPropagatesGenerateFailureInsteadOfSilentZero() async {
        let service = SyncStubCertificateService(records: [])
        service.generateError = AppError.signing(reason: "limit reached")
        do {
            _ = try await service.syncCertificateFromPortal(
                expectedTeamIdentifier: "TEAM1"
            )
            XCTFail("同步失败必须抛出，不能静默 0 张")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "signing")
        }
    }

    func testDeleteActiveCertificatePromotesRemaining() async throws {
        let store = InMemoryCertificateStore()
        let defaults = UserDefaults(
            suiteName: "com.livestore.tests.cert-sync-\(UUID().uuidString)"
        ) ?? .standard
        let service = CertificateServiceImpl(
            store: store,
            adapter: makeAdapter(store: store),
            portalSessionProvider: NoPortalSessionProvider(),
            activeIdentifierDefaults: defaults
        )
        try await store.saveCertificate(
            p12Data: Data("a".utf8), password: "", identifier: "cert-a"
        )
        try await store.saveCertificate(
            p12Data: Data("b".utf8), password: "", identifier: "cert-b"
        )
        try await service.setActiveCertificate(certificateID: "cert-a")
        try await service.deleteCertificate(certificateID: "cert-a")
        let remaining = try await service.listCertificates()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, "cert-b")
        XCTAssertEqual(remaining.first?.isActive, true)

        try await service.deleteCertificate(certificateID: "cert-b")
        let empty = try await service.listCertificates()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(defaults.string(forKey: "activeCertificateIdentifier"))
    }

    func testListCertificatesClearsStaleActiveIdentifier() async throws {
        let store = InMemoryCertificateStore()
        let defaults = UserDefaults(
            suiteName: "com.livestore.tests.cert-sync-\(UUID().uuidString)"
        ) ?? .standard
        defaults.set("ghost", forKey: "activeCertificateIdentifier")
        let service = CertificateServiceImpl(
            store: store,
            adapter: makeAdapter(store: store),
            portalSessionProvider: NoPortalSessionProvider(),
            activeIdentifierDefaults: defaults
        )
        let records = try await service.listCertificates()
        XCTAssertTrue(records.isEmpty)
        XCTAssertNil(defaults.string(forKey: "activeCertificateIdentifier"))
    }

    // MARK: - P8-026 重签 App ID 解析与签名前改写

    /// 候选顺序：重签 ID 优先、原始 ID 次之；新建只用
    /// 重签 ID，绝不以原始 ID 新建（原始 ID 被原开发者
    /// 团队占用，1.0 (16) 真机导入现场）。
    func testAppIDCandidatesPreferResignedAndNeverCreateOriginal() {
        let candidates = ResignedAppIDResolver.candidates(
            original: "com.example.app",
            parentOriginal: nil,
            teamIdentifier: "TEAMID1234"
        )
        XCTAssertEqual(candidates, ["com.example.app.TEAMID1234", "com.example.app"])
        XCTAssertEqual(
            ResignedAppIDResolver.creationBundleIdentifier(candidates: candidates),
            "com.example.app.TEAMID1234"
        )
    }

    /// 复用选择：重签与原始都已注册时优先重签；只有
    /// 原始已注册时复用原始（不烧新名额）；大小写
    /// 不敏感且返回门户实际 ID；都未注册返回 nil 走新建。
    func testAppIDReusePrefersResignedThenOriginalCaseInsensitive() {
        let candidates = ["com.example.app.TEAMID1234", "com.example.app"]
        XCTAssertEqual(
            ResignedAppIDResolver.existingBundleIdentifier(
                candidates: candidates,
                registered: ["com.example.app", "Com.Example.App.TeamID1234"]
            ),
            "Com.Example.App.TeamID1234"
        )
        XCTAssertEqual(
            ResignedAppIDResolver.existingBundleIdentifier(
                candidates: candidates,
                registered: ["COM.EXAMPLE.APP"]
            ),
            "COM.EXAMPLE.APP"
        )
        XCTAssertNil(
            ResignedAppIDResolver.existingBundleIdentifier(
                candidates: candidates,
                registered: ["com.example.other"]
            )
        )
    }

    /// 已带 `.团队ID` 后缀的 ID（刷新记录）不双重追加，
    /// 候选去重为单项。
    func testAppIDAlreadyResignedIsNotDoubleAppended() {
        XCTAssertEqual(
            ResignedAppIDResolver.resignedBundleIdentifier(
                original: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234"
            ),
            "com.example.app.TEAMID1234"
        )
        XCTAssertEqual(
            ResignedAppIDResolver.candidates(
                original: "com.example.app.teamid1234",
                parentOriginal: nil,
                teamIdentifier: "TEAMID1234"
            ),
            ["com.example.app.teamid1234"]
        )
    }

    /// 扩展形态：重签父 ID + 后缀
    /// （`com.example.app.TEAMID1234.widget`），不是对扩展
    /// 自身追加团队后缀；刷新记录的已重签扩展原样返回；
    /// 父已重签、扩展仍原始的混合记录也归一到同一形态。
    func testExtensionAppIDUsesResignedParentPlusSuffix() {
        XCTAssertEqual(
            ResignedAppIDResolver.candidates(
                original: "com.example.app.widget",
                parentOriginal: "com.example.app",
                teamIdentifier: "TEAMID1234"
            ),
            ["com.example.app.TEAMID1234.widget", "com.example.app.widget"]
        )
        XCTAssertEqual(
            ResignedAppIDResolver.candidates(
                original: "com.example.app.TEAMID1234.widget",
                parentOriginal: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234"
            ),
            ["com.example.app.TEAMID1234.widget"]
        )
        XCTAssertEqual(
            ResignedAppIDResolver.candidates(
                original: "com.example.app.widget",
                parentOriginal: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234"
            ).first,
            "com.example.app.TEAMID1234.widget"
        )
    }

    /// 配额：免费团队达 10 个本地拦截并点名最早过期；
    /// 未达上限、付费团队不拦截。
    func testAppIDQuotaBlocksFreeTeamAtLimitWithEarliestExpiry() {
        let earliest = Date(timeIntervalSince1970: 1_800_000_000)
        let later = earliest.addingTimeInterval(86_400)
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                registeredCount: 10,
                isFreeTeam: true,
                expirationDates: [later, earliest]
            ),
            .blocked(earliestExpiration: earliest)
        )
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                registeredCount: 10, isFreeTeam: true, expirationDates: []
            ),
            .blocked(earliestExpiration: nil)
        )
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                registeredCount: 9,
                isFreeTeam: true,
                expirationDates: [earliest]
            ),
            .allowed
        )
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                registeredCount: 25,
                isFreeTeam: false,
                expirationDates: [earliest]
            ),
            .allowed
        )
    }

    /// App ID name 清洗：门户只许字母 / 数字 / 空格。
    /// 刷新路径此前把带点号的 Bundle ID 当 name 传，
    /// 首次注册（宿主扩展从未单独注册）被门户拒绝
    /// （1.0 (18) 真机：'com.livestore.app.MPM5N98R49
    /// .LiveProcess' is not a valid name）；显示名含
    /// 连字符 / 表情 / 非 ASCII 同病，一并清洗。
    func testAppIDNameSanitizerStripsDotsAndIllegalCharacters() {
        // 真机现场：name 即扩展 Bundle ID，点号折叠为空格。
        XCTAssertEqual(
            AppIDNameSanitizer.sanitizedName(
                name: "com.livestore.app.MPM5N98R49.LiveProcess",
                bundleIdentifier: "com.livestore.app.MPM5N98R49.LiveProcess"
            ),
            "com livestore app MPM5N98R49 LiveProcess"
        )
        // 普通显示名原样保留；扩展的「父名 扩展名」形态亦然。
        XCTAssertEqual(
            AppIDNameSanitizer.sanitizedName(
                name: "LiveStore LiveProcess",
                bundleIdentifier: "com.livestore.app.TEAMID1234.LiveProcess"
            ),
            "LiveStore LiveProcess"
        )
        // 连字符 / 下划线 / 表情等非法字符折叠为单个空格，
        // 首尾不留空格。
        XCTAssertEqual(
            AppIDNameSanitizer.sanitized("  My-App_2 🎉 Pro! "),
            "My App 2 Pro"
        )
        // 重音字母转写为 ASCII。
        XCTAssertEqual(
            AppIDNameSanitizer.sanitized("Café Über"),
            "Cafe Uber"
        )
        // name 清洗后为空时退化为清洗后的 Bundle ID；
        // 两者皆空才用占位名，保证非空。
        XCTAssertEqual(
            AppIDNameSanitizer.sanitizedName(
                name: "🎉🎉",
                bundleIdentifier: "com.example.app.TEAMID1234"
            ),
            "com example app TEAMID1234"
        )
        XCTAssertEqual(
            AppIDNameSanitizer.sanitizedName(name: "", bundleIdentifier: ""),
            "App"
        )
        // 截断 50 字且不以空格结尾。
        let long = AppIDNameSanitizer.sanitized(
            String(repeating: "a", count: 60)
        )
        XCTAssertEqual(long.count, AppIDNameSanitizer.maximumLength)
        XCTAssertFalse(
            AppIDNameSanitizer.sanitized(
                String(repeating: "a ", count: 40)
            ).hasSuffix(" ")
        )
    }

    /// 签名前改写：主包 ID 与 BGTask 条目按前缀同步，
    /// 非前缀条目与其它键不动。
    func testBundleIdentifierRewriteMainBundleAndTaskIdentifiers() {
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "CFBundleName": "Example",
            "BGTaskSchedulerPermittedIdentifiers": [
                "com.example.app.refresh",
                "com.example.app",
                "com.other.task",
            ],
        ]
        let rewritten = BundleIdentifierRewrite.rewritingInfoPlist(
            plist,
            newBundleIdentifier: "com.example.app.TEAMID1234",
            mappings: [(from: "com.example.app", to: "com.example.app.TEAMID1234")]
        )
        XCTAssertEqual(
            rewritten["CFBundleIdentifier"] as? String,
            "com.example.app.TEAMID1234"
        )
        XCTAssertEqual(rewritten["CFBundleName"] as? String, "Example")
        XCTAssertEqual(
            rewritten["BGTaskSchedulerPermittedIdentifiers"] as? [String],
            [
                "com.example.app.TEAMID1234.refresh",
                "com.example.app.TEAMID1234",
                "com.other.task",
            ]
        )
    }

    /// 扩展改写：自身映射与主包映射都应用（扩展 plist
    /// 的 BGTask 条目可能以扩展 ID 或主 ID 为前缀），
    /// 长前缀优先，不把扩展条目误改成主 ID 形态。
    func testBundleIdentifierRewriteExtensionWithBothMappings() {
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.app.widget",
            "BGTaskSchedulerPermittedIdentifiers": [
                "com.example.app.widget.refresh",
                "com.example.app.refresh",
            ],
        ]
        let rewritten = BundleIdentifierRewrite.rewritingInfoPlist(
            plist,
            newBundleIdentifier: "com.example.app.TEAMID1234.widget",
            mappings: [
                (from: "com.example.app.widget",
                 to: "com.example.app.TEAMID1234.widget"),
                (from: "com.example.app", to: "com.example.app.TEAMID1234"),
            ]
        )
        XCTAssertEqual(
            rewritten["CFBundleIdentifier"] as? String,
            "com.example.app.TEAMID1234.widget"
        )
        XCTAssertEqual(
            rewritten["BGTaskSchedulerPermittedIdentifiers"] as? [String],
            [
                "com.example.app.TEAMID1234.widget.refresh",
                "com.example.app.TEAMID1234.refresh",
            ]
        )
    }

    /// 内置描述文件可用性：覆盖全 + 团队一致才可用；
    /// 团队不一致 / 过期 / 覆盖不全各报各的，不硬签。
    func testEmbeddedProfileUsability() {
        let future = Date().addingTimeInterval(86_400)
        let past = Date().addingTimeInterval(-86_400)
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["TEAMID1234", "TEAMID1234"],
                profileExpirationDates: [future, future],
                bundleCount: 2,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date()
            ),
            .usable
        )
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["OTHERTEAM1"],
                profileExpirationDates: [future],
                bundleCount: 1,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date()
            ),
            .teamMismatch(
                profileTeam: "OTHERTEAM1", certificateTeam: "TEAMID1234"
            )
        )
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["TEAMID1234"],
                profileExpirationDates: [past],
                bundleCount: 1,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date()
            ),
            .expired
        )
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["TEAMID1234"],
                profileExpirationDates: [future],
                bundleCount: 2,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date()
            ),
            .incomplete
        )
        // 团队对、未过期、覆盖全，但内嵌 profile 缺声明
        // group：不可直接复用（否则永不走门户分配自愈），
        // 缺失清单去重保序。
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["TEAMID1234"],
                profileExpirationDates: [future],
                bundleCount: 1,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date(),
                missingApplicationGroups: [
                    "group.com.nicsrvdev.livestore.TEAMID1234",
                    "GROUP.COM.NICSRVDEV.LIVESTORE.TEAMID1234",
                ]
            ),
            .missingApplicationGroups([
                "group.com.nicsrvdev.livestore.TEAMID1234"
            ])
        )
        // 过期 / 团队不一致优先于缺 group（门户路径相同，
        // 报错口径不变）。
        XCTAssertEqual(
            EmbeddedProfileUsability.evaluate(
                profileTeamIdentifiers: ["TEAMID1234"],
                profileExpirationDates: [past],
                bundleCount: 1,
                certificateTeamIdentifier: "TEAMID1234",
                now: Date(),
                missingApplicationGroups: ["group.example.TEAMID1234"]
            ),
            .expired
        )
    }

    // MARK: - P8-027 已登录空库自动获取证书

    /// 可编程签名中心 Store 替身：快照可变，
    /// `refreshAccountStatus` 可模拟启动会话恢复完成
    /// （初始快照未登录、恢复后已登录）。
    @MainActor
    private final class StubSigningCenterStore: SigningCenterStore {
        @Published var snapshot: SigningCenterSnapshot
        var snapshotAfterRefresh: SigningCenterSnapshot?
        private(set) var refreshCallCount = 0

        init(snapshot: SigningCenterSnapshot) {
            self.snapshot = snapshot
        }

        func signIn(
            appleID: String,
            password: String,
            verificationHandler: @escaping AccountVerificationHandler
        ) async throws {}
        func refreshAccountStatus() async throws {
            refreshCallCount += 1
            if let snapshotAfterRefresh {
                snapshot = snapshotAfterRefresh
            }
        }
        func signOut() async throws {}
        func switchTeam(teamIdentifier: String) async throws {}
        func fetchPortalOverview() async throws -> PortalOverview {
            PortalOverview()
        }
    }

    private final class MutableClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func signedInSnapshot() -> SigningCenterSnapshot {
        SigningCenterSnapshot(
            isSignedIn: true, teamIdentifier: "TEAM1"
        )
    }

    /// 判定纯逻辑：未登录不触发、已有可用活动证绝不
    /// 触发、有可用证无活动触发（只激活不申请）、
    /// 同步中不重复、失败退避内不反复申请。
    func testAutoSyncDecision() {
        // syncRecord 的过期日以真实当前时间为基准，此处同基准。
        let now = Date()
        func decide(
            signedIn: Bool = true,
            records: [CertificateRecord] = [],
            syncing: Bool = false,
            lastFailureAt: Date? = nil
        ) -> CertificateAutoSyncDecision {
            CertificateAutoSyncLogic.decide(
                isSignedIn: signedIn,
                certificates: records,
                expectedTeamIdentifier: "TEAM1",
                isSyncing: syncing,
                lastFailureAt: lastFailureAt,
                now: now
            )
        }
        XCTAssertEqual(decide(signedIn: false), .skipNotSignedIn)
        XCTAssertEqual(decide(), .sync)
        XCTAssertEqual(
            decide(records: [syncRecord(id: "a", active: true)]),
            .skipAlreadyHasUsableCertificate
        )
        XCTAssertEqual(decide(records: [syncRecord(id: "a")]), .sync)
        XCTAssertEqual(
            decide(records: [syncRecord(id: "x", team: "OTHER", active: true)]),
            .sync
        )
        XCTAssertEqual(
            decide(records: [syncRecord(id: "old", active: true, expired: true)]),
            .sync
        )
        XCTAssertEqual(decide(syncing: true), .skipInFlight)
        XCTAssertEqual(
            decide(lastFailureAt: now.addingTimeInterval(-60)),
            .skipBackoff(until: now.addingTimeInterval(
                CertificateAutoSyncLogic.failureBackoff - 60
            ))
        )
        XCTAssertEqual(
            decide(lastFailureAt: now.addingTimeInterval(
                -CertificateAutoSyncLogic.failureBackoff - 1
            )),
            .sync
        )
    }

    /// 已登录空库自动同步一次并就绪；已有可用证不触发。
    @MainActor
    func testEnsureCertificateSyncsWhenSignedInAndEmpty() async {
        let service = SyncStubCertificateService(records: [])
        let viewModel = AccountViewModel(
            store: StubSigningCenterStore(snapshot: signedInSnapshot()),
            certificateService: service
        )
        let result = await viewModel.ensureCertificateIfNeeded(
            trigger: .appLaunch
        )
        XCTAssertEqual(result, .ready)
        XCTAssertEqual(service.syncCallCount, 1)
        XCTAssertEqual(service.generateCallCount, 1)
        XCTAssertEqual(viewModel.certificateCount, 1)
        XCTAssertEqual(viewModel.hasActiveCertificate, true)

        // 已有可用活动证：再次触发绝不申请。
        let again = await viewModel.ensureCertificateIfNeeded(
            trigger: .myApps
        )
        XCTAssertEqual(again, .ready)
        XCTAssertEqual(service.syncCallCount, 1)
    }

    /// 会话恢复时序：初始快照未登录（恢复未完成）时
    /// ensure 先重读恢复状态再判定，不误判未登录。
    @MainActor
    func testEnsureCertificateWaitsForSessionRestore() async {
        let store = StubSigningCenterStore(
            snapshot: SigningCenterSnapshot()
        )
        store.snapshotAfterRefresh = signedInSnapshot()
        let service = SyncStubCertificateService(records: [])
        let viewModel = AccountViewModel(
            store: store, certificateService: service
        )
        let result = await viewModel.ensureCertificateIfNeeded(
            trigger: .appLaunch
        )
        XCTAssertEqual(result, .ready)
        XCTAssertEqual(store.refreshCallCount, 1)
        XCTAssertEqual(service.syncCallCount, 1)
    }

    /// 未登录与会话过期明确区分，都不触发同步。
    @MainActor
    func testEnsureCertificateDistinguishesSignedOutAndExpired() async {
        let service = SyncStubCertificateService(records: [])
        let signedOut = AccountViewModel(
            store: StubSigningCenterStore(
                snapshot: SigningCenterSnapshot()
            ),
            certificateService: service
        )
        let signedOutResult = await signedOut.ensureCertificateIfNeeded(
            trigger: .appLaunch
        )
        XCTAssertEqual(signedOutResult, .notSignedIn)

        let expired = AccountViewModel(
            store: StubSigningCenterStore(
                snapshot: SigningCenterSnapshot(
                    isSignedIn: false,
                    teamIdentifier: "TEAM1",
                    needsVerification: true
                )
            ),
            certificateService: service
        )
        let expiredResult = await expired.ensureCertificateIfNeeded(
            trigger: .appLaunch
        )
        XCTAssertEqual(expiredResult, .sessionExpired)
        XCTAssertNotNil(expired.certificateStatusMessage)
        XCTAssertEqual(service.syncCallCount, 0)
    }

    /// 防重入：并发触发只跑一份同步、共享结果。
    @MainActor
    func testEnsureCertificateCoalescesConcurrentTriggers() async {
        let service = SyncStubCertificateService(records: [])
        service.syncDelayNanoseconds = 200_000_000
        let viewModel = AccountViewModel(
            store: StubSigningCenterStore(snapshot: signedInSnapshot()),
            certificateService: service
        )
        async let first = viewModel.ensureCertificateIfNeeded(
            trigger: .appLaunch
        )
        async let second = viewModel.ensureCertificateIfNeeded(
            trigger: .myApps
        )
        let results = await [first, second]
        XCTAssertEqual(results, [.ready, .ready])
        XCTAssertEqual(service.syncCallCount, 1)
        XCTAssertEqual(service.generateCallCount, 1)
    }

    /// 失败退避：失败入状态且退避期内不反复申请；
    /// 退避过后可再试。
    @MainActor
    func testEnsureCertificateBacksOffAfterFailure() async {
        let clock = MutableClock()
        let service = SyncStubCertificateService(records: [])
        service.generateError = AppError.signing(reason: "limit reached")
        let viewModel = AccountViewModel(
            store: StubSigningCenterStore(snapshot: signedInSnapshot()),
            certificateService: service,
            nowProvider: { clock.now }
        )
        let first = await viewModel.ensureCertificateIfNeeded(
            trigger: .certificateDeleted
        )
        guard case .failed = first else {
            XCTFail("首次自动同步应失败，实际为 \(first)")
            return
        }
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(service.syncCallCount, 1)

        let second = await viewModel.ensureCertificateIfNeeded(
            trigger: .myApps
        )
        guard case .backingOff = second else {
            XCTFail("退避期内应跳过，实际为 \(second)")
            return
        }
        XCTAssertEqual(service.syncCallCount, 1, "退避期内不得反复申请")

        clock.now = clock.now.addingTimeInterval(
            CertificateAutoSyncLogic.failureBackoff + 1
        )
        _ = await viewModel.ensureCertificateIfNeeded(trigger: .myApps)
        XCTAssertEqual(service.syncCallCount, 2, "退避过后应可再试")
    }

}

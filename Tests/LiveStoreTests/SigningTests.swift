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
        private(set) var calls: [(appURL: URL, certificateIdentifier: String, teamIdentifier: String, profileBundleIdentifier: String)] = []

        func record(appURL: URL, certificateIdentifier: String, teamIdentifier: String, profileBundleIdentifier: String) {
            lock.withLock {
                calls.append((appURL, certificateIdentifier, teamIdentifier, profileBundleIdentifier))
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
            guestBundleSignerOverride: { appURL, certificateIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
                    teamIdentifier: profile.teamIdentifier,
                    profileBundleIdentifier: profile.bundleIdentifier
                )
            }
        )

        try await adapter.signGuestAppBundle(appURL: guestURL, certificateIdentifier: "cert-1")

        XCTAssertEqual(recorder.calls.count, 1)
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
            guestBundleSignerOverride: { appURL, certificateIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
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
            guestBundleSignerOverride: { appURL, certificateIdentifier, profile in
                recorder.record(
                    appURL: appURL,
                    certificateIdentifier: certificateIdentifier,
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
                guestBundleSignerOverride: { _, _, _ in }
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
            guestBundleSignerOverride: { _, _, _ in }
        )

        do {
            _ = try await adapter.fetchProvisioningProfiles(bundleIdentifiers: ["com.example.guest"])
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
            func fetchProvisioningProfiles(bundleIdentifiers: [String]) async throws -> [FetchedProvisioningProfile] {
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

    // MARK: - P8-022 客人签名 identity 一致性

    /// 客人 entitlements 的 application-identifier 必须与客人
    /// CodeDirectory identifier（客人 bundle ID）一致，而不是
    /// 宿主描述文件里的宿主 application-identifier——后者是
    /// 1.0 (13) 客人签名回调成功却过不了 F_CHECK_LV 的形态。
    func testGuestEntitlementsRewriteApplicationIdentifierToGuest() {
        let hostEntitlements: [String: any Sendable] = [
            "application-identifier": "TESTTEAM01.com.example.host",
            "com.apple.developer.team-identifier": "TESTTEAM01",
            "get-task-allow": true,
            "keychain-access-groups": ["TESTTEAM01.com.example.host"],
            "com.apple.security.application-groups": ["group.com.example.host"],
        ]
        let guestEntitlements = GuestSigningEntitlements.make(
            bundleIdentifier: "com.example.guest",
            teamIdentifier: "TESTTEAM01",
            hostProfileEntitlements: hostEntitlements,
            existingEntitlements: [
                "application-identifier": "OLDTEAM999.com.example.guest",
                "keychain-access-groups": ["OLDTEAM999.com.example.guest"],
            ]
        )

        XCTAssertEqual(
            guestEntitlements["application-identifier"] as? String,
            "TESTTEAM01.com.example.guest"
        )
        XCTAssertEqual(
            guestEntitlements["com.apple.developer.team-identifier"] as? String,
            "TESTTEAM01"
        )
        XCTAssertEqual(guestEntitlements["get-task-allow"] as? Bool, true)
        XCTAssertEqual(
            guestEntitlements["keychain-access-groups"] as? [String],
            ["TESTTEAM01.com.example.guest"],
            "钥匙串组保留客人原有组、只换团队前缀"
        )
        XCTAssertNil(
            guestEntitlements["com.apple.security.application-groups"],
            "客人原本没有的宿主专属 entitlement 不带入"
        )
    }

    /// 扩展 bundle 同理：每个 bundle 的 application-identifier
    /// 按自己的 bundle ID 构造；从未签过的客人（无既有
    /// entitlements）也得到完整的 identity 三件套。
    func testGuestEntitlementsForExtensionAndUnsignedGuest() {
        let hostEntitlements: [String: any Sendable] = [
            "application-identifier": "TESTTEAM01.com.example.host",
            "com.apple.developer.team-identifier": "TESTTEAM01",
            "get-task-allow": true,
        ]
        let extensionEntitlements = GuestSigningEntitlements.make(
            bundleIdentifier: "com.example.guest.ShareExtension",
            teamIdentifier: "TESTTEAM01",
            hostProfileEntitlements: hostEntitlements,
            existingEntitlements: [:]
        )
        XCTAssertEqual(
            extensionEntitlements["application-identifier"] as? String,
            "TESTTEAM01.com.example.guest.ShareExtension"
        )
        XCTAssertEqual(
            extensionEntitlements["com.apple.developer.team-identifier"] as? String,
            "TESTTEAM01"
        )
        XCTAssertNil(extensionEntitlements["keychain-access-groups"])
    }

    /// 指定要求 superblob 的条目类型必须是 3
    /// （kSecDesignatedRequirementType），不是 CodeSignKit 的 1
    /// （kSecHostRequirementType——会拿客人 identifier 去要求
    /// 宿主进程，必然不满足）；表达式含客人 identifier 与团队。
    func testDesignatedRequirementsBlobUsesDesignatedType() {
        let blob = GuestSigningEntitlements.designatedRequirementsBlob(
            identifier: "com.example.guest",
            teamIdentifier: "TESTTEAM01"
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
        XCTAssertTrue(text.contains("com.example.guest"))
        XCTAssertTrue(text.contains("subject.OU"))
        XCTAssertTrue(text.contains("TESTTEAM01"))
    }

    /// DER entitlements 里布尔 true 必须是规范 DER 的
    /// `01 01 FF`，不是 CodeSignKit 的 `01 01 01`。
    func testDEREntitlementsEncodeBooleanCanonically() throws {
        let der = try XCTUnwrap(GuestSigningEntitlements.derEntitlements([
            "application-identifier": "TESTTEAM01.com.example.guest",
            "get-task-allow": true,
        ]))
        let bytes = [UInt8](der)
        XCTAssertEqual(bytes.first, 0x31, "外层为 SET")
        var foundCanonicalTrue = false
        var foundNonCanonicalTrue = false
        for index in 0..<(bytes.count - 2) where bytes[index] == 0x01 && bytes[index + 1] == 0x01 {
            if bytes[index + 2] == 0xFF { foundCanonicalTrue = true }
            if bytes[index + 2] == 0x01 { foundNonCanonicalTrue = true }
        }
        XCTAssertTrue(foundCanonicalTrue, "get-task-allow 应编码为 01 01 FF")
        XCTAssertFalse(foundNonCanonicalTrue, "不得出现 01 01 01")
    }
}

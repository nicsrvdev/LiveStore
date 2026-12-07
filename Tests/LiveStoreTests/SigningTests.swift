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
}

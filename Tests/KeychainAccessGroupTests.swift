import Security
import XCTest
@testable import LiveStore

/// P8-021：Keychain 访问组读写一致性与存量自愈判定。
///
/// 根因回归：证书导入无组写入落入 entitlements 首项 shared 组，
/// LCSharedUtils 却显式查主 App 未授权的 com.livestore.app 组，
/// 已导入证书被误判未设置 JITLess。这里钉住规范组后缀、迁移判定
/// 与 JITLess 存在性判定；真实 Keychain 往返在签名宿主上跑，
/// 未签名 CI 宿主按 requireKeychainAvailable 跳过（环境限制）。
final class KeychainAccessGroupTests: XCTestCase {

    // MARK: - 组名拼装（纯函数）

    func testCanonicalGroupSuffixesArePinned() {
        // 与 entitlements / LCSharedUtils.m / SecItem.m 三处镜像一致，
        // 改后缀必须同步改那三处与 validate 检查。
        XCTAssertEqual(KeychainAccessGroups.certificateGroupSuffix, "com.livestore.app")
        XCTAssertEqual(KeychainAccessGroups.hostPrivateGroupSuffix, "com.nicsrvdev.livestore")
        XCTAssertEqual(
            KeychainAccessGroups.legacySharedGroupSuffix,
            "com.nicsrvdev.livestore.shared"
        )
    }

    func testGroupComposition() {
        XCTAssertEqual(
            KeychainAccessGroups.certificateGroup(teamIdentifier: "ABCDE12345"),
            "ABCDE12345.com.livestore.app"
        )
        XCTAssertEqual(
            KeychainAccessGroups.hostPrivateGroup(teamIdentifier: "ABCDE12345"),
            "ABCDE12345.com.nicsrvdev.livestore"
        )
        XCTAssertEqual(
            KeychainAccessGroups.legacySharedGroup(teamIdentifier: "ABCDE12345"),
            "ABCDE12345.com.nicsrvdev.livestore.shared"
        )
        XCTAssertNil(KeychainAccessGroups.certificateGroup(teamIdentifier: nil))
        XCTAssertNil(KeychainAccessGroups.certificateGroup(teamIdentifier: ""))
    }

    func testHostPrivateServicesCoverAllHostStores() {
        XCTAssertEqual(
            Set(KeychainAccessGroups.hostPrivateServices),
            [
                "com.livestore.certificates",
                "com.livestore.certificate-passwords",
                "com.livestore.account-session",
                "com.livestore.app.keychain-group-registry",
            ]
        )
    }

    // MARK: - 迁移判定（存量自愈）

    func testShouldMigrateMatrix() {
        let canonical = "ABCDE12345.com.livestore.app"
        let legacy = "ABCDE12345.com.nicsrvdev.livestore.shared"
        XCTAssertTrue(KeychainAccessGroups.shouldMigrate(
            foundGroup: legacy, canonicalGroup: canonical
        ))
        XCTAssertFalse(KeychainAccessGroups.shouldMigrate(
            foundGroup: canonical, canonicalGroup: canonical
        ))
        XCTAssertFalse(KeychainAccessGroups.shouldMigrate(
            foundGroup: nil, canonicalGroup: canonical
        ))
        XCTAssertFalse(KeychainAccessGroups.shouldMigrate(
            foundGroup: legacy, canonicalGroup: nil
        ))
    }

    // MARK: - JITLess 存在性判定

    func testPresenceDecisionMatrix() {
        XCTAssertEqual(
            JITLessCertificatePresence.decide(
                passwordItemFound: true, certificateItemFound: true
            ),
            .passwordItem
        )
        XCTAssertEqual(
            JITLessCertificatePresence.decide(
                passwordItemFound: true, certificateItemFound: false
            ),
            .passwordItem
        )
        // 密码条目缺失但证书在：仍视为已设置，不误报未导入。
        XCTAssertEqual(
            JITLessCertificatePresence.decide(
                passwordItemFound: false, certificateItemFound: true
            ),
            .certificateItemOnly
        )
        XCTAssertEqual(
            JITLessCertificatePresence.decide(
                passwordItemFound: false, certificateItemFound: false
            ),
            .none
        )
        XCTAssertTrue(JITLessCertificatePresence.certificateItemOnly.isConfigured)
        XCTAssertFalse(JITLessCertificatePresence.none.isConfigured)
    }

    func testDiagnosticsPresenceAndCanonicalFlag() {
        let legacy = CertificateKeychainDiagnostics(
            passwordItemReadable: true,
            certificateItemReadable: true,
            passwordItemAccessGroup: "ABCDE12345.com.nicsrvdev.livestore.shared",
            canonicalAccessGroup: "ABCDE12345.com.livestore.app"
        )
        XCTAssertEqual(legacy.presence, .passwordItem)
        XCTAssertFalse(legacy.passwordItemInCanonicalGroup)

        let migrated = CertificateKeychainDiagnostics(
            passwordItemReadable: true,
            certificateItemReadable: true,
            passwordItemAccessGroup: "ABCDE12345.com.livestore.app",
            canonicalAccessGroup: "ABCDE12345.com.livestore.app"
        )
        XCTAssertTrue(migrated.passwordItemInCanonicalGroup)

        let certOnly = CertificateKeychainDiagnostics(
            passwordItemReadable: false,
            certificateItemReadable: true,
            passwordItemAccessGroup: nil,
            canonicalAccessGroup: "ABCDE12345.com.livestore.app"
        )
        XCTAssertEqual(certOnly.presence, .certificateItemOnly)
    }

    /// 诊断的规范组由注入的 team ID 决定（不依赖真机签名状态）。
    func testStoreDiagnosticsCanonicalGroupFromTeamProvider() {
        let store = KeychainCertificateStore(
            teamIdentifierProvider: { "ABCDE12345" }
        )
        XCTAssertEqual(
            store.diagnostics().canonicalAccessGroup,
            "ABCDE12345.com.livestore.app"
        )
        let unsigned = KeychainCertificateStore(teamIdentifierProvider: { nil })
        XCTAssertNil(unsigned.diagnostics().canonicalAccessGroup)
    }

    // MARK: - 真实 Keychain（签名宿主）

    /// 写读一致：保存后密码 / 证书可读回，列表含标识，删除后消失。
    func testSaveLoadListDeleteConsistency() async throws {
        try requireKeychainAvailable()
        let store = KeychainCertificateStore(teamIdentifierProvider: { nil })
        let identifier = "test-\(UUID().uuidString)"

        try await store.saveCertificate(
            p12Data: Data([0x01, 0x02]), password: "pw", identifier: identifier
        )
        let password = try await store.loadCertificatePassword(identifier: identifier)
        XCTAssertEqual(password, "pw")
        let identifiers = try await store.listCertificateIdentifiers()
        XCTAssertTrue(identifiers.contains(identifier))
        XCTAssertTrue(store.diagnostics().passwordItemReadable)

        try await store.deleteCertificate(identifier: identifier)
        let afterDelete = try await store.listCertificateIdentifiers()
        XCTAssertFalse(afterDelete.contains(identifier))
    }

    /// 存量自愈：历史无组写入的密码条目（shared 组落点）在规范组
    /// 查询未命中时仍被全查命中，不要求重新导入。
    func testLegacyNoGroupPasswordItemIsFoundByFallback() async throws {
        try requireKeychainAvailable()
        let identifier = "test-\(UUID().uuidString)"
        // 模拟 P8-021 前的写入：不设访问组。
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainAccessGroups.certificatePasswordService,
            kSecAttrAccount as String: identifier,
            kSecValueData as String: Data("legacy-pw".utf8),
            kSecAttrAccessible as String:
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        XCTAssertEqual(SecItemAdd(addQuery as CFDictionary, nil), errSecSuccess)
        defer {
            let deleteQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String:
                    KeychainAccessGroups.certificatePasswordService,
                kSecAttrAccount as String: identifier,
            ]
            SecItemDelete(deleteQuery as CFDictionary)
        }

        // 规范组指向一个不存在的 team 组：规范查询必然未命中，
        // 只能靠无组全查命中历史条目（迁移会失败但读必须成功）。
        let store = KeychainCertificateStore(
            teamIdentifierProvider: { "ZZZZZ99999" }
        )
        let password = try await store.loadCertificatePassword(identifier: identifier)
        XCTAssertEqual(password, "legacy-pw")
        XCTAssertTrue(store.diagnostics().passwordItemReadable)
        XCTAssertFalse(store.diagnostics().passwordItemInCanonicalGroup)
    }
}

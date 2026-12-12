import Security
import XCTest
@testable import LiveStore

/// P8-021：Keychain 访问组读写一致性。
///
/// 根因回归：证书导入无组写入落入 entitlements 首项 shared 组，
/// LCSharedUtils 却显式查主 App 未授权的 com.livestore.app 组，
/// 已导入证书被误判未设置 JITLess。这里钉住规范组后缀、规范组
/// 独占读写与 JITLess 存在性判定；真实 Keychain 往返在签名宿主上跑，
/// 未签名 CI 宿主按 requireKeychainAvailable 跳过（环境限制）。
final class KeychainAccessGroupTests: XCTestCase {

    // MARK: - 组名拼装（纯函数）

    func testCanonicalGroupSuffixesArePinned() {
        // 与 entitlements / LCSharedUtils.m / SecItem.m 三处镜像一致，
        // 改后缀必须同步改那三处与 validate 检查。
        XCTAssertEqual(KeychainAccessGroups.certificateGroupSuffix, "com.livestore.app")
        XCTAssertEqual(KeychainAccessGroups.hostPrivateGroupSuffix, "com.nicsrvdev.livestore")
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
        let otherGroup = CertificateKeychainDiagnostics(
            passwordItemReadable: true,
            certificateItemReadable: true,
            passwordItemAccessGroup: "ABCDE12345.com.nicsrvdev.livestore.shared",
            canonicalAccessGroup: "ABCDE12345.com.livestore.app"
        )
        XCTAssertEqual(otherGroup.presence, .passwordItem)
        XCTAssertFalse(otherGroup.passwordItemInCanonicalGroup)

        let canonical = CertificateKeychainDiagnostics(
            passwordItemReadable: true,
            certificateItemReadable: true,
            passwordItemAccessGroup: "ABCDE12345.com.livestore.app",
            canonicalAccessGroup: "ABCDE12345.com.livestore.app"
        )
        XCTAssertTrue(canonical.passwordItemInCanonicalGroup)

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

    /// P8-064：证书与密码条目必须 AfterFirstUnlock（锁屏 / 后台续签
    /// 要读，WhenUnlocked 锁屏读不到）；旧版 WhenUnlocked 条目解锁读时
    /// 自愈升级。
    func testCertificateItemsAccessibilityAndSelfHeal() async throws {
        try requireKeychainAvailable()
        let store = KeychainCertificateStore(teamIdentifierProvider: { nil })
        let identifier = "test-\(UUID().uuidString)"

        try await store.saveCertificate(
            p12Data: Data([0x01, 0x02]), password: "pw", identifier: identifier
        )
        XCTAssertEqual(
            keychainItemAccessibility(
                service: KeychainAccessGroups.certificateService, account: identifier
            ),
            keychainAfterFirstUnlock
        )
        XCTAssertEqual(
            keychainItemAccessibility(
                service: KeychainAccessGroups.certificatePasswordService,
                account: identifier
            ),
            keychainAfterFirstUnlock
        )
        // 模拟旧版写入：证书条目降回 WhenUnlocked，解锁读后应自愈升级。
        XCTAssertEqual(
            setKeychainItemAccessibility(
                service: KeychainAccessGroups.certificateService,
                account: identifier,
                accessible: keychainWhenUnlocked
            ),
            errSecSuccess
        )
        _ = try await store.loadCertificate(identifier: identifier)
        XCTAssertEqual(
            keychainItemAccessibility(
                service: KeychainAccessGroups.certificateService, account: identifier
            ),
            keychainAfterFirstUnlock
        )
        try await store.deleteCertificate(identifier: identifier)
    }

    /// 规范组独占：规范组外的密码条目（无组写入落入默认组）不被
    /// 读取、诊断也报不可读——不搜索其它组。
    func testPasswordItemOutsideCanonicalGroupIsNotRead() async throws {
        try requireKeychainAvailable()
        let identifier = "test-\(UUID().uuidString)"
        // 无组写入：条目落在默认组，不在下面的规范组里。
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainAccessGroups.certificatePasswordService,
            kSecAttrAccount as String: identifier,
            kSecValueData as String: Data("outside-pw".utf8),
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

        // 规范组指向一个不存在的 team 组：只查规范组必然未命中，
        // 不得靠搜索其它组命中上面的条目。
        let store = KeychainCertificateStore(
            teamIdentifierProvider: { "ZZZZZ99999" }
        )
        do {
            _ = try await store.loadCertificatePassword(identifier: identifier)
            XCTFail("规范组外条目不应被读到")
        } catch {
            XCTAssertTrue(error is AppError)
        }
        XCTAssertFalse(store.diagnostics().passwordItemReadable)
        XCTAssertFalse(store.diagnostics().passwordItemInCanonicalGroup)
    }
}

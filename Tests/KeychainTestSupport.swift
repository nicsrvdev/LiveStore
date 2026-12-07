import Foundation
import Security
import XCTest

/// 探针：当前测试宿主能否正常使用 Keychain。
///
/// CI 用 `CODE_SIGNING_ALLOWED=NO` 构建/测试，测试宿主未签名，SecItem 调用
/// 会失败（拿不到默认访问组）；真机 / 本地签名运行时探针通过，测试正常执行。
/// 用到真实 Keychain 的测试先调用本函数，不可用时跳过而非失败——跳过是
/// 环境限制，不是功能通过；不要把跳过当作验证。
func requireKeychainAvailable() throws {
    let account = "probe-\(UUID().uuidString)"
    let service = "com.livestore.test.keychain-probe"
    var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecValueData as String: Data("probe".utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let status = SecItemAdd(query as CFDictionary, nil)
    defer {
        var deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
    }
    guard status == errSecSuccess || status == errSecDuplicateItem else {
        throw XCTSkip("Keychain unavailable on this host (OSStatus \(status)); needs a signed host")
    }
}

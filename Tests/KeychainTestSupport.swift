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

/// 可达性原始值（断言用，免得每个测试文件都 import Security）。
let keychainAfterFirstUnlock =
    kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
let keychainWhenUnlocked =
    kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String

/// 读一条目当前的可达性（kSecAttrAccessible 原始值）；未命中返回 nil。
/// 查询不带访问组：搜应用可达的全部组，只用于断言可达性本身（P8-064）。
func keychainItemAccessibility(service: String, account: String) -> String? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnAttributes as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let item = result as? [String: Any] else { return nil }
    return item[kSecAttrAccessible as String] as? String
}

/// 把一条目的可达性改成指定值（模拟旧版写入的条目，测自愈迁移）。
@discardableResult
func setKeychainItemAccessibility(
    service: String, account: String, accessible: String
) -> OSStatus {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
    ]
    let update: [String: Any] = [
        kSecAttrAccessible as String: accessible,
    ]
    return SecItemUpdate(query as CFDictionary, update as CFDictionary)
}

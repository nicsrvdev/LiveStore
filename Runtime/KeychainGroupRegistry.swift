// KeychainGroupRegistry.swift — LiveStore Phase 2 Wave 3
//
// 钥匙串组注册表（审计 S5 修复）。
// 映射表（Bundle ID → 钥匙串组 ID）存放在 App Group 内的宿主私有目录
// HostPrivate/KeychainGroups.json 中，每次写入都用 HMAC-SHA256 签名，
// 签名密钥只存在宿主钥匙串中（生成一次，ThisDeviceOnly，不可同步，
// 不设访问组——即只属于宿主应用本身）。
//
// 旧版访客可写的容器信息 plist 里的组 ID 值永不作为权威来源读取：
// 调用方如需沿用旧值，只能把它当作提示传给 register(bundleID:groupID:)
// 重新下发一次，由本注册表重新签名落盘。访客篡改映射文件时 HMAC
// 校验失败，读取按“无映射”处理，伪造不出有效映射；
// 最坏情况是宿主重新下发组 ID。

import CryptoKit
import Foundation
import Security

/// Bundle ID 到钥匙串组 ID 的映射注册表，HMAC 验签。
public final class KeychainGroupRegistry: @unchecked Sendable {

    /// 默认钥匙串服务名（HMAC 密钥条目）。
    public static let defaultKeychainService = "com.livestore.app.keychain-group-registry"
    /// 默认钥匙串账户名（HMAC 密钥条目）。
    public static let defaultKeychainAccount = "hmac-signing-key"
    /// 注册表文件名。
    public static let fileName = "KeychainGroups.json"
    /// 宿主私有目录名（App Group 内）。
    public static let directoryName = "HostPrivate"

    private let baseDirectory: URL
    private let keychainService: String
    private let keychainAccount: String
    private let lock = NSLock()

    /// - Parameters:
    ///   - baseDirectory: 注册表根目录；nil 时用 App Group 容器，
    ///     无 App Group 时回落到 Application Support。
    ///   - keychainService: HMAC 密钥的钥匙串服务名（测试用专属服务名隔离）。
    ///   - keychainAccount: HMAC 密钥的钥匙串账户名。
    public init(
        baseDirectory: URL? = nil,
        keychainService: String = defaultKeychainService,
        keychainAccount: String = defaultKeychainAccount
    ) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else if let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) {
            self.baseDirectory = groupURL
        } else {
            self.baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
    }

    /// 查询一个 Bundle ID 对应的钥匙串组 ID。
    ///
    /// 文件缺失、损坏或 HMAC 校验失败时返回 nil（按“无映射”处理，
    /// 永不信任未经验证的值）。
    ///
    /// - Parameter bundleID: 应用 Bundle ID。
    /// - Returns: 对应的钥匙串组 ID，无映射时为 nil。
    public func groupID(for bundleID: String) -> String? {
        guard (try? BundleIDValidator.validate(bundleID)) != nil else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let envelope = try? readEnvelopeLocked() else { return nil }
        return envelope.mappings[bundleID]
    }

    /// 注册或更新一个 Bundle ID 到钥匙串组 ID 的映射（带 HMAC 签名落盘）。
    ///
    /// 若旧文件存在但 HMAC 校验失败，旧映射会被丢弃，只保留本次写入的
    /// 映射——未经验证的值不可信任，宿主重新下发即可恢复。
    ///
    /// - Parameters:
    ///   - bundleID: 应用 Bundle ID。
    ///   - groupID: 钥匙串组 ID。
    /// - Throws: Bundle ID 或组 ID 非法、钥匙串或写盘失败时抛出 `AppError`。
    public func register(bundleID: String, groupID: String) throws {
        try BundleIDValidator.validate(bundleID)
        do {
            try BundleIDValidator.validate(groupID)
        } catch {
            throw AppError.validation(reason: LocalizedText.string("keychain.error.invalidGroupID"))
        }
        lock.lock()
        defer { lock.unlock() }
        var mappings = (try? readEnvelopeLocked())?.mappings ?? [:]
        mappings[bundleID] = groupID
        try writeEnvelopeLocked(mappings: mappings)
    }

    // MARK: - 私有存储

    /// 注册表文件信封。
    private struct Envelope: Codable {
        var version: Int
        var mappings: [String: String]
        var hmac: String
    }

    private var registryFileURL: URL {
        baseDirectory
            .appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(Self.fileName)
    }

    /// 读取并验签信封；文件缺失、损坏或验签失败时返回 nil。
    private func readEnvelopeLocked() throws -> Envelope? {
        let url = registryFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1 else { return nil }
        guard let key = existingSigningKey() else { return nil }
        let payload = try canonicalPayload(for: envelope.mappings)
        guard let expectedMAC = Data(base64Encoded: envelope.hmac) else { return nil }
        let actualMAC = Data(HMAC<SHA256>.authenticationCode(for: payload, using: key))
        guard Self.constantTimeEqual(expectedMAC, actualMAC) else { return nil }
        return envelope
    }

    /// 签名并原子写盘。
    private func writeEnvelopeLocked(mappings: [String: String]) throws {
        let key = try signingKey()
        let payload = try canonicalPayload(for: mappings)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: payload, using: key))
        let envelope = Envelope(version: 1, mappings: mappings, hmac: mac.base64EncodedString())
        let directory = registryFileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(envelope)
            try data.write(to: registryFileURL, options: [.atomic])
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("keychain.error.writeRegistryFailed", error.localizedDescription))
        }
    }

    /// 映射表的规范序列化（键排序后 JSON），HMAC 的签名对象。
    private func canonicalPayload(for mappings: [String: String]) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: mappings, options: [.sortedKeys])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("keychain.error.serializeMappingFailed", error.localizedDescription))
        }
    }

    /// 常量时间比较，避免时序侧信道。
    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for index in lhs.indices {
            diff |= lhs[index] ^ rhs[index]
        }
        return diff == 0
    }

    // MARK: - HMAC 密钥（宿主钥匙串）

    /// 只读已有的 HMAC 密钥；不存在时返回 nil（不生成）。
    private func existingSigningKey() -> SymmetricKey? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(keyQuery as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// 读取已有的 HMAC 密钥，不存在时生成 32 字节随机密钥并存入钥匙串。
    private func signingKey() throws -> SymmetricKey {
        if let key = existingSigningKey() {
            return key
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AppError.storage(reason: LocalizedText.string("keychain.error.generateSigningKeyFailed"))
        }
        let keyData = Data(bytes)
        var addQuery = keyQuery
        addQuery[kSecValueData as String] = keyData
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // 并发创建：重新读取已落盘的密钥。
            guard let key = existingSigningKey() else {
                throw AppError.storage(reason: LocalizedText.string("keychain.error.readSigningKeyFailed"))
            }
            return key
        }
        guard status == errSecSuccess else {
            throw AppError.storage(reason: LocalizedText.string("keychain.error.saveSigningKeyFailed", Int(status)))
        }
        return SymmetricKey(data: keyData)
    }

    /// 钥匙串查询字典（不含访问组——密钥只属于宿主应用本身）。
    private var keyQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
    }
}

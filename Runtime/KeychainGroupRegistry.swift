// KeychainGroupRegistry.swift — LiveStore Phase 2 Wave 3
//
// 钥匙串组注册表（审计 S5 修复）。
// 映射表（Bundle ID → 钥匙串组 ID）存放在 App Group 内的宿主私有目录
// HostPrivate/KeychainGroups.json 中，每次写入都用 HMAC-SHA256 签名，
// 签名密钥只存在宿主钥匙串中（生成一次，ThisDeviceOnly，不可同步）。
// 访问组（P8-021）：规范组 `<TEAM>.com.nicsrvdev.livestore`（仅主 App
// 授权，见 Core/KeychainAccessGroups.swift）。此前不设访问组，密钥实际
// 落入 entitlements 首项 shared 组，客人 keychain 组 0 可读——拿到 HMAC
// 密钥即可伪造组映射，与本文件防篡改目的相悖。读时规范组未命中则无组
// 全查历史密钥并迁移，存量映射不失效。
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
    public static let defaultKeychainService = KeychainAccessGroups.keychainGroupRegistryService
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

    /// 规范访问组（仅主 App 授权）；team 未知时为 nil，走无组读写。
    /// 测试注入专属 service 时仍按同一规则解析，组名与生产一致。
    private var canonicalGroup: String? {
        KeychainAccessGroups.hostPrivateGroup(
            teamIdentifier: LCSharedUtils.teamIdentifier()
        )
    }

    /// 历史密钥所在 shared 组（迁移后删除旧副本用）。
    private var legacyGroup: String? {
        KeychainAccessGroups.legacySharedGroup(
            teamIdentifier: LCSharedUtils.teamIdentifier()
        )
    }

    /// 只读已有的 HMAC 密钥；不存在时返回 nil（不生成）。
    /// 规范组未命中时无组全查历史 shared 组密钥，命中则迁移自愈
    /// （密钥值不变，已签名映射继续有效）。
    private func existingSigningKey() -> SymmetricKey? {
        if let group = canonicalGroup,
           let found = copyKeyItem(accessGroup: group) {
            return found.key
        }
        guard let found = copyKeyItem(accessGroup: nil) else { return nil }
        if KeychainAccessGroups.shouldMigrate(
            foundGroup: found.accessGroup,
            canonicalGroup: canonicalGroup
        ), let canonicalGroup {
            let status = addKeyItem(data: found.data, accessGroup: canonicalGroup)
            if status == errSecSuccess, let fromGroup = found.accessGroup {
                _ = SecItemDelete(
                    keyQuery(accessGroup: fromGroup) as CFDictionary
                )
            }
        }
        return found.key
    }

    /// 读密钥条目（密钥 + 原始字节 + 实际所在组）；未命中 / 长度
    /// 不对返回 nil。
    private func copyKeyItem(
        accessGroup: String?
    ) -> (key: SymmetricKey, data: Data, accessGroup: String?)? {
        var query = keyQuery(accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let attributes = item as? [String: Any],
              let data = attributes[kSecValueData as String] as? Data,
              data.count == 32 else { return nil }
        return (
            SymmetricKey(data: data),
            data,
            attributes[kSecAttrAccessGroup as String] as? String
        )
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
        var status = addKeyItem(data: keyData, accessGroup: canonicalGroup)
        if status == errSecMissingEntitlement, canonicalGroup != nil {
            // 重签描述文件裁掉规范组：回落无组写入，功能不中断。
            status = addKeyItem(data: keyData, accessGroup: nil)
        }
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
        if let legacyGroup, legacyGroup != canonicalGroup {
            _ = SecItemDelete(keyQuery(accessGroup: legacyGroup) as CFDictionary)
        }
        return SymmetricKey(data: keyData)
    }

    private func addKeyItem(data: Data, accessGroup: String?) -> OSStatus {
        var addQuery = keyQuery(accessGroup: accessGroup)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrSynchronizable as String] = false
        return SecItemAdd(addQuery as CFDictionary, nil)
    }

    /// 钥匙串查询字典。`accessGroup` 为 nil 时不写该键，即搜索全部
    /// 已授权组（历史 shared 组密钥自愈命中靠这一档）。
    private func keyQuery(accessGroup: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

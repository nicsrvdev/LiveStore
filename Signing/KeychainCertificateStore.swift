// KeychainCertificateStore.swift — LiveStore Phase 2
//
// Keychain 证书存储（Keychain-only，审计 S2 / 决策 6）。
// 证书 P12 字节与密码只写入宿主 Keychain，绝不写入 UserDefaults 与文件。
//
// 访问组：不显式设置 `kSecAttrAccessGroup`，条目落入系统默认的宿主专属组
// `<TeamID>.com.livestore.app`（即计划中的 `TEAM.com.livestore.app`），
// 不与任何客应用共享；`kSecAttrAccessible` 用 `ThisDeviceOnly`，
// 证书不随备份离开本机。
// 标识：以证书序列号作 `kSecAttrAccount`；`listCertificateIdentifiers`
// 只取属性（`kSecReturnAttributes`），不读任何秘密内容。

import Foundation
import Security

/// 基于 SecItem 的证书存储。
public final class KeychainCertificateStore: CertificateStore, Sendable {

    /// P12 条目的 service 名。
    private let certificateService = "com.livestore.certificates"
    /// 密码条目的 service 名。
    private let passwordService = "com.livestore.certificate-passwords"

    /// 显式访问组；为 nil 时用系统默认的宿主专属组（见文件头说明）。
    private let accessGroup: String?
    private let logger: UnifiedLogger

    /// 创建一个 Keychain 证书存储。
    ///
    /// - Parameters:
    ///   - accessGroup: 显式 Keychain 访问组；默认 nil（宿主专属默认组）。
    ///   - logger: 统一日志。
    public init(accessGroup: String? = nil, logger: UnifiedLogger = .shared) {
        self.accessGroup = accessGroup
        self.logger = logger
    }

    // MARK: - CertificateStore

    /// 保存一张证书到 Keychain（P12 与密码各一条目）。
    ///
    /// 已存在同标识时覆盖；密码写入失败时回滚已写的 P12 条目，不留半写状态。
    public func saveCertificate(p12Data: Data, password: String, identifier: String) async throws {
        try validateIdentifier(identifier)
        try saveItem(data: p12Data, service: certificateService, account: identifier)
        do {
            guard let passwordData = password.data(using: .utf8) else {
                throw AppError.storage(reason: LocalizedText.string("cert.error.passwordEncodeFailed"))
            }
            try saveItem(data: passwordData, service: passwordService, account: identifier)
        } catch {
            try? deleteItem(service: certificateService, account: identifier)
            throw error
        }
        logger.debug("证书已存入 Keychain：\(identifier)", category: .signing)
    }

    /// 从 Keychain 读取一张证书的 P12 数据。
    public func loadCertificate(identifier: String) async throws -> Data {
        try validateIdentifier(identifier)
        return try loadItem(service: certificateService, account: identifier)
    }

    /// 从 Keychain 读取一张证书的密码。
    public func loadCertificatePassword(identifier: String) async throws -> String {
        try validateIdentifier(identifier)
        let data = try loadItem(service: passwordService, account: identifier)
        guard let password = String(data: data, encoding: .utf8) else {
            throw AppError.storage(reason: LocalizedText.string("cert.error.passwordCorrupted"))
        }
        return password
    }

    /// 从 Keychain 删除一张证书及其密码；不存在时视为成功（幂等）。
    public func deleteCertificate(identifier: String) async throws {
        try validateIdentifier(identifier)
        try? deleteItem(service: certificateService, account: identifier)
        try? deleteItem(service: passwordService, account: identifier)
        logger.debug("证书已从 Keychain 删除：\(identifier)", category: .signing)
    }

    /// 列出 Keychain 中全部证书的标识（只读属性，不读秘密内容）。
    public func listCertificateIdentifiers() async throws -> [String] {
        var query = baseQuery(service: certificateService)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            logger.debug("列出证书标识失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.listReadFailed"))
        }
        guard let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    // MARK: - SecItem 封装

    /// 标识只允许非空字符串；序列号为十六进制，不含路径分隔符。
    private func validateIdentifier(_ identifier: String) throws {
        guard !identifier.isEmpty, !identifier.contains("/") else {
            throw AppError.validation(reason: LocalizedText.string("cert.error.invalidIdentifier"))
        }
    }

    /// 基础查询字典：通用密码类 + service + account + 宿主专属组。
    private func baseQuery(service: String, account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    /// 新增或覆盖一条目。
    private func saveItem(data: Data, service: String, account: String) throws {
        var attributes = baseQuery(service: service, account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let query = baseQuery(service: service, account: account)
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else {
            logger.debug("Keychain 写入失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.saveFailed"))
        }
    }

    /// 读回一条目的秘密内容；不存在时报“找不到证书”。
    private func loadItem(service: String, account: String) throws -> Data {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            throw AppError.storage(reason: LocalizedText.string("cert.error.notFound", account))
        }
        guard status == errSecSuccess, let data = result as? Data else {
            logger.debug("Keychain 读取失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.readFailed"))
        }
        return data
    }

    /// 删除一条目；不存在时不报错。
    private func deleteItem(service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            logger.debug("Keychain 删除失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.deleteFailed"))
        }
    }
}

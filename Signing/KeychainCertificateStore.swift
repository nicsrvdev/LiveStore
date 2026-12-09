// KeychainCertificateStore.swift — LiveStore Phase 2 / P8-021
//
// Keychain 证书存储（Keychain-only，审计 S2 / 决策 6）。
// 证书 P12 字节与密码只写入宿主 Keychain，绝不写入 UserDefaults 与文件。
//
// 访问组（P8-021 修复，见 Core/KeychainAccessGroups.swift）：
// 规范组 `<TEAM>.com.livestore.app`，主 App 与 LiveProcess 的
// entitlements 都含此组，客人 SecItem 重定向（shared / shared.N）
// 永不指向它。此前不设访问组，条目落入 entitlements 首项 shared 组，
// 而 LCSharedUtils.certificatePassword 显式查 com.livestore.app 组
// （主 App 未授权该组），已导入证书被误判未设置 JITLess。
// 读：先查规范组，未命中无组全查（历史 shared 组条目自愈命中），
// 命中历史组时迁移到规范组并删除旧副本，存量数据不需重新导入。
// 写：写规范组并清掉同标识的历史组副本；规范组未授权
// （errSecMissingEntitlement，重签描述文件裁掉该组）时回落无组写入，
// 功能不中断，读侧全查仍能命中。
// 标识：以证书序列号作 `kSecAttrAccount`；`listCertificateIdentifiers`
// 只取属性（`kSecReturnAttributes`），不读任何秘密内容。

import Foundation
import Security

/// 证书 Keychain 诊断状态（只报条目是否可读与所在组，不含任何值）。
public struct CertificateKeychainDiagnostics: Equatable, Sendable {
    /// 密码条目是否存在且可读（属性查询命中）。
    public var passwordItemReadable: Bool
    /// 证书条目是否存在且可读（属性查询命中）。
    public var certificateItemReadable: Bool
    /// 密码条目实际所在访问组；未命中或读不到时为 nil。
    public var passwordItemAccessGroup: String?
    /// 规范访问组；team ID 未知时为 nil。
    public var canonicalAccessGroup: String?

    /// 密码条目是否已在规范组（历史组条目为 false，迁移后为 true）。
    public var passwordItemInCanonicalGroup: Bool {
        guard let passwordItemAccessGroup, let canonicalAccessGroup else {
            return false
        }
        return passwordItemAccessGroup == canonicalAccessGroup
    }

    /// JITLess 判定结果（与 LCSharedUtils.certificatePassword 一致）。
    public var presence: JITLessCertificatePresence {
        JITLessCertificatePresence.decide(
            passwordItemFound: passwordItemReadable,
            certificateItemFound: certificateItemReadable
        )
    }
}

/// 基于 SecItem 的证书存储。
public final class KeychainCertificateStore: CertificateStore, Sendable {

    /// P12 条目的 service 名。
    private let certificateService = KeychainAccessGroups.certificateService
    /// 密码条目的 service 名。
    private let passwordService = KeychainAccessGroups.certificatePasswordService

    /// 显式规范组覆盖（测试注入）；为 nil 时按 team ID 解析规范组。
    private let accessGroupOverride: String?
    private let teamIdentifierProvider: @Sendable () -> String?
    private let logger: UnifiedLogger

    /// 创建一个 Keychain 证书存储。
    ///
    /// - Parameters:
    ///   - accessGroup: 显式规范访问组；默认 nil（按 team ID 解析
    ///     `<TEAM>.com.livestore.app`，team 未知时无组读写）。
    ///   - teamIdentifierProvider: team ID 来源，默认与 ObjC 侧
    ///     `LCSharedUtils.teamIdentifier` 同源。
    ///   - logger: 统一日志。
    public init(
        accessGroup: String? = nil,
        teamIdentifierProvider: @escaping @Sendable () -> String? = {
            LCSharedUtils.teamIdentifier()
        },
        logger: UnifiedLogger = .shared
    ) {
        self.accessGroupOverride = accessGroup
        self.teamIdentifierProvider = teamIdentifierProvider
        self.logger = logger
    }

    /// 规范访问组；team ID 未知（未签名构建）时为 nil，走无组读写。
    private var canonicalGroup: String? {
        if let accessGroupOverride { return accessGroupOverride }
        return KeychainAccessGroups.certificateGroup(
            teamIdentifier: teamIdentifierProvider()
        )
    }

    /// 历史条目所在 shared 组（迁移后删除旧副本用）。
    private var legacyGroup: String? {
        guard accessGroupOverride == nil else { return nil }
        return KeychainAccessGroups.legacySharedGroup(
            teamIdentifier: teamIdentifierProvider()
        )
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
    ///
    /// 规范组、历史组与无组全查各删一遍，确保历史副本不残留。
    public func deleteCertificate(identifier: String) async throws {
        try validateIdentifier(identifier)
        try? deleteItem(service: certificateService, account: identifier)
        try? deleteItem(service: passwordService, account: identifier)
        logger.debug("证书已从 Keychain 删除：\(identifier)", category: .signing)
    }

    /// 列出 Keychain 中全部证书的标识（只读属性，不读秘密内容）。
    ///
    /// 无组全查，历史组与规范组条目都列出并去重；顺带把每个标识的
    /// 证书 / 密码条目自愈迁移到规范组（尽力而为，失败不阻断列表）。
    public func listCertificateIdentifiers() async throws -> [String] {
        var query = baseQuery(service: certificateService, account: nil, accessGroup: nil)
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
        var seen = Set<String>()
        var identifiers: [String] = []
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  seen.insert(account).inserted else { continue }
            identifiers.append(account)
        }
        for identifier in identifiers {
            migrateItemIfNeeded(service: certificateService, account: identifier)
            migrateItemIfNeeded(service: passwordService, account: identifier)
        }
        return identifiers
    }

    // MARK: - 诊断（P8-021）

    /// 证书密码 / 证书条目是否可读（属性查询，不读值、不迁移）。
    ///
    /// 供 JITLess 诊断页显示；接线点见 P8-021 汇报。
    public func diagnostics() -> CertificateKeychainDiagnostics {
        let passwordGroup = itemAccessGroup(service: passwordService)
        let certificateGroup = itemAccessGroup(service: certificateService)
        return CertificateKeychainDiagnostics(
            passwordItemReadable: passwordGroup != nil,
            certificateItemReadable: certificateGroup != nil,
            passwordItemAccessGroup: passwordGroup,
            canonicalAccessGroup: canonicalGroup
        )
    }

    /// 属性查询一条目实际所在组；未命中返回 nil。
    /// 命中但组名读不到时返回空串占位（仍算可读）。
    private func itemAccessGroup(service: String) -> String? {
        var query = baseQuery(service: service, account: nil, accessGroup: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let attributes = result as? [String: Any] else {
            return nil
        }
        return attributes[kSecAttrAccessGroup as String] as? String ?? ""
    }

    // MARK: - SecItem 封装

    /// 标识只允许非空字符串；序列号为十六进制，不含路径分隔符。
    private func validateIdentifier(_ identifier: String) throws {
        guard !identifier.isEmpty, !identifier.contains("/") else {
            throw AppError.validation(reason: LocalizedText.string("cert.error.invalidIdentifier"))
        }
    }

    /// 基础查询字典。`accessGroup` 为 nil 时不写该键，即搜索全部
    /// 已授权组（历史条目自愈命中靠这一档）。
    private func baseQuery(
        service: String,
        account: String?,
        accessGroup: String?
    ) -> [String: Any] {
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

    /// 新增或覆盖一条目到规范组，并清掉历史组同标识副本。
    ///
    /// 规范组未授权（重签裁组）时回落无组写入，保证导入不中断。
    private func saveItem(data: Data, service: String, account: String) throws {
        let group = canonicalGroup
        var status = addOrUpdate(
            data: data, service: service, account: account, accessGroup: group
        )
        if status == errSecMissingEntitlement, group != nil {
            logger.debug(
                "规范组未授权，证书条目回落无组写入：OSStatus \(status)",
                category: .signing
            )
            status = addOrUpdate(
                data: data, service: service, account: account, accessGroup: nil
            )
        }
        guard status == errSecSuccess else {
            logger.debug("Keychain 写入失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.saveFailed"))
        }
        if let legacyGroup, legacyGroup != group {
            _ = SecItemDelete(
                baseQuery(service: service, account: account, accessGroup: legacyGroup)
                    as CFDictionary
            )
        }
    }

    private func addOrUpdate(
        data: Data,
        service: String,
        account: String,
        accessGroup: String?
    ) -> OSStatus {
        var attributes = baseQuery(
            service: service, account: account, accessGroup: accessGroup
        )
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let query = baseQuery(
                service: service, account: account, accessGroup: accessGroup
            )
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String:
                    kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        }
        return status
    }

    /// 读回一条目的秘密内容；规范组未命中时无组全查历史组，
    /// 命中历史组则自愈迁移。两档皆无时报“找不到证书”。
    private func loadItem(service: String, account: String) throws -> Data {
        if let group = canonicalGroup,
           let found = copyItem(service: service, account: account, accessGroup: group) {
            return found.data
        }
        guard let found = copyItem(service: service, account: account, accessGroup: nil) else {
            throw AppError.storage(
                reason: LocalizedText.string("cert.error.notFound", account)
            )
        }
        if KeychainAccessGroups.shouldMigrate(
            foundGroup: found.accessGroup,
            canonicalGroup: canonicalGroup
        ) {
            migrate(
                data: found.data,
                service: service,
                account: account,
                fromGroup: found.accessGroup
            )
        }
        return found.data
    }

    /// 读一条目（数据 + 实际所在组）；未命中 / 出错返回 nil。
    private func copyItem(
        service: String,
        account: String,
        accessGroup: String?
    ) -> (data: Data, accessGroup: String?)? {
        var query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let attributes = result as? [String: Any],
              let data = attributes[kSecValueData as String] as? Data else {
            return nil
        }
        return (data, attributes[kSecAttrAccessGroup as String] as? String)
    }

    /// 把历史组条目迁到规范组并删除旧副本（尽力而为）。
    private func migrateItemIfNeeded(service: String, account: String) {
        guard let canonicalGroup else { return }
        if copyItem(service: service, account: account, accessGroup: canonicalGroup) != nil {
            // 规范组已有：清掉历史组残留副本即可。
            if let legacyGroup, legacyGroup != canonicalGroup {
                _ = SecItemDelete(
                    baseQuery(service: service, account: account, accessGroup: legacyGroup)
                        as CFDictionary
                )
            }
            return
        }
        guard let found = copyItem(service: service, account: account, accessGroup: nil),
              KeychainAccessGroups.shouldMigrate(
                  foundGroup: found.accessGroup,
                  canonicalGroup: canonicalGroup
              ) else { return }
        migrate(
            data: found.data,
            service: service,
            account: account,
            fromGroup: found.accessGroup
        )
    }

    private func migrate(
        data: Data,
        service: String,
        account: String,
        fromGroup: String?
    ) {
        guard let canonicalGroup else { return }
        let status = addOrUpdate(
            data: data, service: service, account: account, accessGroup: canonicalGroup
        )
        guard status == errSecSuccess else {
            logger.debug(
                "证书条目迁移到规范组失败，保留历史组条目：OSStatus \(status)",
                category: .signing
            )
            return
        }
        if let fromGroup {
            _ = SecItemDelete(
                baseQuery(service: service, account: account, accessGroup: fromGroup)
                    as CFDictionary
            )
        }
        logger.debug("证书条目已迁移到规范访问组：\(account)", category: .signing)
    }

    /// 删除一条目（规范组、历史组、无组全查各一遍）；不存在时不报错。
    private func deleteItem(service: String, account: String) throws {
        var lastStatus = errSecSuccess
        for group in [canonicalGroup, legacyGroup, nil] {
            let query = baseQuery(service: service, account: account, accessGroup: group)
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess, status != errSecItemNotFound {
                lastStatus = status
            }
        }
        guard lastStatus == errSecSuccess else {
            logger.debug("Keychain 删除失败：OSStatus \(lastStatus)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.deleteFailed"))
        }
    }
}

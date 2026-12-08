// AccountSessionStorage.swift — LiveStore Phase 7 Wave 1b
//
// 账号会话存储：SideSign.AuthSession + 团队列表 + 选中团队、ADI blob、
// Anisette 标识与上次 Anisette 头，分条目存宿主专属 Keychain
//（仿 KeychainCertificateStore：generic password、
// WhenUnlockedThisDeviceOnly、不设访问组落入宿主专属组）。
// 密码绝不落盘；会话令牌只进 Keychain，不进 UserDefaults / 文件。
//
// 分条目的原因：signOut 按 keepAnisetteDataAfterLogout /
// keepAnisetteHeadersAfterLogout 决定清理范围——会话条目总是删，
// ADI blob + 标识、Anisette 头可按设置保留供下次登录复用。
//
// 注意 `SideSign.Team` 的 Codable 不带 account（encode 只写
// teamId/name/teamType）：读回时由 AccountSessionService 用
// SideSign.AuthSession.account 重新组装 Team.account。

import Foundation
import Security
import SideSign

/// 已持久化的账号记录（会话 + 团队 + 选中团队）。
struct StoredAccountRecord: Codable, Sendable {
    var authSession: SideSign.AuthSession
    var teams: [SideSign.Team]
    var selectedTeamID: String
}

/// 会话存储接缝：生产实现为 Keychain，测试注入内存替身。
protocol AccountSessionStorage: Sendable {
    func loadRecord() throws -> StoredAccountRecord?
    func saveRecord(_ record: StoredAccountRecord) throws
    func deleteRecord() throws

    func loadAdiBlob() throws -> Data?
    func saveAdiBlob(_ blob: Data) throws
    func deleteAdiBlob() throws

    func loadAnisetteIdentifier() throws -> String?
    func saveAnisetteIdentifier(_ identifier: String) throws
    func deleteAnisetteIdentifier() throws

    func loadAnisetteHeaders() throws -> SideSign.AnisetteData?
    func saveAnisetteHeaders(_ headers: SideSign.AnisetteData) throws
    func deleteAnisetteHeaders() throws
}

/// 基于 SecItem 的账号会话存储。
final class KeychainAccountSessionStorage: AccountSessionStorage, Sendable {

    /// 独立 service 名，与证书条目（com.livestore.certificates）分开。
    private let service = "com.livestore.account-session"

    private enum ItemAccount: String {
        case record = "auth-session"
        case adiBlob = "adi-blob"
        case anisetteIdentifier = "anisette-identifier"
        case anisetteHeaders = "anisette-headers"
    }

    private let accessGroup: String?
    private let logger: UnifiedLogger

    init(accessGroup: String? = nil, logger: UnifiedLogger = .shared) {
        self.accessGroup = accessGroup
        self.logger = logger
    }

    // MARK: - AccountSessionStorage

    func loadRecord() throws -> StoredAccountRecord? {
        guard let data = try loadItem(account: .record) else { return nil }
        do {
            return try JSONDecoder().decode(StoredAccountRecord.self, from: data)
        } catch {
            logger.debug("账号会话记录解码失败：\(error.localizedDescription)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("account.session.error.corrupted"))
        }
    }

    func saveRecord(_ record: StoredAccountRecord) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(record)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("account.session.error.encodeFailed"))
        }
        try saveItem(data: data, account: .record)
    }

    func deleteRecord() throws {
        try deleteItem(account: .record)
    }

    func loadAdiBlob() throws -> Data? {
        try loadItem(account: .adiBlob)
    }

    func saveAdiBlob(_ blob: Data) throws {
        try saveItem(data: blob, account: .adiBlob)
    }

    func deleteAdiBlob() throws {
        try deleteItem(account: .adiBlob)
    }

    func loadAnisetteIdentifier() throws -> String? {
        guard let data = try loadItem(account: .anisetteIdentifier) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveAnisetteIdentifier(_ identifier: String) throws {
        guard let data = identifier.data(using: .utf8) else {
            throw AppError.storage(reason: LocalizedText.string("account.session.error.anisetteIdentifierEncodeFailed"))
        }
        try saveItem(data: data, account: .anisetteIdentifier)
    }

    func deleteAnisetteIdentifier() throws {
        try deleteItem(account: .anisetteIdentifier)
    }

    func loadAnisetteHeaders() throws -> SideSign.AnisetteData? {
        guard let data = try loadItem(account: .anisetteHeaders) else { return nil }
        do {
            return try JSONDecoder().decode(SideSign.AnisetteData.self, from: data)
        } catch {
            // 头损坏不阻断登录：当作无保留头，重新生成。
            logger.debug("已存 Anisette 头解码失败，忽略：\(error.localizedDescription)", category: .signing)
            return nil
        }
    }

    func saveAnisetteHeaders(_ headers: SideSign.AnisetteData) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(headers)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("account.session.error.anisetteHeaderEncodeFailed"))
        }
        try saveItem(data: data, account: .anisetteHeaders)
    }

    func deleteAnisetteHeaders() throws {
        try deleteItem(account: .anisetteHeaders)
    }

    // MARK: - SecItem 封装

    private func baseQuery(account: ItemAccount) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func saveItem(data: Data, account: ItemAccount) throws {
        var attributes = baseQuery(account: account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            status = SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else {
            logger.debug("账号会话 Keychain 写入失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("account.session.error.saveFailed"))
        }
    }

    /// 读回一条目；不存在返回 nil（未登录是正常状态，不是错误）。
    private func loadItem(account: ItemAccount) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            logger.debug("账号会话 Keychain 读取失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("account.session.error.readFailed"))
        }
        return data
    }

    private func deleteItem(account: ItemAccount) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            logger.debug("账号会话 Keychain 删除失败：OSStatus \(status)", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("account.session.error.clearFailed"))
        }
    }
}

// SideSignAdapterImpl.swift — LiveStore Phase 2
//
// 底层签名 SPI 的实现：把 `SideSignServiceProvider` 的调用翻译为 SideSign
//（`AppBundleSigner` / `PKCS12Parser` / `CertificateParser`）的操作。
// 本文件只做翻译与错误映射，不含业务决策；证书的来源与去向由调用方决定。
// 错误约定：全部失败都以 Core 的 `AppError` 抛出；底层错误的原始内容只进
// 调试日志，绝不原样作为用户可见的原因。

import Foundation
import SideSign

/// 门户会话：一次 DeveloperPortal 调用需要的会话与团队。
///
/// 由账号模块提供（Wave 6/7 接线）；本层只消费，不负责登录与刷新。
/// 注意：`Team` / `AppID` / `Session` 必须写 `SideSign.` 前缀——
/// 应用自身的 Core Data 模型里也有同名的 `Team` / `AppID` 实体
/// （`LiveStore.Team` 是 NSManagedObject），不加前缀会解析到应用侧类型，
/// 导致与 SideSign API 的类型不匹配。
public struct PortalSession: Sendable {
    /// 已登录的 Apple 开发者账号会话。
    public let session: SideSign.Session
    /// 会话所属的开发团队。
    public let team: SideSign.Team

    public init(session: SideSign.Session, team: SideSign.Team) {
        self.session = session
        self.team = team
    }
}

/// 提供当前已登录的 Apple 开发者账号会话。
///
/// 未登录时返回 nil；会话已过期或读取失败时抛出 `AppError`。
public protocol PortalSessionProvider: AnyObject, Sendable {
    func currentPortalSession() async throws -> PortalSession?
}

/// 底层签名 SPI 的 SideSign 实现。
public final class SideSignAdapterImpl: SideSignServiceProvider, Sendable {

    private let store: any CertificateStore
    private let configuration: Configuration
    private let portal: DeveloperPortal
    private let portalSessionProvider: (any PortalSessionProvider)?
    private let logger: UnifiedLogger

    /// 创建一个适配器。
    ///
    /// - Parameters:
    ///   - store: 证书存储（Keychain-only），用于按标识取回 P12 与密码。
    ///   - configuration: 类型化配置，用于读取已存的团队 ID 等非敏感元数据。
    ///   - portal: DeveloperPortal 客户端，默认共享实例。
    ///   - portalSessionProvider: 门户会话提供方；为 nil 时凡需门户的操作
    ///     均以“未登录”失败，绝不静默成功。
    ///   - logger: 统一日志。
    public init(
        store: any CertificateStore,
        configuration: Configuration = Configuration(),
        portal: DeveloperPortal = .shared,
        portalSessionProvider: (any PortalSessionProvider)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.store = store
        self.configuration = configuration
        self.portal = portal
        self.portalSessionProvider = portalSessionProvider
        self.logger = logger
    }

    // MARK: - SideSignServiceProvider

    /// 对一个 .app 包签名。
    ///
    /// 证书密钥来自 Keychain 存储；描述文件优先用应用内置的
    /// `embedded.mobileprovision`，缺失时尝试从门户下载团队描述文件。
    public func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {
        // 底层签名器（AppBundleSigner）的 Entitlements 取自描述文件，没有
        // 注入外部 Entitlements 的入口；收到外部数据时明确失败，不静默丢弃。
        if let entitlements, !entitlements.isEmpty {
            throw AppError.validation(reason: LocalizedText.string("signing.error.customEntitlementsUnsupported"))
        }

        let keyStore = try await loadKeyStore(identifier: certificateIdentifier)

        if let notAfter = keyStore.certificate.notAfter, notAfter <= Date() {
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateExpired", certificateIdentifier))
        }

        guard let appBundle = AppBundle(fileURL: appURL) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.appBundleParseFailed", appURL.lastPathComponent))
        }

        let portalSession = await currentPortalSession()
        let profiles = try await resolveProfiles(for: appBundle, portalSession: portalSession)
        let team = resolveTeam(profiles: profiles, portalSession: portalSession)

        let signer = AppBundleSigner(team: team, keyStore: keyStore)
        do {
            // 不传 progress：用协议扩展提供的无进度重载，避免 `nil` 的上下文推断问题。
            try await signer.signApp(at: appURL, provisioningProfiles: profiles)
        } catch {
            logger.debug("签名失败：\(error.localizedDescription)", category: .signing)
            throw mapError(error)
        }
        logger.debug("签名完成：\(appBundle.bundleIdentifier)", category: .signing)
    }

    /// 对单个 Mach-O 文件签名（tweak `.dylib` / `.framework` 可执行文件）。
    ///
    /// 与 `signAppBundle` 共用同一份 Keychain 证书密钥；不需要描述文件，
    /// 团队只用于携带身份（底层签名器实际取自描述文件的团队标识，
    /// 此处无描述文件，故按 `resolveTeam` 的兜底顺序取）。
    public func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws {
        let keyStore = try await loadKeyStore(identifier: certificateIdentifier)

        if let notAfter = keyStore.certificate.notAfter, notAfter <= Date() {
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateExpired", certificateIdentifier))
        }

        let portalSession = await currentPortalSession()
        let team = resolveTeam(profiles: [], portalSession: portalSession)

        let signer = AppBundleSigner(team: team, keyStore: keyStore)
        do {
            try signer.signFiles(at: fileURLs)
        } catch {
            logger.debug("签名失败：\(error.localizedDescription)", category: .signing)
            throw mapError(error)
        }
        logger.debug("文件签名完成：\(fileURLs.count) 个文件", category: .signing)
    }

    /// 校验一个证书是否可用于签名（存在、未过期、未到生效期）。
    public func validateCertificate(certificateIdentifier: String) async throws -> Bool {
        let keyStore = try await loadKeyStore(identifier: certificateIdentifier)
        let now = Date()
        if let notBefore = keyStore.certificate.notBefore, now < notBefore {
            return false
        }
        if let notAfter = keyStore.certificate.notAfter, now >= notAfter {
            return false
        }
        return true
    }

    /// 从 .p12 数据解析证书信息（不保存，只解析）。
    ///
    /// 密码为 nil 时只尝试空密码（与旧行为一致）；密码错误时明确失败，
    /// 不静默回落到空密码。
    public func parseCertificate(p12Data: Data, password: String? = nil) async throws -> CertificateStatus {
        let extracted: (cert: Data, key: Data)
        do {
            extracted = try PKCS12Parser.extract(p12Data, password: password ?? "")
        } catch {
            logger.debug("解析 .p12 失败：\(error.localizedDescription)", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.p12ParseFailed"))
        }
        guard let parsed = CertificateParser.parseCertificate(extracted.cert) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.p12CertificateParseFailed"))
        }
        return makeStatus(
            serial: parsed.serial,
            notBefore: parsed.creationDate,
            notAfter: parsed.expiryDate,
            teamIdentifier: nil
        )
    }

    /// 从门户取回新描述文件（刷新注入用）。未登录明确失败，不回落
    /// 内置旧描述文件。
    public func fetchProvisioningProfiles(bundleIdentifiers: [String]) async throws -> [FetchedProvisioningProfile] {
        guard let portalSession = await currentPortalSession() else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.portalSignInRequired"))
        }
        var fetched: [FetchedProvisioningProfile] = []
        for bundleIdentifier in bundleIdentifiers {
            let appID = try await appID(
                for: bundleIdentifier, name: bundleIdentifier, portalSession: portalSession
            )
            do {
                let profile = try await portal.downloadProvisioningProfile(
                    for: appID,
                    isTeamProfile: true,
                    team: portalSession.team,
                    session: portalSession.session
                )
                fetched.append(FetchedProvisioningProfile(
                    bundleIdentifier: bundleIdentifier,
                    data: profile.data,
                    expirationDate: profile.expirationDate
                ))
            } catch {
                logger.debug("下载描述文件失败（\(bundleIdentifier)）：\(error.localizedDescription)", category: .signing)
                throw mapError(error)
            }
        }
        return fetched
    }

    // MARK: - 证书密钥

    /// 从 Keychain 取回 P12 与密码，建成 SideSign 的 KeyStore。
    private func loadKeyStore(identifier: String) async throws -> KeyStore {
        do {
            let p12Data = try await store.loadCertificate(identifier: identifier)
            let password = try await store.loadCertificatePassword(identifier: identifier)
            return try KeyStore(p12Data: p12Data, password: password)
        } catch let error as AppError {
            throw error
        } catch {
            logger.debug("加载证书密钥失败：\(error.localizedDescription)", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateLoadFailed", identifier))
        }
    }

    // MARK: - 描述文件

    /// 解析签名所需的描述文件：先用应用内置的，不足时走门户下载。
    private func resolveProfiles(for appBundle: AppBundle, portalSession: PortalSession?) async throws -> [ProvisioningProfile] {
        var profiles: [ProvisioningProfile] = []
        if let main = appBundle.provisioningProfile {
            profiles.append(main)
        }
        for ext in appBundle.appExtensions {
            if let profile = ext.provisioningProfile {
                profiles.append(profile)
            }
        }
        if !profiles.isEmpty {
            return profiles
        }

        guard let portalSession else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.missingProfileAndNotSignedIn"))
        }
        return try await downloadTeamProfiles(for: appBundle, portalSession: portalSession)
    }

    /// 从门户下载主应用与全部扩展的团队描述文件。
    ///
    /// 门户上没有对应 App ID 时会新建一个（新建 App ID 占用 7 天 10 个的额度，
    /// 门户额度不足时调用失败并如实抛出）。
    private func downloadTeamProfiles(for appBundle: AppBundle, portalSession: PortalSession) async throws -> [ProvisioningProfile] {
        var profiles: [ProvisioningProfile] = []
        for bundle in appBundle.allAppBundles {
            let appID = try await appID(for: bundle.bundleIdentifier, name: bundle.name, portalSession: portalSession)
            do {
                let profile = try await portal.downloadProvisioningProfile(
                    for: appID,
                    isTeamProfile: true,
                    team: portalSession.team,
                    session: portalSession.session
                )
                profiles.append(profile)
            } catch {
                logger.debug("下载描述文件失败（\(bundle.bundleIdentifier)）：\(error.localizedDescription)", category: .signing)
                throw mapError(error)
            }
        }
        return profiles
    }

    /// 取回门户上的 App ID，没有则新建。
    private func appID(for bundleIdentifier: String, name: String, portalSession: PortalSession) async throws -> SideSign.AppID {
        do {
            let existing = try await portal.fetchAppIDs(for: portalSession.team, session: portalSession.session)
            if let match = existing.first(where: { $0.bundleIdentifier == bundleIdentifier }) {
                return match
            }
            return try await portal.addAppID(
                withName: name,
                bundleIdentifier: bundleIdentifier,
                team: portalSession.team,
                session: portalSession.session
            )
        } catch {
            logger.debug("取回 App ID 失败（\(bundleIdentifier)）：\(error.localizedDescription)", category: .signing)
            throw mapError(error)
        }
    }

    // MARK: - 团队与会话

    /// 尽力取回门户会话；未登录或取回失败时返回 nil（由调用方决定是否必需）。
    private func currentPortalSession() async -> PortalSession? {
        guard let provider = portalSessionProvider else { return nil }
        do {
            return try await provider.currentPortalSession()
        } catch {
            logger.debug("取回门户会话失败：\(error.localizedDescription)", category: .signing)
            return nil
        }
    }

    /// 签名用的团队：门户团队优先，其次是描述文件的团队，最后是已存的团队 ID。
    ///
    /// 底层签名器实际只用团队标识改写钥匙串组前缀（且取自描述文件），
    /// 此处组装的 Team 主要用于携带团队身份；类型未知时填 `.unknown`。
    private func resolveTeam(profiles: [ProvisioningProfile], portalSession: PortalSession?) -> SideSign.Team {
        if let portalSession {
            return portalSession.team
        }
        if let profile = profiles.first {
            return SideSign.Team(identifier: profile.teamIdentifier, name: profile.teamName, type: .unknown)
        }
        if let teamIdentifier = configuration.lcCertificateTeamId, !teamIdentifier.isEmpty {
            return SideSign.Team(identifier: teamIdentifier, name: teamIdentifier, type: .unknown)
        }
        return SideSign.Team(identifier: "", name: "", type: .unknown)
    }

    // MARK: - 状态与错误映射

    /// 由证书有效期建成 `CertificateStatus`。
    private func makeStatus(serial: String, notBefore: Date?, notAfter: Date?, teamIdentifier: String?) -> CertificateStatus {
        let now = Date()
        let isValid: Bool
        let reason: String?
        if let notAfter, now >= notAfter {
            isValid = false
            reason = LocalizedText.string("cert.status.expired")
        } else if let notBefore, now < notBefore {
            isValid = false
            reason = LocalizedText.string("cert.status.notYetValid")
        } else {
            isValid = true
            reason = nil
        }
        let daysRemaining = notAfter.map { max(0, Calendar.current.dateComponents([.day], from: now, to: $0).day ?? 0) }
        return CertificateStatus(
            isValid: isValid,
            serialNumber: serial,
            teamIdentifier: teamIdentifier,
            expiryDate: notAfter,
            daysRemaining: daysRemaining,
            reason: reason
        )
    }

    /// 把 SideSign / 系统错误翻译为 `AppError`。
    ///
    /// 用户可见的原因只用经过整理的消息；原始错误（含服务端载荷）只进调试日志。
    private func mapError(_ error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        if let serverError = error as? ServerError {
            switch serverError {
            case .badServerResponse(let reason, _):
                return AppError.network(reason: LocalizedText.string("cert.error.portalResponseInvalid", reason))
            case .invalidResponseFormat:
                return AppError.network(reason: LocalizedText.string("cert.error.portalResponseUnparseable"))
            case .missingKey(let key, _):
                return AppError.network(reason: LocalizedText.string("cert.error.portalResponseMissingField", key))
            case .underlyingError(_, let message):
                return AppError.network(reason: message)
            }
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return AppError.signing(reason: description)
        }
        logger.debug("未分类的底层错误：\(error)", category: .signing)
        return AppError.signing(reason: LocalizedText.string("signing.error.failedRetry"))
    }
}

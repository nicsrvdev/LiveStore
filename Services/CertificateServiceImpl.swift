// CertificateServiceImpl.swift — LiveStore Phase 2
//
// 证书服务的实现：本地证书的查询 / 导入 / 导出 / 删除 / 设为活动，
// 以及经 DeveloperPortal 的生成与吊销。
//
// 存储规则（审计 S2）：证书字节与密码只在 Keychain（`CertificateStore`），
// UserDefaults 只存活动证书的标识字符串，绝不存任何秘密内容。
// 导出只写 `.p12` 文件，绝不写明文密码文件（审计 S10）。
// 生成 / 吊销需要已登录的 Apple 开发者账号会话；未登录时明确失败，
// 绝不静默成功、不伪造结果。

import Foundation
import SideSign

/// 证书服务的实现。
public final class CertificateServiceImpl: CertificateService, @unchecked Sendable {

    /// 活动证书标识的 UserDefaults 键（标准 suite；只存标识字符串）。
    private static let activeCertificateIdentifierKey = "activeCertificateIdentifier"

    private let store: any CertificateStore
    private let adapter: any SideSignServiceProvider
    private let configuration: Configuration
    private let portal: DeveloperPortal
    private let portalSessionProvider: (any PortalSessionProvider)?
    private let activeIdentifierDefaults: UserDefaults
    private let logger: UnifiedLogger

    /// 进行中的登录后证书同步（并发合并）：登录自动同步与
    /// 手动重新加载同时触发时只跑一份，避免重复向门户
    /// 申请新证烧名额。由 `syncLock` 保护。
    private let syncLock = NSLock()
    private var inFlightSync: (id: UUID, task: Task<CertificateSyncOutcome, Error>)?

    /// 当前活动证书标识（只存标识，不存秘密内容）。
    private var activeCertificateIdentifier: String? {
        get { activeIdentifierDefaults.string(forKey: Self.activeCertificateIdentifierKey) }
        set {
            if let newValue {
                activeIdentifierDefaults.set(newValue, forKey: Self.activeCertificateIdentifierKey)
            } else {
                activeIdentifierDefaults.removeObject(forKey: Self.activeCertificateIdentifierKey)
            }
        }
    }

    /// 创建一个证书服务。
    ///
    /// - Parameters:
    ///   - store: 证书存储（Keychain-only）。
    ///   - adapter: 底层签名 SPI，用于解析 P12。
    ///   - configuration: 类型化配置，用于读写团队 ID 等非敏感元数据。
    ///   - portal: DeveloperPortal 客户端，默认共享实例。
    ///   - portalSessionProvider: 门户会话提供方；为 nil 时生成 / 吊销
    ///     均以“未登录 Apple 开发者账号”失败。
    ///   - activeIdentifierDefaults: 存活动证书标识的 UserDefaults；
    ///     默认标准 suite（SS 侧设置的分工，见 `Configuration`）。
    ///   - logger: 统一日志。
    public init(
        store: any CertificateStore,
        adapter: any SideSignServiceProvider,
        configuration: Configuration = Configuration(),
        portal: DeveloperPortal = .shared,
        portalSessionProvider: (any PortalSessionProvider)? = nil,
        activeIdentifierDefaults: UserDefaults = .standard,
        logger: UnifiedLogger = .shared
    ) {
        self.store = store
        self.adapter = adapter
        self.configuration = configuration
        self.portal = portal
        self.portalSessionProvider = portalSessionProvider
        self.activeIdentifierDefaults = activeIdentifierDefaults
        self.logger = logger
    }

    // MARK: - 查询

    /// 列出全部本地证书。
    ///
    /// 个别证书解析失败时仍返回一条仅含标识的记录（不隐藏已存证书），
    /// 失败原因只进调试日志。
    public func listCertificates() async throws -> [CertificateRecord] {
        let identifiers = try await store.listCertificateIdentifiers()
        var activeIdentifier = activeCertificateIdentifier
        // 活动标识悬空自愈：证书已被删（或 Keychain 被清）但
        // 标识残留时清掉，否则各处「活动证书」判定与真实
        // 证书库不一致（计数有证、无活动、无从恢复）。
        if let staleActiveIdentifier = activeIdentifier, !identifiers.contains(staleActiveIdentifier) {
            logger.warning(
                "活动证书标识已悬空（证书不在库中），已清除：\(staleActiveIdentifier)",
                category: .signing
            )
            self.activeCertificateIdentifier = nil
            activeIdentifier = nil
        }
        var records: [CertificateRecord] = []
        for identifier in identifiers {
            if let keyStore = try? await storedKeyStore(identifier: identifier) {
                records.append(record(
                    for: keyStore.certificate,
                    identifier: identifier,
                    isActive: identifier == activeIdentifier
                ))
            } else {
                logger.debug("证书解析失败，仅返回标识：\(identifier)", category: .signing)
                records.append(CertificateRecord(id: identifier, isActive: identifier == activeIdentifier))
            }
        }
        return records
    }

    /// 列出可用于签名的证书（未过期、未吊销）。
    public func listSignableCertificates() async throws -> [CertificateRecord] {
        let now = Date()
        return try await listCertificates().filter { record in
            !record.isRevoked && (record.expiryDate == nil || record.expiryDate! > now)
        }
    }

    /// 查询一张证书的有效期状态。
    public func certificateStatus(certificateID: String) async throws -> CertificateStatus {
        let keyStore = try await storedKeyStore(identifier: certificateID)
        return status(for: keyStore.certificate, teamIdentifier: keyStore.certificate.organizationalUnit)
    }

    /// 查询最近一次过期的证书日期；无证书时为 nil。
    public func nextCertificateExpiry() async throws -> Date? {
        try await listCertificates().compactMap(\.expiryDate).min()
    }

    // MARK: - 生成 / 导入

    /// 生成一张新证书（向 Apple 申请开发证书）。
    ///
    /// 需要已登录的 Apple 开发者账号会话；新证书以序列号为 P12 密码
    /// 存入 Keychain，并设为活动证书。
    public func generateCertificate() async throws -> CertificateRecord {
        let portalSession = try await requirePortalSession()
        let keyStore: KeyStore
        do {
            keyStore = try await portal.addCertificate(
                machineName: "LiveStore",
                type: .development,
                to: portalSession.team,
                session: portalSession.session
            )
        } catch {
            logger.error(error, context: "生成证书失败", category: .signing)
            throw mapError(error)
        }

        let serial = keyStore.certificate.serialNumberHex
        let password = serial
        let p12Data: Data
        do {
            p12Data = try keyStore.exportP12(password: password)
        } catch {
            logger.error(error, context: "导出新证书失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("cert.error.exportAfterGenerateFailed"))
        }
        try await store.saveCertificate(p12Data: p12Data, password: password, identifier: serial)
        activeCertificateIdentifier = serial
        configuration.lcCertificateTeamId = portalSession.team.identifier
        logger.debug("已生成证书并设为活动：\(serial)", category: .signing)
        return record(for: keyStore.certificate, identifier: serial, isActive: true)
    }

    /// 登录后同步证书（语义见协议）：逻辑共用
    /// `CertificateSyncLogic`，此处只做并发合并——已有同步
    /// 在跑时直接等它的结果，不重复申请。
    public func syncCertificateFromPortal(
        expectedTeamIdentifier: String?
    ) async throws -> CertificateSyncOutcome {
        let (syncID, task): (UUID, Task<CertificateSyncOutcome, Error>) =
            syncLock.withLock {
                if let inFlightSync {
                    return (inFlightSync.id, inFlightSync.task)
                }
                let created = Task {
                    try await CertificateSyncLogic.sync(
                        service: self,
                        expectedTeamIdentifier: expectedTeamIdentifier
                    )
                }
                let id = UUID()
                inFlightSync = (id: id, task: created)
                return (id, created)
            }
        defer {
            syncLock.withLock {
                if inFlightSync?.id == syncID {
                    inFlightSync = nil
                }
            }
        }
        let outcome = try await task.value
        logger.info(
            "证书同步完成：\(outcome.record.id)（活动证书已就绪）。",
            category: .signing
        )
        return outcome
    }

    /// 导入一张证书（.p12 解析 / 保存 / 设为活动证书）。
    ///
    /// `password` 为 nil 时只尝试空密码；受密码保护的文件须传入正确密码。
    /// 导入后原样存入 Keychain，密码随证书一起存入 Keychain（无密码时记
    /// 空字符串），绝不写入 UserDefaults。
    ///
    /// 导入不保存描述文件、也不写团队 ID（P8-020 核对结论）：客人
    /// 签名用的描述文件是宿主包内的 `embedded.mobileprovision`，
    /// 签名时现读（宿主重签后自动跟随），导入时快照一份只会过期；
    /// 团队同样现读宿主描述文件，不拿宿主团队冒充证书团队写入
    /// 配置。导入后未登录即可签客人启动，侧载仍按原路径取门户
    /// 描述文件。
    public func importCertificate(from fileURL: URL, password: String? = nil) async throws -> CertificateRecord {
        let p12Data: Data
        do {
            p12Data = try Data(contentsOf: fileURL)
        } catch {
            throw AppError.signing(reason: LocalizedText.string("cert.error.readFileFailed", fileURL.lastPathComponent))
        }
        let effectivePassword = password ?? ""
        let parsed = try await adapter.parseCertificate(p12Data: p12Data, password: effectivePassword)
        guard let serial = parsed.serialNumber, !serial.isEmpty else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.readSerialFailed"))
        }
        // 存入 Keychain 的密码必须是该 P12 的真实密码，否则后续取回
        // 密钥时会解析失败；无密码导入时记空字符串（与旧行为一致）。
        try await store.saveCertificate(p12Data: p12Data, password: effectivePassword, identifier: serial)
        activeCertificateIdentifier = serial

        let keyStore = try? KeyStore(p12Data: p12Data, password: effectivePassword)
        let name = keyStore?.certificate.commonName ?? keyStore?.certificate.subjectSummary
        logger.debug("已导入证书并设为活动：\(serial)", category: .signing)
        return CertificateRecord(
            id: serial,
            name: name,
            // 团队取证书本体 OU，不拿已存团队 ID 冒充（P8-022）。
            teamIdentifier: keyStore?.certificate.organizationalUnit,
            expiryDate: parsed.expiryDate,
            isActive: true,
            isRevoked: false
        )
    }

    // MARK: - 导出 / 删除 / 设为活动

    /// 导出一张证书为 .p12 文件（写到临时目录）。
    ///
    /// 只写 `.p12` 文件本身，绝不写明文密码文件（审计 S10）。
    public func exportCertificate(certificateID: String) async throws -> URL {
        let p12Data = try await store.loadCertificate(identifier: certificateID)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(certificateID).p12")
        do {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try p12Data.write(to: outputURL, options: .atomic)
        } catch {
            logger.error(error, context: "导出证书失败", category: .signing)
            throw AppError.storage(reason: LocalizedText.string("cert.error.exportFailed"))
        }
        return outputURL
    }

    /// 删除一张本地证书；若是活动证书，活动状态随之清理：
    /// 库中还有可用证书时提升一张为活动（否则「有证但无
    /// 活动」会让签名静默不可用），没有才清除活动标识，
    /// 之后经登录同步 / 重新加载入口恢复。
    public func deleteCertificate(certificateID: String) async throws {
        try await store.deleteCertificate(identifier: certificateID)
        if activeCertificateIdentifier == certificateID {
            await promoteRemainingCertificateOrClearActive()
        }
    }

    /// 活动证书被删 / 吊销后的活动状态清理（见上）。
    private func promoteRemainingCertificateOrClearActive() async {
        activeCertificateIdentifier = nil
        let remaining = (try? await listSignableCertificates()) ?? []
        if let next = remaining.first {
            activeCertificateIdentifier = next.id
            logger.info(
                "活动证书已移除，已提升剩余证书为活动：\(next.id)。",
                category: .signing
            )
        } else {
            logger.info(
                "活动证书已移除，库中无可用证书，活动状态已清除。",
                category: .signing
            )
        }
    }

    /// 把一张证书设为活动证书（只持久化标识字符串）。
    public func setActiveCertificate(certificateID: String) async throws {
        let identifiers = try await store.listCertificateIdentifiers()
        guard identifiers.contains(certificateID) else {
            throw AppError.storage(reason: LocalizedText.string("cert.error.notFound", certificateID))
        }
        activeCertificateIdentifier = certificateID
    }

    // MARK: - 吊销

    /// 吊销一张证书（门户吊销 + 本地删除）。
    ///
    /// 需要已登录的 Apple 开发者账号会话；门户吊销成功后删除本地副本，
    /// 若是活动证书，同时清除活动标识。
    public func revokeCertificate(certificateID: String) async throws {
        let portalSession = try await requirePortalSession()
        let keyStore = try await storedKeyStore(identifier: certificateID)
        let revoked: Bool
        do {
            revoked = try await portal.revokeCertificate(
                keyStore.certificate,
                for: portalSession.team,
                session: portalSession.session
            )
        } catch {
            logger.error(error, context: "吊销证书失败", category: .signing)
            throw mapError(error)
        }
        guard revoked else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.revokeFailed"))
        }
        try await store.deleteCertificate(identifier: certificateID)
        if activeCertificateIdentifier == certificateID {
            await promoteRemainingCertificateOrClearActive()
        }
        logger.debug("证书已吊销并删除本地副本：\(certificateID)", category: .signing)
    }

    // MARK: - 私有辅助

    /// 取回已登录的门户会话；未登录时明确失败。
    private func requirePortalSession() async throws -> PortalSession {
        if let provider = portalSessionProvider,
           let session = try await provider.currentPortalSession() {
            return session
        }
        throw AppError.signing(reason: LocalizedText.string("cert.error.sessionRequired"))
    }

    /// 从 Keychain 取回 P12 与密码，建成 SideSign 的 KeyStore。
    private func storedKeyStore(identifier: String) async throws -> KeyStore {
        let p12Data = try await store.loadCertificate(identifier: identifier)
        let password = try await store.loadCertificatePassword(identifier: identifier)
        do {
            return try KeyStore(p12Data: p12Data, password: password)
        } catch {
            logger.error(error, context: "解析已存证书失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("cert.error.storedParseFailed"))
        }
    }

    /// 由 X509 证书建成展示用的记录（不携带证书字节）。
    /// 团队 ID 取证书本体 subject OU 的真实值，不回填已存的
    /// `lcCertificateTeamId`——诊断页的团队一致性判定以此为准
    /// （P8-022：已存值可能与证书实际团队不一致）。
    private func record(for certificate: X509Certificate, identifier: String, isActive: Bool) -> CertificateRecord {
        CertificateRecord(
            id: identifier,
            name: certificate.commonName ?? certificate.subjectSummary,
            teamIdentifier: certificate.organizationalUnit,
            expiryDate: certificate.notAfter,
            isActive: isActive,
            isRevoked: false
        )
    }

    /// 由 X509 证书建成有效期状态。
    private func status(for certificate: X509Certificate, teamIdentifier: String?) -> CertificateStatus {
        let now = Date()
        let isValid: Bool
        let reason: String?
        if let notAfter = certificate.notAfter, now >= notAfter {
            isValid = false
            reason = LocalizedText.string("cert.status.expired")
        } else if let notBefore = certificate.notBefore, now < notBefore {
            isValid = false
            reason = LocalizedText.string("cert.status.notYetValid")
        } else {
            isValid = true
            reason = nil
        }
        let daysRemaining = certificate.notAfter.map { max(0, Calendar.current.dateComponents([.day], from: now, to: $0).day ?? 0) }
        return CertificateStatus(
            isValid: isValid,
            serialNumber: certificate.serialNumberHex,
            teamIdentifier: teamIdentifier,
            expiryDate: certificate.notAfter,
            daysRemaining: daysRemaining,
            reason: reason
        )
    }

    /// 把 SideSign / 门户错误翻译为 `AppError`。
    ///
    /// 用户可见的原因只用经过整理的消息；原始错误（含服务端载荷）只进调试日志。
    private func mapError(_ error: Error) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        if let portalError = error as? DeveloperPortalError,
           case .tooManyCertificates(let cause) = portalError
        {
            // 达上限如实报错并说明出路：门户已有证书的私钥
            // 不在本机、无法直接加载，只能吊销一张不再使用
            // 的证书后重新申请；绝不自动吊销他人的证书。
            let composed = LocalizedText.string(
                "cert.error.tooManyCertificates", cause
            )
            return AppError.signing(reason: composed == "cert.error.tooManyCertificates"
                ? "Apple certificate limit reached. Existing portal certificates cannot be loaded here because their private keys are not on this device. Revoke an unused certificate, then try again.\nApple: \(cause)"
                : composed)
        }
        if let serverError = error as? ServerError {
            // 与适配器共享映射：session expired 先提示重试
            // （P8-024），不直接断言真过期。
            return DeveloperPortalErrorMapping.appError(for: serverError)
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return AppError.signing(reason: description)
        }
        logger.debug("未分类的底层错误：\(error)", category: .signing)
        return AppError.signing(reason: LocalizedText.string("common.error.operationFailed"))
    }
}

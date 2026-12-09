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

/// DeveloperPortal `ServerError` → `AppError` 的共享映射
/// （适配器与证书服务共用，避免两份 switch 漂移）。
///
/// session expired 区分（P8-024）：Apple 的
/// "Your session has expired. Please log in." 既可能是令牌真
/// 失效，也可能是 Anisette 头（one-time password）瞬时失效被
/// 包装成的误报（旧 fork 教训）。文案先提示重试一次、仍失败
/// 再重新登录，并附 Apple 原文，不直接断言真过期误导重登。
public enum DeveloperPortalErrorMapping {

    /// Apple 原文是否为 session expired 类拒绝。
    public static func isSessionExpiredMessage(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("session") && lowered.contains("expired")
    }

    /// session expired 的用户文案：重试优先，Apple 原文附注。
    public static func sessionExpiredAppError(appleMessage: String) -> AppError {
        let main = LocalizedText.string("account.error.sessionExpiredRetry")
        // 新键补进 xcstrings 前 LocalizedText 回退为 key 本身，
        // 此时用英文源文案兜底（与 withAppleDetail 同惯例），
        // 保证重试提示不丢；补键后走本地化模板。
        let resolvedMain = main == "account.error.sessionExpiredRetry"
            ? "Apple reported that the session has expired, which can also be a transient Anisette failure. Please try again once; if it still fails, sign in to your Apple ID again."
            : main
        let detail = appleMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty, detail != resolvedMain else {
            return .network(reason: resolvedMain)
        }
        let composed = LocalizedText.string(
            "account.error.appleDetail", resolvedMain, detail
        )
        return .network(reason: composed == "account.error.appleDetail"
            ? "\(resolvedMain)\nApple: \(detail)"
            : composed)
    }

    /// `ServerError` 全量映射；underlying 的 session expired
    /// 走重试优先文案，其余保持原有透传语义。
    public static func appError(for serverError: ServerError) -> AppError {
        switch serverError {
        case .badServerResponse(let reason, _):
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseInvalid", reason))
        case .invalidResponseFormat:
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseUnparseable"))
        case .missingKey(let key, _):
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseMissingField", key))
        case .underlyingError(_, let message):
            if isSessionExpiredMessage(message) {
                return sessionExpiredAppError(appleMessage: message)
            }
            return AppError.network(reason: message)
        }
    }
}

/// 客人签名诊断：签名校验（`F_CHECK_LV`）失败时定位真实原因所需
/// 的身份信息。只含团队 / 标识等非敏感元数据，不含证书字节。
public struct GuestSigningDiagnostics: Sendable, Equatable {
    /// 活动证书的团队（证书本体 subject OU）；证书无 OU 时为 nil。
    public let certificateTeamIdentifier: String?
    /// 活动证书的签发者 CN（能从证书本体解析时）；否则为 nil。
    public let certificateIssuerCommonName: String?
    /// 活动证书的 subject CN（designated requirement 里
    /// leaf[subject.CN] 的比对值）；解析不到时为 nil。
    public let certificateCommonName: String?
    /// 宿主描述文件的团队（宿主进程的团队，LV 的比对基准）。
    public let hostProfileTeamIdentifier: String
    /// 宿主描述文件的 application-identifier。
    public let hostProfileApplicationIdentifier: String?
    /// 宿主进程的 bundle ID（客人每个 Mach-O 的签名 identifier，
    /// 原值含重签后缀）；取不到时为 nil。
    public let hostBundleIdentifier: String?
    /// 客人包的 bundle ID（Info.plist 值，不是签名 identifier）。
    public let guestBundleIdentifier: String
    /// 客人主可执行 entitlements 的 application-identifier。
    /// 裸签不带 entitlements，正常为 nil（无）。
    public let guestApplicationIdentifier: String?
    /// 证书团队与宿主团队是否一致；不一致时 LV 必然失败，
    /// 签名会直接以团队不一致报错，不会签出不可加载的客人。
    public let teamsMatch: Bool
    /// 客人主可执行现有签名的结构自检（未签名 / 不可解析时 nil）。
    public let signatureStructure: GuestSignatureStructure?

    public init(
        certificateTeamIdentifier: String?,
        certificateIssuerCommonName: String? = nil,
        certificateCommonName: String? = nil,
        hostProfileTeamIdentifier: String,
        hostProfileApplicationIdentifier: String?,
        hostBundleIdentifier: String? = nil,
        guestBundleIdentifier: String,
        guestApplicationIdentifier: String?,
        teamsMatch: Bool,
        signatureStructure: GuestSignatureStructure? = nil
    ) {
        self.certificateTeamIdentifier = certificateTeamIdentifier
        self.certificateIssuerCommonName = certificateIssuerCommonName
        self.certificateCommonName = certificateCommonName
        self.hostProfileTeamIdentifier = hostProfileTeamIdentifier
        self.hostProfileApplicationIdentifier = hostProfileApplicationIdentifier
        self.hostBundleIdentifier = hostBundleIdentifier
        self.guestBundleIdentifier = guestBundleIdentifier
        self.guestApplicationIdentifier = guestApplicationIdentifier
        self.teamsMatch = teamsMatch
        self.signatureStructure = signatureStructure
    }
}

/// 客人签名 blob / 结构自检的转发入口（实现在 SideSign 的
/// `GuestSignatureBlobs` / `GuestMachOSigner` /
/// `GuestSignatureInspector`；本层转发使诊断与单测不必直链
/// SideSign 静态库）。
public enum GuestSignatureSupport {
    /// 指定要求（designated requirement）superblob，条目类型 3，
    /// ZSign 形态：identifier + anchor apple generic +
    /// leaf[subject.CN] = 证书 CN（matchEqual）+
    /// 中间证书扩展存在条款。
    public static func designatedRequirementsBlob(
        identifier: String,
        subjectCommonName: String
    ) -> Data {
        GuestSignatureBlobs.designatedRequirements(
            identifier: identifier, subjectCommonName: subjectCommonName
        )
    }

    /// CMS SignerInfo 签名算法 OID 归一化
    /// （sha256WithRSAEncryption → rsaEncryption，与
    /// ZSign/OpenSSL、codesign 一致）。
    public static func normalizingCMSSignatureAlgorithm(_ cmsBlob: Data) -> Data {
        GuestSignatureBlobs.normalizingCMSSignatureAlgorithm(cmsBlob)
    }

    /// 裸签一个 Mach-O（identifier 为宿主 bundle ID、无
    /// entitlements）；CMS 由调用方闭包提供，单测可用固定 blob
    /// 断言产出的签名结构。
    public static func signGuestMachO(
        binaryData: Data,
        hostBundleIdentifier: String,
        teamIdentifier: String,
        subjectCommonName: String? = nil,
        cmsSign: (Data) throws -> Data
    ) throws -> Data {
        try GuestMachOSigner.sign(
            binaryData: binaryData,
            identifier: hostBundleIdentifier,
            teamIdentifier: teamIdentifier,
            subjectCommonName: subjectCommonName,
            cmsSign: cmsSign
        )
    }

    /// 解析一个 Mach-O 现有签名的结构自检信息。
    public static func inspectSignature(binaryData: Data) -> GuestSignatureStructure? {
        GuestSignatureInspector.inspect(binaryData: binaryData)
    }

    /// 证书本体（DER）的签发者 CN。
    public static func issuerCommonName(certificateDER: Data) -> String? {
        GuestSignatureInspector.issuerCommonName(certificateDER: certificateDER)
    }

    /// 证书本体（DER）的 subject CN / OU（tag 感知解码，
    /// 与客人签名写入 requirements / CodeDirectory 的取值
    /// 同源）。
    public static func subjectCommonName(certificateDER: Data) -> String? {
        GuestSignatureInspector.subjectCommonName(certificateDER: certificateDER)
    }

    public static func subjectOrganizationalUnit(
        certificateDER: Data
    ) -> String? {
        GuestSignatureInspector.subjectOrganizationalUnit(
            certificateDER: certificateDER
        )
    }
}

/// 底层签名 SPI 的 SideSign 实现。
public final class SideSignAdapterImpl: SideSignServiceProvider, Sendable {

    private let store: any CertificateStore
    private let configuration: Configuration
    private let portal: DeveloperPortal
    private let portalSessionProvider: (any PortalSessionProvider)?
    private let logger: UnifiedLogger
    /// 宿主 App 自身 `embedded.mobileprovision` 的位置（客人签名用）。
    /// 生产读主 bundle；测试注入临时文件。每次签名现读、不缓存：
    /// 宿主被重签后包内描述文件随之更新，快照只会过期。
    private let hostProvisioningProfileURLProvider: @Sendable () -> URL?
    /// 宿主进程 bundle ID 的来源（客人裸签的签名 identifier）。
    /// 生产读 `Bundle.main.bundleIdentifier` 原值（含重签后缀，
    /// 不剥离）；测试注入固定值。
    private let hostBundleIdentifierProvider: @Sendable () -> String?
    /// 测试注入：客人包的实际签名步（生产为 nil，走证书加载 +
    /// `AppBundleSigner`）。替身只替换 Mach-O 签名本身，证书存在性
    /// 与宿主描述文件解析仍走生产路径。
    private let guestBundleSignerOverride: (@Sendable (URL, String, String, ProvisioningProfile) async throws -> Void)?

    /// 创建一个适配器。
    ///
    /// - Parameters:
    ///   - store: 证书存储（Keychain-only），用于按标识取回 P12 与密码。
    ///   - configuration: 类型化配置，用于读取已存的团队 ID 等非敏感元数据。
    ///   - portal: DeveloperPortal 客户端，默认共享实例。
    ///   - portalSessionProvider: 门户会话提供方；为 nil 时凡需门户的操作
    ///     均以“未登录”失败，绝不静默成功。客人签名不经门户，不受影响。
    ///   - logger: 统一日志。
    public convenience init(
        store: any CertificateStore,
        configuration: Configuration = Configuration(),
        portal: DeveloperPortal = .shared,
        portalSessionProvider: (any PortalSessionProvider)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.init(
            store: store,
            configuration: configuration,
            portal: portal,
            portalSessionProvider: portalSessionProvider,
            logger: logger,
            hostProvisioningProfileURLProvider: {
                Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            },
            hostBundleIdentifierProvider: {
                Bundle.main.bundleIdentifier
            },
            guestBundleSignerOverride: nil
        )
    }

    /// 测试专用初始化：宿主描述文件位置与客人签名步均可注入替身。
    init(
        store: any CertificateStore,
        configuration: Configuration = Configuration(),
        portal: DeveloperPortal = .shared,
        portalSessionProvider: (any PortalSessionProvider)? = nil,
        logger: UnifiedLogger = .shared,
        hostProvisioningProfileURLProvider: @escaping @Sendable () -> URL?,
        hostBundleIdentifierProvider: @escaping @Sendable () -> String? = {
            Bundle.main.bundleIdentifier
        },
        guestBundleSignerOverride: (@Sendable (URL, String, String, ProvisioningProfile) async throws -> Void)?
    ) {
        self.store = store
        self.configuration = configuration
        self.portal = portal
        self.portalSessionProvider = portalSessionProvider
        self.logger = logger
        self.hostProvisioningProfileURLProvider = hostProvisioningProfileURLProvider
        self.hostBundleIdentifierProvider = hostBundleIdentifierProvider
        self.guestBundleSignerOverride = guestBundleSignerOverride
    }

    // MARK: - SideSignServiceProvider

    /// 对一个侧载 .app 包签名（装到设备的那种）。
    ///
    /// 证书密钥来自 Keychain 存储；描述文件优先用应用内置的
    /// `embedded.mobileprovision`，缺失时尝试从门户下载团队描述文件，
    /// 未登录且无内置描述文件时明确失败。容器内客人走
    /// `signGuestAppBundle`，不要走这里（P8-020：客人曾误走此路径，
    /// 未登录导入证书也签不了）。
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

        let outcome = await portalSessionOutcome()
        let portalSession = outcome.session
        let profiles = try await resolveProfiles(
            for: appBundle, portalSession: portalSession, portalError: outcome.error
        )
        let team = resolveTeam(profiles: profiles, portalSession: portalSession)

        let signer = AppBundleSigner(team: team, keyStore: keyStore)
        do {
            // 不传 progress：用协议扩展提供的无进度重载，避免 `nil` 的上下文推断问题。
            try await signer.signApp(at: appURL, provisioningProfiles: profiles)
        } catch {
            logger.error(error, context: "签名失败", category: .signing)
            throw mapError(error)
        }
        logger.debug("签名完成：\(appBundle.bundleIdentifier)", category: .signing)
    }

    /// 对容器内客人 .app 包就地签名（启动 / 客人刷新）。
    ///
    /// 客人运行在宿主进程内，只需要与宿主同一团队的证书签名：
    /// 活动证书 + 宿主自身 bundle ID + 宿主描述文件的团队即可，
    /// 不下载描述文件、不要求登录（base
    /// `LCUtils.signAppBundleWithZSign:` 只传证书与宿主 Bundle ID
    /// 给 ZSign，描述文件数据传 nil）。
    ///
    /// 签名走客人专用入口 `signGuestApp`，不走侧载的 `signApp`
    /// （P8-022）：客人主程序已被 patch 成 `MH_DYLIB`，按 ZSign
    /// 已验证的裸签语义签——每个 Mach-O 的 identifier 都是宿主
    /// bundle ID 原值（含重签后缀）、无 entitlements、不写宿主
    /// 描述文件进客人包、不封存资源目录、execSegFlags 为 0，
    /// 团队为证书 OU 并先与宿主团队核对。带 app entitlements
    /// 却无描述文件背书的客人会被 AMFI 以 EPERM 拒绝
    /// （1.0 (14) 现场），故不得回退到 entitled 形态。
    ///
    /// 失败顺序如实区分：无证书先报无证书，宿主描述文件缺失 /
    /// 不可解析 / 已过期各报各的，绝不回落门户下载。
    public func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws {
        // 证书存在性先行：无证书是最根本的失败，不被描述文件问题掩盖。
        // 只确认 Keychain 里有这张证书，字节不离开本层（D-10）。
        do {
            _ = try await store.loadCertificate(identifier: certificateIdentifier)
        } catch {
            logger.error(error, context: "客人签名加载证书失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateLoadFailed", certificateIdentifier))
        }

        guard let appBundle = AppBundle(fileURL: appURL) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.appBundleParseFailed", appURL.lastPathComponent))
        }

        let hostProfile = try resolveHostProvisioningProfile()
        guard let hostBundleIdentifier = hostBundleIdentifierProvider(),
              !hostBundleIdentifier.isEmpty
        else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.hostBundleIdentifierMissing"))
        }

        if let guestBundleSignerOverride {
            do {
                try await guestBundleSignerOverride(
                    appURL, certificateIdentifier, hostBundleIdentifier, hostProfile
                )
            } catch {
                logger.error(error, context: "客人签名失败", category: .signing)
                throw error
            }
            recordGuestSignatureStructure(
                appBundle: appBundle, issuerCommonName: nil,
                certificateCommonName: nil
            )
            logger.debug("客人签名完成（注入签名步）：\(appBundle.bundleIdentifier)", category: .signing)
            return
        }

        let keyStore = try await loadKeyStore(identifier: certificateIdentifier)
        if let notAfter = keyStore.certificate.notAfter, notAfter <= Date() {
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateExpired", certificateIdentifier))
        }

        // 团队取自宿主描述文件，不依赖已存团队 ID：只导入证书、
        // 从未登录的用户没有已存团队 ID（导入不写该值），旧链路
        // 在这里只能拿到空团队。
        let team = SideSign.Team(
            identifier: hostProfile.teamIdentifier,
            name: hostProfile.teamName,
            type: .unknown
        )
        let signer = AppBundleSigner(team: team, keyStore: keyStore)
        do {
            try signer.signGuestApp(
                at: appURL,
                hostBundleIdentifier: hostBundleIdentifier,
                hostProfile: hostProfile
            )
        } catch let error as GuestSigningError {
            logger.error(error, context: "客人签名失败", category: .signing)
            throw mapGuestSigningError(error)
        } catch {
            logger.error(error, context: "客人签名失败", category: .signing)
            throw mapError(error)
        }
        recordGuestSignatureStructure(
            appBundle: appBundle,
            issuerCommonName: keyStore.certificate.data.flatMap {
                GuestSignatureInspector.issuerCommonName(certificateDER: $0)
            },
            certificateCommonName: keyStore.certificate.data.flatMap {
                GuestSignatureInspector.subjectCommonName(certificateDER: $0)
            } ?? keyStore.certificate.commonName
        )
        logger.debug("客人签名完成：\(appBundle.bundleIdentifier)", category: .signing)
    }

    /// 客人签名诊断信息（供诊断页展示）：证书本体 OU 团队与
    /// 签发者 CN、宿主描述文件团队 / application-identifier、
    /// 宿主 bundle ID、客人主可执行现有签名的结构自检，以及
    /// 团队是否一致。不签名、不改动客人包；证书字节不离开本层。
    public func guestSigningDiagnostics(
        appURL: URL,
        certificateIdentifier: String
    ) async throws -> GuestSigningDiagnostics {
        guard let appBundle = AppBundle(fileURL: appURL) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.appBundleParseFailed", appURL.lastPathComponent))
        }
        let hostProfile = try resolveHostProvisioningProfile()
        let keyStore = try await loadKeyStore(identifier: certificateIdentifier)
        let certificateTeam = keyStore.certificate.organizationalUnit
        let structure = guestSignatureStructure(appBundle: appBundle)
        return GuestSigningDiagnostics(
            certificateTeamIdentifier: certificateTeam,
            certificateIssuerCommonName: keyStore.certificate.data.flatMap {
                GuestSignatureInspector.issuerCommonName(certificateDER: $0)
            },
            certificateCommonName: keyStore.certificate.data.flatMap {
                GuestSignatureInspector.subjectCommonName(certificateDER: $0)
            } ?? keyStore.certificate.commonName,
            hostProfileTeamIdentifier: hostProfile.teamIdentifier,
            hostProfileApplicationIdentifier:
                hostProfile.entitlements["application-identifier"] as? String,
            hostBundleIdentifier: hostBundleIdentifierProvider(),
            guestBundleIdentifier: appBundle.bundleIdentifier,
            guestApplicationIdentifier: structure?.entitlementsApplicationIdentifier,
            teamsMatch: certificateTeam == hostProfile.teamIdentifier,
            signatureStructure: structure
        )
    }

    /// 客人主可执行现有签名的结构自检（只读解析，不校验）。
    private func guestSignatureStructure(appBundle: AppBundle) -> GuestSignatureStructure? {
        guard let executableURL = appBundle.executableURL,
              let data = try? Data(contentsOf: executableURL.resolvingSymlinksInPath())
        else { return nil }
        return GuestSignatureInspector.inspect(binaryData: data)
    }

    /// 签名后把主可执行的结构自检写入日志并持久化到标准
    /// UserDefaults，供免 JIT 诊断页展示（与最近校验记录同一
    /// 通道）。只含标识 / 槽位等非敏感元数据。
    ///
    /// 级别用 warning：这是定位客人 EPERM 的关键诊断，必须
    /// 在默认最低级别（info）下可见且落盘——此前 info 条目
    /// 因 os_log 不持久化 info 而在错误日志页缺失（最低级别
    /// 选到调试也看不到，P8-022 真机现场）。
    private func recordGuestSignatureStructure(
        appBundle: AppBundle,
        issuerCommonName: String?,
        certificateCommonName: String?
    ) {
        guard let structure = guestSignatureStructure(appBundle: appBundle) else {
            logger.warning(
                "客人签名结构自检：主可执行无可解析签名（\(appBundle.bundleIdentifier)）",
                category: .signing
            )
            return
        }
        let types = structure.superBlobTypes
            .map { String(format: "0x%X", $0) }.joined(separator: ",")
        let slots = structure.specialSlots.map(String.init).joined(separator: ",")
        // CMS 证书链（叶 → 中间 → 根）：数量与每张的
        // subject/issuer CN+OU，定位链缺失 / 签发者异常；
        // WWDR 各代 CN 相同，靠 OU 区分（G3 的 OU 为 G3）。
        let cmsChain = structure.cmsCertificates.map { cert in
            let subject = cert.subjectCommonName ?? "unknown"
            let subjectOU = cert.subjectOrganizationalUnit
                .map { "(OU=\($0))" } ?? ""
            let issuer = cert.issuerCommonName ?? "unknown"
            let issuerOU = cert.issuerOrganizationalUnit
                .map { "(OU=\($0))" } ?? ""
            return "\(subject)\(subjectOU)<=\(issuer)\(issuerOU)"
        }.joined(separator: ";")
        // 证书 CN 优先调用方传入的活动证书本体值，缺失时
        // 退回 CMS 叶证书 subject CN（两者应一致，不一致
        // 本身即是线索，故日志里与 requirements 并列）。
        let certCN = certificateCommonName
            ?? structure.cmsCertificates.first?.subjectCommonName
        logger.warning(
            "客人签名结构自检：guest=\(appBundle.bundleIdentifier) "
                + "identifier=\(structure.identifier ?? "无") "
                + "team=\(structure.teamIdentifier ?? "无") "
                + "entitlementsAppId=\(structure.entitlementsApplicationIdentifier ?? "无") "
                + "flags=\(String(format: "0x%08X", structure.flags)) "
                + "execSegFlags=\(structure.execSegFlags) "
                + "specialSlots=[\(slots)] superBlobTypes=[\(types)] "
                + "cms=\(structure.hasCMS ? "有" : "无") "
                + "cdVersion=\(String(format: "0x%X", structure.codeDirectoryVersion)) "
                + "hashType=\(structure.hashType) "
                + "pageSizeShift=\(structure.pageSizeShift) "
                + "cmsCertCount=\(structure.cmsCertificates.count) "
                + "cmsChain=[\(cmsChain)] "
                + "certCN=\(certCN ?? "未知") "
                + "issuerCN=\(issuerCommonName ?? "未知") "
                + "requirements=\(structure.requirementsText ?? "无")",
            category: .signing
        )
        UserDefaults.standard.set(
            [
                "date": Date(),
                "guestBundleID": appBundle.bundleIdentifier,
                "identifier": structure.identifier ?? "",
                "team": structure.teamIdentifier ?? "",
                "entitlementsApplicationIdentifier":
                    structure.entitlementsApplicationIdentifier ?? "",
                "flags": String(format: "0x%08X", structure.flags),
                "execSegFlags": "\(structure.execSegFlags)",
                "specialSlots": slots,
                "superBlobTypes": types,
                "hasCMS": structure.hasCMS,
                "codeDirectoryVersion": String(
                    format: "0x%X", structure.codeDirectoryVersion
                ),
                "hashType": Int(structure.hashType),
                "pageSizeShift": Int(structure.pageSizeShift),
                "cmsCertificateCount": structure.cmsCertificates.count,
                "cmsChain": cmsChain,
                "certificateCommonName": certCN ?? "",
                "issuerCommonName": issuerCommonName ?? "",
                "requirementsText": structure.requirementsText ?? "",
            ] as [String: Any],
            forKey: "LiveStoreLastGuestSignatureStructure"
        )
    }

    /// 客人签名专有失败的本地化映射：团队不一致等真实原因
    /// 直接呈现，不再笼统报“证书无效”。
    private func mapGuestSigningError(_ error: GuestSigningError) -> AppError {
        switch error {
        case .certificateTeamMissing:
            return AppError.signing(
                reason: LocalizedText.string("signing.error.guestCertificateTeamMissing")
            )
        case .teamMismatch(let certificateTeam, let profileTeam):
            return AppError.signing(
                reason: LocalizedText.string(
                    "signing.error.guestTeamMismatch", certificateTeam, profileTeam
                )
            )
        case .hostBundleIdentifierMissing:
            return AppError.signing(
                reason: LocalizedText.string("signing.error.hostBundleIdentifierMissing")
            )
        case .invalidGuestBundle(let cause):
            logger.debug("客人包无效：\(cause)", category: .signing)
            return AppError.signing(
                reason: LocalizedText.string("signing.error.guestBundleInvalid")
            )
        }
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

        // 文件签名门户可选：瞬时失败忽略，团队走兜底顺序。
        let portalSession = await portalSessionOutcome().session
        let team = resolveTeam(profiles: [], portalSession: portalSession)

        let signer = AppBundleSigner(team: team, keyStore: keyStore)
        do {
            try signer.signFiles(at: fileURLs)
        } catch {
            logger.error(error, context: "文件签名失败", category: .signing)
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
            logger.error(error, context: "解析 .p12 失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.p12ParseFailed"))
        }
        guard let parsed = CertificateParser.parseCertificate(extracted.cert) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.p12CertificateParseFailed"))
        }
        return makeStatus(
            serial: parsed.serial,
            notBefore: parsed.creationDate,
            notAfter: parsed.expiryDate,
            // 团队取证书本体 OU（P8-022），不留空让上层拿已存值冒充。
            teamIdentifier: CertificateParser.extractX509(extracted.cert)?.organizationalUnit
        )
    }

    /// 从门户取回新描述文件（刷新注入用）。未登录明确失败，不回落
    /// 内置旧描述文件。
    public func fetchProvisioningProfiles(bundleIdentifiers: [String]) async throws -> [FetchedProvisioningProfile] {
        let outcome = await portalSessionOutcome()
        // 瞬时失败（现拉 Anisette 头失败等）原样抛出提示重试，
        // 不冒充未登录（P8-024）。
        if let portalError = outcome.error {
            throw portalError
        }
        guard let portalSession = outcome.session else {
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
            logger.error(error, context: "加载证书密钥失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.certificateLoadFailed", identifier))
        }
    }

    // MARK: - 描述文件

    /// 宿主 App 自身的内置描述文件（客人签名用），每次现读。
    ///
    /// 真机重签后的包里必有此文件；模拟器 / 未签名包里没有——
    /// 那是构建形态问题，不是登录问题，文案如实区分，不提示去
    /// 登录或下载。文件在但解析不了、或已过期，同样各报各的。
    private func resolveHostProvisioningProfile() throws -> ProvisioningProfile {
        guard let url = hostProvisioningProfileURLProvider(),
              FileManager.default.fileExists(atPath: url.path)
        else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.hostProfileMissing"))
        }
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile(fileURL: url)
        } catch {
            logger.debug("宿主描述文件解析失败：\(error.localizedDescription)", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.hostProfileUnreadable"))
        }
        guard profile.expirationDate > Date() else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.hostProfileExpired"))
        }
        return profile
    }

    /// 解析侧载签名所需的描述文件：先用应用内置的，不足时走门户下载。
    /// 无内置描述文件且取会话瞬时失败时抛真实错误（重试），
    /// 只有真未登录才报 missingProfileAndNotSignedIn（P8-024）。
    private func resolveProfiles(
        for appBundle: AppBundle,
        portalSession: PortalSession?,
        portalError: AppError?
    ) async throws -> [ProvisioningProfile] {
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

        if let portalError {
            throw portalError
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

    /// 取回门户会话的结果：会话与失败原因分开上报（P8-024）。
    ///
    /// 未登录 / 会话真过期是 `(nil, nil)`；现拉 Anisette 头等
    /// 瞬时失败是 `(nil, error)`。此前一律吞成 nil，需要门户的
    /// 调用方只能报「未登录」，把瞬时失败误导成重新登录。
    /// 门户可选的调用方（有内置描述文件 / 文件签名）可忽略
    /// error 继续；必需的调用方必须把 error 原样抛出。
    private func portalSessionOutcome() async -> (session: PortalSession?, error: AppError?) {
        guard let provider = portalSessionProvider else { return (nil, nil) }
        do {
            return (try await provider.currentPortalSession(), nil)
        } catch let error as AppError {
            logger.debug("取回门户会话失败：\(error.message)", category: .signing)
            return (nil, error)
        } catch {
            logger.debug("取回门户会话失败：\(error.localizedDescription)", category: .signing)
            return (nil, AppError.network(reason: error.localizedDescription))
        }
    }

    /// 签名用的团队：门户团队优先，其次是描述文件的团队，再次是
    /// 已存的团队 ID，最后是宿主描述文件的团队。
    ///
    /// 底层签名器实际只用团队标识改写钥匙串组前缀（且取自描述文件），
    /// 此处组装的 Team 主要用于携带团队身份；类型未知时填 `.unknown`。
    /// 宿主兜底是给只导入证书、从未登录的用户（无门户团队、无已存
    /// 团队 ID）：读不到宿主描述文件时不报错、退回空团队——文件
    /// 签名（`signFiles`）本就不需要描述文件，不能因它缺失而失败。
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
        if let hostProfile = try? resolveHostProvisioningProfile() {
            return SideSign.Team(
                identifier: hostProfile.teamIdentifier,
                name: hostProfile.teamName,
                type: .unknown
            )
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
            return DeveloperPortalErrorMapping.appError(for: serverError)
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return AppError.signing(reason: description)
        }
        logger.debug("未分类的底层错误：\(error)", category: .signing)
        return AppError.signing(reason: LocalizedText.string("signing.error.failedRetry"))
    }
}

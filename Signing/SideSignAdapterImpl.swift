// SideSignAdapterImpl.swift — LiveStore Phase 2
//
// 底层签名 SPI 的实现：把 `SideSignServiceProvider` 的调用翻译为 SideSign
//（`AppBundleSigner` / `PKCS12Parser` / `CertificateParser`）的操作。
// 本文件只做翻译与错误映射，不含业务决策；证书的来源与去向由调用方决定。
// 错误约定：全部失败都以 Core 的 `AppError` 抛出；底层错误原文
// （类型 / domain / code / 描述，截断，不含请求头 / 令牌 / 响应
// 载荷）同时进日志与刷新记录——只给整理文案会把蜂窝失败吞成
// 无信息整句、无法判别（见 SigningErrorMapping）。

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

    /// 原始错误是否为 Apple 的 session expired 类拒绝（映射前
    /// 判定；映射后文案已本地化，不能靠文案反推）。
    public static func isSessionExpired(_ error: Error) -> Bool {
        guard let serverError = error as? ServerError,
              case .underlyingError(_, let message) = serverError else {
            return false
        }
        return isSessionExpiredMessage(message)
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
        return withAppleDetail(resolvedMain, appleMessage: appleMessage)
    }

    /// 已用现拉 Anisette 头自动重试一次仍被报 session expired
    /// 的文案：中性表述——2026-12-10 真机证据（Wi-Fi 前一
    /// 分钟成功、蜂窝重试仍拒）证明会话可活着而 Apple 仍拒，
    /// 不断言真过期、不催重新登录，引导看日志后重试。
    public static func sessionExpiredAfterFreshRetryAppError(
        appleMessage: String
    ) -> AppError {
        let key = "account.error.sessionExpiredAfterRetry"
        let main = LocalizedText.string(key)
        let resolvedMain = main == key
            ? "Apple still rejected the request after an automatic retry with fresh Anisette data. This is often a network egress or Anisette header issue rather than a truly expired sign-in; check the log and try again."
            : main
        return withAppleDetail(resolvedMain, appleMessage: appleMessage)
    }

    private static func withAppleDetail(
        _ main: String, appleMessage: String
    ) -> AppError {
        let detail = appleMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty, detail != main else {
            return .network(reason: main)
        }
        let composed = LocalizedText.string(
            "account.error.appleDetail", main, detail
        )
        return .network(reason: composed == "account.error.appleDetail"
            ? "\(main)\nApple: \(detail)"
            : composed)
    }

    /// `ServerError` 全量映射；underlying 的 session expired
    /// 走重试优先文案，其余保持原有透传语义。已现拉头重试过
    /// 一次仍失败时传 `afterFreshRetry: true`，走真过期文案。
    public static func appError(
        for serverError: ServerError,
        afterFreshRetry: Bool = false
    ) -> AppError {
        switch serverError {
        case .badServerResponse(let reason, _):
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseInvalid", reason))
        case .invalidResponseFormat:
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseUnparseable"))
        case .missingKey(let key, _):
            return AppError.network(reason: LocalizedText.string("cert.error.portalResponseMissingField", key))
        case .underlyingError(_, let message):
            if isSessionExpiredMessage(message) {
                return afterFreshRetry
                    ? sessionExpiredAfterFreshRetryAppError(appleMessage: message)
                    : sessionExpiredAppError(appleMessage: message)
            }
            return AppError.network(reason: message)
        }
    }
}

/// 门户 session expired 的现拉头自动重试（纯时序逻辑）。
///
/// 背景（真机 2026-12-10 06:03）：四步蜂窝续签两次报 session
/// expired，同分钟 Wi-Fi 快捷指令与应用内刷新成功，会话并未
/// 真过期。代码时序：描述文件整批在关数据前预取（门户需要
/// 网络），一次 `currentPortalSession()` 现拉的 Anisette 头被
/// 整批多个门户请求（fetchAppIDs / 下载描述文件）回放；四步
/// 路径管线在 Begin 后脱离 intent 执行、进程只在 Begin /
/// Continue 调用期间存活，蜂窝慢网 + 进程挂起把「现拉头 →
/// 后续门户请求」的墙钟间隔拉长，一次性头过期被 Apple 以
/// session expired 拒绝。Wi-Fi / 应用内路径全程前台存活、
/// 间隔短，故不触发。
///
/// 修复：首次 session expired 不直接失败——重新现拉 Anisette
/// 头（此时数据状态已稳定、进程正被 Continue 唤醒）整批重试
/// 一次；重试仍 session expired 才按真过期文案报错。非
/// session expired 错误不重试，原样映射，避免掩盖真失败。
///
/// 2026-12-10 13:39 真机复现（统一续签蜂窝，两应用同秒
/// 失败，取 profile 约 23 s、重试到失败约 1 s）后深查：
/// 远程 Anisette 模式下 `AnisetteDataManager` 有 30 s 头
/// 缓存，`currentPortalSession()` 的「现拉」在缓存窗口内
/// 返回同一份 one-time password——重试并未换新头，第二个
/// 应用、甚至 Wi-Fi 成功后 30 s 内的蜂窝首试也回放同一
/// 份头。缓存已移除（见 AnisetteDataManager.clearCache
/// 注释）；此处每次尝试都记录模式 / 现拉耗时 / 头指纹 /
/// clientTime 年龄，每次门户请求一条日志，下次真机可直接
/// 判别头是否真换新、年龄是否超窗、Apple 秒拒还是慢拒。
public enum PortalSessionExpiredRetry {

    /// 执行 `attempt`；仅当其以 session expired 失败时执行
    /// 一次 `retryWithFreshSession`。最终错误经 `mapError`
    /// 映射，第二个参数标明是否已现拉头重试过（文案区分用）。
    public static func run<T>(
        attempt: () async throws -> T,
        retryWithFreshSession: () async throws -> T,
        mapError: (Error, _ afterFreshRetry: Bool) -> Error
    ) async throws -> T {
        do {
            return try await attempt()
        } catch {
            guard DeveloperPortalErrorMapping.isSessionExpired(error) else {
                throw mapError(error, false)
            }
        }
        do {
            return try await retryWithFreshSession()
        } catch {
            throw mapError(error, true)
        }
    }
}

/// 门户请求判别日志的纯函数（不含敏感值：one-time
/// password 只记不可逆短指纹，自定义服务器只记 host，
/// 路径可能带令牌绝不入日志）。
public enum PortalRequestDiagnostics {

    /// one-time password 的短指纹（FNV-1a 32 位十六进制）：
    /// 只用于判别两次现拉是否同一份头，不可逆推原值。
    public static func otpFingerprint(_ oneTimePassword: String) -> String {
        var hash: UInt32 = 0x811c_9dc5
        for byte in oneTimePassword.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return String(format: "%08x", hash)
    }

    /// Anisette clientTime 相对设备当前时间的年龄（秒）；
    /// 格式不可解析时 nil（日志记原文判别）。
    public static func clientTimeAge(
        clientTime: String, now: Date = Date()
    ) -> TimeInterval? {
        let trimmed = clientTime.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) {
            return now.timeIntervalSince(date)
        }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) {
            return now.timeIntervalSince(date)
        }
        return nil
    }

    /// 当前配置的 Anisette 模式描述（与账号层模式选择同
    /// 顺序：离线本机 > 自定义远程 > 本机生成 > 默认远程）。
    public static func anisetteModeDescription(
        configuration: Configuration
    ) -> String {
        if configuration.isAnisetteOfflineMode {
            return "localODA(offline)"
        }
        if let custom = configuration.customAnisetteURL?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty
        {
            let host = URL(string: custom)?.host ?? "invalid"
            return "remote(custom host=\(host))"
        }
        if configuration.useOnDeviceAnisette {
            return "remoteODA(on-device)"
        }
        return "remote(default)"
    }

    /// 门户错误的响应码 + Apple 原文（判别日志用）。
    public static func portalErrorDetail(_ error: Error) -> String {
        if let serverError = error as? ServerError {
            switch serverError {
            case .underlyingError(let code, let message):
                return "code=\(code) message=\(message)"
            case .badServerResponse(let reason, _):
                return "badServerResponse reason=\(reason)"
            case .invalidResponseFormat(let payload):
                return "invalidResponseFormat payloadBytes=\(payload.utf8.count)"
            case .missingKey(let key, _):
                return "missingKey key=\(key)"
            }
        }
        return SigningErrorMapping.underlyingDetail(error)
    }
}

/// 底层错误 → `AppError` 的共享映射（纯函数，可单测）。
///
/// 2026-12-10 15:06 真机蜂窝统一续签刷新记录只有
/// 「签名失败：签名失败，请重试。」：`AppError.signing` 的
/// 模板「签名失败：%@」套上本身已是整句的
/// `signing.error.failedRetry`，双重前缀且底层原文丢失。
/// 能落到该兜底的错误是非 `LocalizedError`（或描述为
/// nil）的底层错误——已证实可达的一类是门户下载描述文件
/// 后 `ProvisioningProfile(data:)` 解析失败抛的
/// `DecodingError`（CMS 边界 / 缺键 / 类型不符，蜂窝慢网
/// 截断或 Apple 返回形态变化时触发），原文只进了 debug
/// 日志，刷新记录与 error 日志都看不到，无法判别。
///
/// 修复口径：reason 不再自带「签名失败」整句（模板已带），
/// 改为「请重试 + 原文」；底层原文（类型 / domain / code /
/// 描述，截断）同时进刷新记录与日志。原文只含错误自身
/// 描述，不含请求头、令牌或响应载荷（`ServerError` 的
/// 载荷分支在 `DeveloperPortalErrorMapping` 单独处理，
/// 此处只取响应码与 Apple 原文）。
public enum SigningErrorMapping {

    /// 原文进记录 / 日志的截断上限（字符）。
    public static let detailLimit = 400

    /// 底层错误的原文细节：类型 + domain/code + 描述。
    ///
    /// `DecodingError` 不是 `LocalizedError`，
    /// `localizedDescription` 只剩系统泛化句，判别信息在
    /// context 的 debugDescription 与 codingPath 里，必须
    /// 显式取出；其余错误走 NSError 桥接的 domain/code
    /// 与描述，非 NSError 形态退回 `String(describing:)`。
    public static func underlyingDetail(_ error: Error) -> String {
        let detail: String
        if let serverError = error as? ServerError {
            switch serverError {
            case .underlyingError(let code, let message):
                detail = "ServerError code=\(code) message=\(message)"
            case .badServerResponse(let reason, _):
                detail = "ServerError badServerResponse reason=\(reason)"
            case .invalidResponseFormat(let payload):
                detail = "ServerError invalidResponseFormat payloadBytes=\(payload.utf8.count)"
            case .missingKey(let key, _):
                detail = "ServerError missingKey key=\(key)"
            }
        } else if let decodingError = error as? DecodingError {
            detail = decodingDetail(decodingError)
        } else if let appError = error as? AppError {
            detail = "AppError code=\(appError.code) message=\(appError.message)"
        } else {
            let nsError = error as NSError
            let described = String(describing: error)
            let message = (error as? LocalizedError)?.errorDescription
                ?? nsError.localizedDescription
            detail = "\(type(of: error)) domain=\(nsError.domain) "
                + "code=\(nsError.code) \(message)"
                + (described == message ? "" : " [\(described)]")
        }
        return truncated(detail)
    }

    private static func decodingDetail(_ error: DecodingError) -> String {
        let context: DecodingError.Context
        let kind: String
        switch error {
        case .dataCorrupted(let value):
            kind = "dataCorrupted"
            context = value
        case .keyNotFound(let key, let value):
            kind = "keyNotFound(\(key.stringValue))"
            context = value
        case .typeMismatch(let type, let value):
            kind = "typeMismatch(\(type))"
            context = value
        case .valueNotFound(let type, let value):
            kind = "valueNotFound(\(type))"
            context = value
        @unknown default:
            return "DecodingError \(error)"
        }
        let path = context.codingPath.map(\.stringValue)
            .joined(separator: ".")
        return "DecodingError \(kind) "
            + "path=\(path.isEmpty ? "-" : path) "
            + context.debugDescription
    }

    private static func truncated(_ detail: String) -> String {
        let flattened = detail
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > detailLimit else { return flattened }
        return String(flattened.prefix(detailLimit)) + "…"
    }

    /// 兜底签名失败：reason 只说请重试并附原文，不再自带
    /// 「签名失败」整句与 `error.message.signing` 模板叠
    /// 双重前缀。新键补进 xcstrings 前走英文源文案兜底
    /// （与 sessionExpired 文案同惯例），原文不丢。
    public static func failedRetryAppError(detail: String) -> AppError {
        let key = "signing.error.failedRetryDetail"
        let composed = LocalizedText.string(key, truncated(detail))
        return .signing(reason: composed == key
            ? "Please try again.\nOriginal error: \(truncated(detail))"
            : composed)
    }

    /// 全量映射：`AppError` 原样、`ServerError` 走门户
    /// 映射、`LocalizedError` 透传描述、其余兜底并保留
    /// 原文（不再吞成无信息整句）。
    public static func appError(
        for error: Error, afterFreshRetry: Bool = false
    ) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        if let serverError = error as? ServerError {
            return DeveloperPortalErrorMapping.appError(
                for: serverError, afterFreshRetry: afterFreshRetry
            )
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return .signing(reason: description)
        }
        return failedRetryAppError(detail: underlyingDetail(error))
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

/// 重签 App ID 解析的纯逻辑（P8-026，对齐原版 SideStore
/// `FetchProvisioningProfilesOperation` 语义）。
///
/// 原始 Bundle ID（如 `dev.reloc.ios`）通常已被原开发者团队
/// 在门户占用，以它新建 App ID 必然被 Apple 拒绝
/// （"An App ID with Identifier ... is not available"）。
/// 原版做法：重签 ID = 原始 ID + "." + 团队 ID；扩展 =
/// 重签父 ID + 扩展后缀（扩展原始 ID 去掉父原始 ID 前缀的
/// 部分，如 `dev.reloc.ios.TEAMID.widget`，不是
/// `dev.reloc.ios.widget.TEAMID`）。解析顺序：先在门户
/// 已注册列表里大小写不敏感复用（重签 ID 优先、原始 ID
/// 次之——原始 ID 已在本团队注册时复用不烧新名额），
/// 新建只用重签 ID，绝不以原始 ID 新建。已带 `.团队ID`
/// 后缀的 ID（刷新路径传入的记录 ID 即重签 ID）不重复
/// 追加。
public enum ResignedAppIDResolver {

    /// 免费团队 App ID 上限（10 个 / 7 天，滚动过期）。
    public static let freeTeamAppIDLimit = 10

    /// 主包重签 ID：原始 ID + "." + 团队 ID；已带该后缀
    /// （大小写不敏感）时原样返回，不双重追加。
    public static func resignedBundleIdentifier(
        original: String,
        teamIdentifier: String
    ) -> String {
        guard !teamIdentifier.isEmpty else { return original }
        let suffix = "." + teamIdentifier
        if original.lowercased().hasSuffix(suffix.lowercased()) {
            return original
        }
        return original + suffix
    }

    /// 去掉 ID 末尾的 `.团队ID` 后缀（没有则原样返回）。
    public static func strippingTeamSuffix(
        _ bundleIdentifier: String,
        teamIdentifier: String
    ) -> String {
        guard !teamIdentifier.isEmpty else { return bundleIdentifier }
        let suffix = "." + teamIdentifier
        guard bundleIdentifier.lowercased().hasSuffix(suffix.lowercased()) else {
            return bundleIdentifier
        }
        return String(bundleIdentifier.dropLast(suffix.count))
    }

    /// 扩展重签 ID：重签父 ID + 扩展后缀。父 / 扩展任一
    /// 已是重签形态（刷新记录）时结果不变，不双重追加；
    /// 扩展 ID 不以父 ID 为前缀时退化为对扩展自身追加
    /// 团队后缀（仍是重签形态，不以原始 ID 新建）。
    public static func extensionResignedBundleIdentifier(
        originalExtension: String,
        originalParent: String,
        teamIdentifier: String
    ) -> String {
        let resignedParent = resignedBundleIdentifier(
            original: originalParent, teamIdentifier: teamIdentifier
        )
        // 扩展已是重签形态（以重签父 ID 为前缀）：原样返回。
        if originalExtension.lowercased() == resignedParent.lowercased()
            || originalExtension.lowercased()
                .hasPrefix(resignedParent.lowercased() + ".") {
            return originalExtension
        }
        let plainParent = strippingTeamSuffix(
            originalParent, teamIdentifier: teamIdentifier
        )
        if originalExtension.lowercased()
            .hasPrefix(plainParent.lowercased() + ".") {
            return resignedParent
                + originalExtension.dropFirst(plainParent.count)
        }
        return resignedBundleIdentifier(
            original: originalExtension, teamIdentifier: teamIdentifier
        )
    }

    /// 候选 ID（优先序）：重签 ID → 原始 ID，去重
    /// （大小写不敏感）。`parentOriginal` 非 nil 表示
    /// 扩展，候选按扩展形态生成。
    public static func candidates(
        original: String,
        parentOriginal: String?,
        teamIdentifier: String
    ) -> [String] {
        let resigned: String
        if let parentOriginal {
            resigned = extensionResignedBundleIdentifier(
                originalExtension: original,
                originalParent: parentOriginal,
                teamIdentifier: teamIdentifier
            )
        } else {
            resigned = resignedBundleIdentifier(
                original: original, teamIdentifier: teamIdentifier
            )
        }
        if resigned.lowercased() == original.lowercased() {
            return [resigned]
        }
        return [resigned, original]
    }

    /// 在门户已注册 ID 里按候选优先序大小写不敏感复用；
    /// 返回门户上的实际 ID（保留其大小写），无命中 nil。
    public static func existingBundleIdentifier(
        candidates: [String],
        registered: [String]
    ) -> String? {
        for candidate in candidates {
            if let match = registered.first(where: {
                $0.lowercased() == candidate.lowercased()
            }) {
                return match
            }
        }
        return nil
    }

    /// 新建 App ID 用的 ID：永远是候选首项（重签 ID），
    /// 绝不以原始 ID 新建。
    public static func creationBundleIdentifier(
        candidates: [String]
    ) -> String? {
        candidates.first
    }

    /// 新建前的配额判定结果。
    public enum QuotaDecision: Equatable, Sendable {
        /// 可以新建。
        case allowed
        /// 免费团队已达上限，本地 fail-fast；
        /// `earliestExpiration` 为最早过期日（未知为 nil）。
        case blocked(earliestExpiration: Date?)
    }

    /// 配额判定：仅免费团队受 10/7 天上限约束，达上限
    /// 时点名最早过期日（对齐原版 registerAppID 的本地
    /// fail-fast，不花一趟门户往返换 Apple 的 9120）。
    /// 付费 / 类型未知团队不本地拦截，门户结果如实透传。
    public static func quotaDecision(
        registeredCount: Int,
        isFreeTeam: Bool,
        expirationDates: [Date]
    ) -> QuotaDecision {
        guard isFreeTeam, registeredCount >= freeTeamAppIDLimit else {
            return .allowed
        }
        return .blocked(earliestExpiration: expirationDates.min())
    }
}

/// 刷新取描述文件的逐目标规划（纯逻辑）。
///
/// 模式识别在管线层统一决策，应用内刷新与快捷指令
/// （Wi-Fi / 四步）共用：主应用与单独注册扩展注册 /
/// 复用；共用主 profile 扩展跳过（不注册、不占额度）；
/// 模式未知扩展只在门户上已有对应 App ID（重签或原始
/// 形态任一命中）时复用下载，未注册跳过——依据缺失时
/// 保守按共用处理，绝不为猜测新建 App ID。
public enum ProfileFetchPlanner {

    public enum Action: Equatable, Sendable {
        /// 注册（没有则新建）或复用后下载描述文件。
        case registerOrReuse
        /// 只复用已注册 App ID 下载，绝不新建。
        case reuseRegisteredOnly
        /// 共用主 profile：不取、不注册。
        case skipSharedMainProfile
        /// 模式未知且门户未注册：保守跳过，不占额度。
        case skipUnregisteredUnknown
    }

    public static func action(
        for target: ProvisioningProfileFetchTarget,
        mainBundleIdentifier: String?,
        registeredBundleIdentifiers: [String],
        teamIdentifier: String
    ) -> Action {
        switch target.extensionMode {
        case nil, .separate:
            return .registerOrReuse
        case .sharedMainProfile:
            return .skipSharedMainProfile
        case .unknown:
            let candidates = ResignedAppIDResolver.candidates(
                original: target.bundleIdentifier,
                parentOriginal: mainBundleIdentifier,
                teamIdentifier: teamIdentifier
            )
            return ResignedAppIDResolver.existingBundleIdentifier(
                candidates: candidates,
                registered: registeredBundleIdentifiers
            ) == nil ? .skipUnregisteredUnknown : .reuseRegisteredOnly
        }
    }
}

/// 新建 App ID 的 name 清洗（纯逻辑）。
///
/// Apple 门户对 App ID name 的硬性要求：只能含字母、数字
/// 与空格。把带点号的 Bundle ID 当 name 传（刷新路径此前
/// 正是如此：`name: bundleIdentifier`），或显示名含连字符 /
/// 表情 / 非 ASCII 字符时，addAppID 被门户直接拒绝
/// （`'...' is not a valid name for an app id`）——已注册
/// 的 App ID 走复用不新建，所以只有首次注册（典型：宿主
/// 扩展从未单独注册）才爆。清洗口径对齐原版 SideStore
/// `sanitizeAppIDName`：先转写为拉丁 / ASCII，只保留
/// `[0-9A-Za-z]`，其余字符折叠为单个空格，截断 50 字；
/// name 清洗后为空时退化为清洗后的 Bundle ID（点号变
/// 空格），仍为空才用占位名。identifier 不经此清洗、
/// 原样传门户，name 与 identifier 分开。
public enum AppIDNameSanitizer {

    /// 门户 name 上限（对齐原版截断长度）。
    public static let maximumLength = 50

    /// 清洗后的 App ID name，保证非空且只含字母、数字、空格。
    public static func sanitizedName(
        name: String,
        bundleIdentifier: String
    ) -> String {
        let fromName = sanitized(name)
        if !fromName.isEmpty {
            return fromName
        }
        let fromIdentifier = sanitized(bundleIdentifier)
        if !fromIdentifier.isEmpty {
            return fromIdentifier
        }
        return "App"
    }

    /// 单串清洗：转写 ASCII 后保留字母数字，其余折叠为
    /// 单个空格，首尾空格去除，截断 `maximumLength`。
    public static func sanitized(_ string: String) -> String {
        let romanized = string.applyingTransform(.toLatin, reverse: false)
            ?? string
        let asciiConverted: String
        if let transliterated = romanized.applyingTransform(
            StringTransform("Latin-ASCII"), reverse: false
        ) {
            asciiConverted = transliterated
        } else if let lossyData = romanized.data(
            using: .ascii, allowLossyConversion: true
        ), let lossyString = String(data: lossyData, encoding: .ascii) {
            asciiConverted = lossyString
        } else {
            asciiConverted = romanized
        }

        var result = ""
        result.reserveCapacity(min(asciiConverted.utf8.count, maximumLength))
        var lastWasSpace = true
        for scalar in asciiConverted.unicodeScalars {
            if result.count >= maximumLength { break }
            if (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) {
                result.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                result.append(" ")
                lastWasSpace = true
            }
        }
        if lastWasSpace, !result.isEmpty {
            result.removeLast()
        }
        return result
    }
}

/// 签名前 Bundle ID 改写的纯逻辑（P8-026）。
///
/// 门户描述文件的 Bundle ID 是重签 ID，包内 Info.plist
/// 仍是原始 ID 时，签名器按包内 ID 匹配不到描述文件
/// （回落第一份），entitlements 的 application-identifier
/// 与包 ID 不一致，安装必失败。原版 ResignAppOperation
/// 把 profile 的 Bundle ID 写回 Info.plist；此处同语义：
/// 主包与扩展逐个改写为各自描述文件的 ID，
/// `BGTaskSchedulerPermittedIdentifiers` 按同一前缀规则
/// 同步（扩展 plist 里的条目可能以主 ID 或扩展 ID 为
/// 前缀，两个映射都应用，长前缀优先）。
public enum BundleIdentifierRewrite {

    /// 按映射表改写一个标识：与 `from` 相等或以
    /// `from + "."` 开头时替换前缀，其余原样返回。
    public static func rewrittenIdentifier(
        _ identifier: String,
        mappings: [(from: String, to: String)]
    ) -> String {
        for mapping in mappings.sorted(by: { $0.from.count > $1.from.count }) {
            if identifier == mapping.from
                || identifier.hasPrefix(mapping.from + ".") {
                return mapping.to + identifier.dropFirst(mapping.from.count)
            }
        }
        return identifier
    }

    /// 改写一份 Info.plist 字典：`CFBundleIdentifier` 设为
    /// 新 ID，`BGTaskSchedulerPermittedIdentifiers` 按映射
    /// 同步；其余键不动。
    public static func rewritingInfoPlist(
        _ plist: [String: Any],
        newBundleIdentifier: String,
        mappings: [(from: String, to: String)]
    ) -> [String: Any] {
        var rewritten = plist
        rewritten["CFBundleIdentifier"] = newBundleIdentifier
        if let taskIDs = plist["BGTaskSchedulerPermittedIdentifiers"]
            as? [String] {
            rewritten["BGTaskSchedulerPermittedIdentifiers"] = taskIDs.map {
                rewrittenIdentifier($0, mappings: mappings)
            }
        }
        return rewritten
    }
}

/// 内置描述文件可用性判定（P8-026 同类审计）。
///
/// 此前只要包内有任意一份内置描述文件就直接用：原作者
/// 的开发者描述文件 + 本机证书团队不一致时签名必然
/// 失败（描述文件不含本机证书），扩展缺内置描述文件时
/// 签名器还会回落主描述文件。判定不通过时应走门户取
/// 本团队描述文件；无门户会话时诚实报错，不静默硬签。
public enum EmbeddedProfileUsability: Equatable, Sendable {
    /// 全部包都有内置描述文件、未过期、团队与证书一致
    /// （或证书团队未知、无法证伪）。
    case usable
    /// 有包缺内置描述文件（覆盖不全）。
    case incomplete
    /// 内置描述文件团队与签名证书团队不一致。
    case teamMismatch(profileTeam: String, certificateTeam: String)
    /// 内置描述文件已过期。
    case expired

    public static func evaluate(
        profileTeamIdentifiers: [String],
        profileExpirationDates: [Date],
        bundleCount: Int,
        certificateTeamIdentifier: String?,
        now: Date
    ) -> EmbeddedProfileUsability {
        guard profileTeamIdentifiers.count >= bundleCount,
              bundleCount > 0
        else { return .incomplete }
        if profileExpirationDates.contains(where: { $0 <= now }) {
            return .expired
        }
        if let certificateTeamIdentifier,
           !certificateTeamIdentifier.isEmpty,
           let mismatched = profileTeamIdentifiers.first(where: {
               $0 != certificateTeamIdentifier
           }) {
            return .teamMismatch(
                profileTeam: mismatched,
                certificateTeam: certificateTeamIdentifier
            )
        }
        return .usable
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
        let resolved = try await resolveProfiles(
            for: appBundle,
            certificateTeamIdentifier: keyStore.certificate.organizationalUnit,
            portalSession: portalSession,
            portalError: outcome.error
        )
        // 共用主 profile 的扩展与主包配同一份 profile，
        // 传给签名器前按 UUID 去重（签名器按包 ID 匹配、
        // 匹配不到回落第一份即主 profile）。
        var seenProfileIDs: Set<UUID> = []
        let profiles = resolved.map { $0.profile }.filter {
            seenProfileIDs.insert($0.uuid).inserted
        }
        // 签名前把包内 Bundle ID 改写为描述文件的（重签）
        // ID（P8-026）：签名器不改写包内 ID，只注册重签
        // App ID 而不改包，profile/entitlements 与包 ID
        // 不一致，安装必失败。改写失败诚实报错，不静默。
        try rewriteBundleIdentifiersForSigning(resolved)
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
    ///
    /// session expired 自动现拉头重试一次（见
    /// `PortalSessionExpiredRetry`）：四步蜂窝路径管线脱离
    /// intent 执行、蜂窝慢网，预取时现拉的一次性头可能在整批
    /// 门户请求打完前过期；重试时重新 `currentPortalSession()`
    /// 现拉新头再整批请求。重试仍失败才按真过期文案报错。
    public func fetchProvisioningProfiles(
        targets: [ProvisioningProfileFetchTarget]
    ) async throws -> [FetchedProvisioningProfile] {
        // 首次会话也在 attempt 内现拉：现拉耗时 / 头指纹 /
        // clientTime 年龄与重试同口径记录，判别「重试是否
        // 真换新头」不再靠猜（13:39 重试约 1 s 即失败，
        // 旧日志无现拉记录无法判别）。
        let firstFingerprint = FingerprintBox()
        return try await PortalSessionExpiredRetry.run(
            attempt: {
                let portalSession = try await self.requirePortalSessionLogged(
                    attemptLabel: "first",
                    targets: targets
                )
                firstFingerprint.set(
                    PortalRequestDiagnostics.otpFingerprint(
                        portalSession.session.anisetteData.oneTimePassword
                    )
                )
                return try await self.fetchProvisioningProfilesOnce(
                    targets: targets,
                    portalSession: portalSession
                )
            },
            retryWithFreshSession: {
                self.logger.info(
                    "门户报 session expired，现拉 Anisette 头自动重试一次取描述文件",
                    category: .signing
                )
                // 防御：远程头缓存已移除，clearCache 现为
                // 无操作；保留调用防缓存回潮时重试又回放
                // 同一份已被拒绝的头。
                AnisetteDataManager.shared.clearCache()
                let freshSession = try await self.requirePortalSessionLogged(
                    attemptLabel: "retry",
                    targets: targets
                )
                let freshFingerprint = PortalRequestDiagnostics
                    .otpFingerprint(
                        freshSession.session.anisetteData.oneTimePassword
                    )
                if let first = firstFingerprint.get() {
                    self.logger.info(
                        "门户重试头指纹：首次 \(first)，重试 \(freshFingerprint)，\(first == freshFingerprint ? "同一份头（现拉未换新！）" : "已换新头")",
                        category: .signing
                    )
                }
                return try await self.fetchProvisioningProfilesOnce(
                    targets: targets,
                    portalSession: freshSession
                )
            },
            mapError: { error, afterFreshRetry in
                self.mapError(error, afterFreshRetry: afterFreshRetry)
            }
        )
    }

    /// 跨 attempt/retry 闭包传递头指纹的小盒子。
    private final class FingerprintBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ newValue: String) { lock.withLock { value = newValue } }
        func get() -> String? { lock.withLock { value } }
    }

    /// 现拉门户会话并记判别日志：模式 / 服务器 host /
    /// 现拉耗时成败 / 头指纹 / clientTime 与年龄。现拉
    /// 失败原样抛出（不回退旧头），日志记失败原因。
    private func requirePortalSessionLogged(
        attemptLabel: String,
        targets: [ProvisioningProfileFetchTarget]
    ) async throws -> PortalSession {
        let mode = PortalRequestDiagnostics.anisetteModeDescription(
            configuration: configuration
        )
        let targetIDs = targets.map(\.bundleIdentifier).joined(separator: ",")
        let started = Date()
        do {
            let portalSession = try await requirePortalSession()
            let elapsed = Date().timeIntervalSince(started)
            let anisette = portalSession.session.anisetteData
            let age = PortalRequestDiagnostics.clientTimeAge(
                clientTime: anisette.clientTime
            )
            let ageText = age.map { String(format: "%.1fs", $0) }
                ?? "unparseable"
            logger.info(
                "门户取描述文件[\(attemptLabel)] 现拉 Anisette 成功：模式 \(mode)，耗时 \(String(format: "%.2fs", elapsed))，头指纹 \(PortalRequestDiagnostics.otpFingerprint(anisette.oneTimePassword))，clientTime \(anisette.clientTime)（年龄 \(ageText)），目标 \(targetIDs)",
                category: .signing
            )
            return portalSession
        } catch {
            let elapsed = Date().timeIntervalSince(started)
            logger.warning(
                "门户取描述文件[\(attemptLabel)] 现拉 Anisette 失败：模式 \(mode)，耗时 \(String(format: "%.2fs", elapsed))，目标 \(targetIDs)，错误 \(PortalRequestDiagnostics.portalErrorDetail(error))",
                category: .signing
            )
            throw error
        }
    }

    /// 单次门户请求判别日志：请求名 / 头指纹 / 发出时
    /// clientTime 年龄 / 耗时 / 成败与 Apple 响应码原文，
    /// 每次请求一条。原始错误不映射直接抛出（重试判定用）。
    private func portalRequestLogged<T>(
        _ name: String,
        portalSession: PortalSession,
        operation: () async throws -> T
    ) async throws -> T {
        let anisette = portalSession.session.anisetteData
        let fingerprint = PortalRequestDiagnostics.otpFingerprint(
            anisette.oneTimePassword
        )
        let age = PortalRequestDiagnostics.clientTimeAge(
            clientTime: anisette.clientTime
        )
        let ageText = age.map { String(format: "%.1fs", $0) } ?? "unparseable"
        let started = Date()
        do {
            let result = try await operation()
            logger.info(
                "门户请求 \(name) 成功：头指纹 \(fingerprint)，发出时 clientTime 年龄 \(ageText)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))",
                category: .signing
            )
            return result
        } catch {
            logger.warning(
                "门户请求 \(name) 失败：头指纹 \(fingerprint)，发出时 clientTime 年龄 \(ageText)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))，Apple 响应 \(PortalRequestDiagnostics.portalErrorDetail(error))",
                category: .signing
            )
            throw error
        }
    }

    /// 取门户会话：瞬时失败（现拉 Anisette 头失败等）原样抛出
    /// 提示重试，不冒充未登录（P8-024）；真未登录明确失败。
    private func requirePortalSession() async throws -> PortalSession {
        let outcome = await portalSessionOutcome()
        if let portalError = outcome.error {
            throw portalError
        }
        guard let portalSession = outcome.session else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.portalSignInRequired"))
        }
        return portalSession
    }

    /// 单次整批取描述文件；原始门户错误不映射直接抛出，供
    /// `PortalSessionExpiredRetry` 按原始错误判定是否重试，
    /// 最终映射在重试逻辑出口统一做。
    ///
    /// 扩展模式在此统一决策（`ProfileFetchPlanner`）：
    /// 共用主 profile 的扩展跳过、不注册；单独注册的扩展
    /// 逐个注册 / 复用；模式未知的扩展只复用门户上已
    /// 注册的 App ID，未注册保守跳过（不占额度）。已注册
    /// 列表整批只取一次，新建的 App ID 回填列表，配额
    /// 计数随整批推进。
    private func fetchProvisioningProfilesOnce(
        targets: [ProvisioningProfileFetchTarget],
        portalSession: PortalSession
    ) async throws -> [FetchedProvisioningProfile] {
        // 入参约定（刷新管线）：首项为主应用，其余为带模式
        // 的扩展。记录 ID 修复后即重签 ID，解析时不双重
        // 追加团队后缀；旧记录的原始 ID 同样按「重签优先
        // 复用、原始已注册复用、只新建重签」解析
        // （P8-026）。返回的 bundleIdentifier 是实际 App
        // ID 的 ID——注入侧只用描述文件字节，该字段仅作
        // 错误文案与标识，改实值不破注入匹配。
        var registered = try await portalRequestLogged(
            "fetchAppIDs",
            portalSession: portalSession
        ) {
            try await self.portal.fetchAppIDs(
                for: portalSession.team, session: portalSession.session
            )
        }
        var fetched: [FetchedProvisioningProfile] = []
        for (index, target) in targets.enumerated() {
            let action = ProfileFetchPlanner.action(
                for: target,
                mainBundleIdentifier: index == 0
                    ? nil : targets.first?.bundleIdentifier,
                registeredBundleIdentifiers: registered.map(\.bundleIdentifier),
                teamIdentifier: portalSession.team.identifier
            )
            switch action {
            case .skipSharedMainProfile:
                logger.debug(
                    "扩展共用主 profile，跳过单独取描述文件：\(target.bundleIdentifier)",
                    category: .signing
                )
                continue
            case .skipUnregisteredUnknown:
                logger.info(
                    "扩展模式未知且门户未注册 App ID，保守按共用主 profile 跳过（不新建占额度）：\(target.bundleIdentifier)",
                    category: .signing
                )
                continue
            case .registerOrReuse, .reuseRegisteredOnly:
                break
            }
            guard let appID = try await resolveAppID(
                for: target.bundleIdentifier,
                parentBundleIdentifier: index == 0
                    ? nil : targets.first?.bundleIdentifier,
                name: target.bundleIdentifier,
                allowCreation: action == .registerOrReuse,
                registered: &registered,
                portalSession: portalSession
            ) else {
                // 规划时已注册、解析时不见（并发删除等）：
                // 保守跳过，不为未知模式新建。
                logger.info(
                    "扩展 App ID 解析时已不在门户注册列表，跳过：\(target.bundleIdentifier)",
                    category: .signing
                )
                continue
            }
            let profile = try await portalRequestLogged(
                "downloadProvisioningProfile(\(target.bundleIdentifier))",
                portalSession: portalSession
            ) {
                try await self.portal.downloadProvisioningProfile(
                    for: appID,
                    isTeamProfile: true,
                    team: portalSession.team,
                    session: portalSession.session
                )
            }
            fetched.append(FetchedProvisioningProfile(
                bundleIdentifier: appID.bundleIdentifier,
                data: profile.data,
                expirationDate: profile.expirationDate
            ))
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

    /// 一个包与其描述文件的配对（签名前改写按此逐个对齐）。
    ///
    /// `targetBundleIdentifier` 是签名前要写回包内
    /// Info.plist 的 ID：主包 / 单独注册扩展即其描述文件
    /// 的（重签）ID；共用主 profile 的扩展是主 ID 前缀
    /// 改写后的扩展 ID（描述文件仍是主 profile，两者
    /// 不同，不能拿 profile ID 直接当扩展 ID）。
    private struct ResolvedProfile {
        var bundle: AppBundle
        var profile: ProvisioningProfile
        var targetBundleIdentifier: String
    }

    /// 解析侧载签名所需的描述文件：内置描述文件覆盖全部包、
    /// 未过期且团队与签名证书一致时直接用；否则走门户下载
    /// 本团队描述文件（P8-026 同类审计：原作者开发者描述
    /// 文件 + 本机证书团队不一致必失败，不得硬签）。
    /// 无可用内置描述文件且取会话瞬时失败时抛真实错误
    /// （重试），真未登录时按真实原因报错（团队不一致 /
    /// 过期 / 覆盖不全各报各的，P8-024 语义不变）。
    private func resolveProfiles(
        for appBundle: AppBundle,
        certificateTeamIdentifier: String?,
        portalSession: PortalSession?,
        portalError: AppError?
    ) async throws -> [ResolvedProfile] {
        let bundles = appBundle.allAppBundles
        let embedded: [ResolvedProfile] = bundles.compactMap { bundle in
            bundle.provisioningProfile.map {
                ResolvedProfile(
                    bundle: bundle, profile: $0,
                    targetBundleIdentifier: bundle.bundleIdentifier
                )
            }
        }
        let usability = EmbeddedProfileUsability.evaluate(
            profileTeamIdentifiers: embedded.map { $0.profile.teamIdentifier },
            profileExpirationDates: embedded.map { $0.profile.expirationDate },
            bundleCount: bundles.count,
            certificateTeamIdentifier: certificateTeamIdentifier,
            now: Date()
        )
        if usability == .usable {
            return embedded
        }
        if !embedded.isEmpty {
            logger.info(
                "内置描述文件不可用（\(usability)），改走门户取本团队描述文件：\(appBundle.bundleIdentifier)",
                category: .signing
            )
        }

        if let portalError {
            throw portalError
        }
        guard let portalSession else {
            switch usability {
            case .teamMismatch(let profileTeam, let certificateTeam):
                throw AppError.signing(reason: LocalizedText.string(
                    "signing.error.embeddedProfileTeamMismatch",
                    profileTeam, certificateTeam
                ))
            case .expired:
                throw AppError.signing(reason: LocalizedText.string(
                    "signing.error.embeddedProfileExpired"
                ))
            case .incomplete, .usable:
                throw AppError.signing(reason: LocalizedText.string(
                    "signing.error.missingProfileAndNotSignedIn"
                ))
            }
        }
        let downloaded = try await downloadTeamProfiles(
            for: appBundle, portalSession: portalSession
        )
        // 门户团队与签名证书团队不一致时，描述文件不含
        // 本机证书，签出也装不上：诚实报错，不硬签。
        if let certificateTeamIdentifier,
           !certificateTeamIdentifier.isEmpty,
           let mismatched = downloaded.first(where: {
               $0.profile.teamIdentifier != certificateTeamIdentifier
           }) {
            throw AppError.signing(reason: LocalizedText.string(
                "signing.error.embeddedProfileTeamMismatch",
                mismatched.profile.teamIdentifier, certificateTeamIdentifier
            ))
        }
        return downloaded
    }

    /// 从门户下载主应用与扩展的团队描述文件。
    ///
    /// 扩展模式按包内内嵌描述文件证据识别（与刷新管线
    /// 同一判定）：扩展内嵌 profile 与主 profile 相同
    /// = 共用主 profile，只下载主 profile 并配给扩展，
    /// 不单独注册扩展 App ID、不占额度；单独注册或无
    /// 内嵌证据（新鲜 IPA，安装时扩展需要各自 profile
    /// 才能带自身 entitlements 运行）逐个注册 / 复用
    /// 下载，App ID 按重签规则解析（见
    /// `ResignedAppIDResolver`），新建占免费团队额度、
    /// 达上限本地 fail-fast 点名最早过期日。已注册列表
    /// 整批只取一次，新建回填。
    private func downloadTeamProfiles(
        for appBundle: AppBundle,
        portalSession: PortalSession
    ) async throws -> [ResolvedProfile] {
        var registered: [SideSign.AppID]
        do {
            registered = try await portal.fetchAppIDs(
                for: portalSession.team, session: portalSession.session
            )
        } catch {
            throw mapError(error)
        }
        var resolved: [ResolvedProfile] = []
        var mainProfile: ProvisioningProfile?
        for bundle in appBundle.allAppBundles {
            let isMain = bundle.fileURL == appBundle.fileURL
            if !isMain, let mainProfile,
               ExtensionProfileMode.resolve(
                   mainBundleIdentifier: appBundle.bundleIdentifier,
                   mainProfileBundleIdentifier:
                       appBundle.provisioningProfile?.bundleIdentifier,
                   extensionBundleIdentifier: bundle.bundleIdentifier,
                   extensionProfileBundleIdentifier:
                       bundle.provisioningProfile?.bundleIdentifier
               ) == .sharedMainProfile {
                // 共用主 profile：扩展 ID 只做主 ID 前缀
                // 改写（对齐原版 useMainProfile 的 appex
                // ID 形态），profile 配主 profile。
                let target = BundleIdentifierRewrite.rewrittenIdentifier(
                    bundle.bundleIdentifier,
                    mappings: [(
                        from: appBundle.bundleIdentifier,
                        to: mainProfile.bundleIdentifier
                    )]
                )
                logger.info(
                    "扩展共用主 profile，不单独注册 App ID：\(bundle.bundleIdentifier)",
                    category: .signing
                )
                resolved.append(ResolvedProfile(
                    bundle: bundle, profile: mainProfile,
                    targetBundleIdentifier: target
                ))
                continue
            }
            let appID: SideSign.AppID
            do {
                guard let resolvedAppID = try await resolveAppID(
                    for: bundle.bundleIdentifier,
                    parentBundleIdentifier: isMain
                        ? nil : appBundle.bundleIdentifier,
                    // 扩展 name 带父名（对齐原版 preferredName），
                    // 门户列表里可辨认；非法字符在新建出口统一清洗。
                    name: isMain
                        ? bundle.name
                        : "\(appBundle.name) \(bundle.name)",
                    allowCreation: true,
                    registered: &registered,
                    portalSession: portalSession
                ) else {
                    // allowCreation=true 时 resolveAppID 不应
                    // 返回 nil；真发生时把判别信息带进原文，
                    // 不再吞成无信息整句（见 SigningErrorMapping）。
                    throw SigningErrorMapping.failedRetryAppError(
                        detail: "resolveAppID returned nil for "
                            + "\(bundle.bundleIdentifier) "
                            + "despite allowCreation"
                    )
                }
                appID = resolvedAppID
            } catch {
                // resolveAppID 抛原始门户错误，本路径无重试，出口映射。
                throw mapError(error)
            }
            do {
                let profile = try await portal.downloadProvisioningProfile(
                    for: appID,
                    isTeamProfile: true,
                    team: portalSession.team,
                    session: portalSession.session
                )
                if isMain { mainProfile = profile }
                resolved.append(ResolvedProfile(
                    bundle: bundle, profile: profile,
                    targetBundleIdentifier: profile.bundleIdentifier
                ))
            } catch {
                logger.debug("下载描述文件失败（\(bundle.bundleIdentifier)）：\(error.localizedDescription)", category: .signing)
                throw mapError(error)
            }
        }
        return resolved
    }

    /// 解析门户上的 App ID：先在已注册列表里按候选
    /// 优先序复用；没有且 `allowCreation` 时只以重签 ID
    /// 新建（绝不以原始 ID 新建，原始 ID 被原开发者团队
    /// 占用必然被拒），新建回填 `registered` 使整批配额
    /// 计数推进。`allowCreation == false`（刷新时模式
    /// 未知的扩展）未注册返回 nil，绝不新建占额度。
    /// 免费团队达 10 个上限时本地 fail-fast 并点名最早
    /// 过期日，不花门户往返换 9120。
    private func resolveAppID(
        for bundleIdentifier: String,
        parentBundleIdentifier: String?,
        name: String,
        allowCreation: Bool,
        registered: inout [SideSign.AppID],
        portalSession: PortalSession
    ) async throws -> SideSign.AppID? {
        let candidates = ResignedAppIDResolver.candidates(
            original: bundleIdentifier,
            parentOriginal: parentBundleIdentifier,
            teamIdentifier: portalSession.team.identifier
        )
        if let reused = ResignedAppIDResolver.existingBundleIdentifier(
            candidates: candidates,
            registered: registered.map(\.bundleIdentifier)
        ), let match = registered.first(where: {
            $0.bundleIdentifier == reused
        }) {
            return match
        }
        guard allowCreation else { return nil }
        if case .blocked(let earliestExpiration) =
            ResignedAppIDResolver.quotaDecision(
                registeredCount: registered.count,
                isFreeTeam: portalSession.team.type == .free,
                expirationDates: registered.compactMap(\.expirationDate)
            ) {
            throw AppError.signing(reason: Self.appIDQuotaMessage(
                earliestExpiration: earliestExpiration
            ))
        }
        guard let creationID = ResignedAppIDResolver
            .creationBundleIdentifier(candidates: candidates)
        else {
            // candidates 恒非空，此分支为防御；真发生时
            // 原文带上目标 ID 供判别，不吞成无信息整句。
            throw SigningErrorMapping.failedRetryAppError(
                detail: "no creation bundle identifier for "
                    + bundleIdentifier
            )
        }
        do {
            // name 与 identifier 分开：门户 name 只许字母 /
            // 数字 / 空格，调用方传的显示名或 Bundle ID
            // 都必须先清洗（见 AppIDNameSanitizer），
            // identifier 原样传。
            let created = try await portal.addAppID(
                withName: AppIDNameSanitizer.sanitizedName(
                    name: name, bundleIdentifier: creationID
                ),
                bundleIdentifier: creationID,
                team: portalSession.team,
                session: portalSession.session
            )
            registered.append(created)
            return created
        } catch let error as AppError {
            throw error
        } catch {
            // 原始门户错误不映射直接抛出：调用方决定是否按
            // session expired 现拉头重试，最终映射在出口统一做。
            logger.debug("新建 App ID 失败（\(bundleIdentifier)）：\(error.localizedDescription)", category: .signing)
            throw error
        }
    }

    /// App ID 配额达上限的用户文案：有点名最早过期日的
    /// 版本与无日期版本（门户未给过期日时不编造日期）。
    private static func appIDQuotaMessage(
        earliestExpiration: Date?
    ) -> String {
        guard let earliestExpiration else {
            return LocalizedText.string("signing.error.appIDQuotaReached")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return LocalizedText.string(
            "signing.error.appIDQuotaReachedUntil",
            formatter.string(from: earliestExpiration)
        )
    }

    /// 签名前把主包与扩展的 Info.plist `CFBundleIdentifier`
    /// 改写为各自描述文件的（重签）ID，`BGTaskScheduler
    /// PermittedIdentifiers` 同步，旧 `embedded.mobileprovision`
    /// 删除（签名器会写入新描述文件）。ID 已一致的包不动。
    /// 任一改写失败诚实报错——带错配 ID 硬签只会把失败
    /// 推迟到安装阶段且原因不明。
    private func rewriteBundleIdentifiersForSigning(
        _ resolved: [ResolvedProfile]
    ) throws {
        // 主包映射（扩展 plist 里的 BGTask 条目可能以主
        // ID 为前缀）；逐包映射在循环内叠加自身映射。
        let mainMapping: (from: String, to: String)? = resolved.first.map {
            (from: $0.bundle.bundleIdentifier, to: $0.targetBundleIdentifier)
        }
        for entry in resolved {
            let oldID = entry.bundle.bundleIdentifier
            // 共用主 profile 的扩展目标 ID 是前缀改写后的
            // 扩展 ID，不是主 profile 的 ID（见
            // ResolvedProfile）。
            let newID = entry.targetBundleIdentifier
            guard oldID != newID else { continue }
            var mappings: [(from: String, to: String)] = [(from: oldID, to: newID)]
            if let mainMapping, mainMapping.from != oldID {
                mappings.append(mainMapping)
            }
            let infoPlistURL = entry.bundle.infoPlistURL
            do {
                let data = try Data(contentsOf: infoPlistURL)
                guard var plist = try PropertyListSerialization
                    .propertyList(from: data, options: [], format: nil)
                    as? [String: Any]
                else {
                    throw AppError.signing(reason: LocalizedText.string(
                        "signing.error.bundleIdentifierRewriteFailed",
                        entry.bundle.name
                    ))
                }
                plist = BundleIdentifierRewrite.rewritingInfoPlist(
                    plist, newBundleIdentifier: newID, mappings: mappings
                )
                let rewritten = try PropertyListSerialization.data(
                    fromPropertyList: plist, format: .xml, options: 0
                )
                try rewritten.write(to: infoPlistURL, options: .atomic)
            } catch let error as AppError {
                throw error
            } catch {
                logger.error(
                    error,
                    context: "签名前改写 Bundle ID 失败（\(oldID) → \(newID)）",
                    category: .signing
                )
                throw AppError.signing(reason: LocalizedText.string(
                    "signing.error.bundleIdentifierRewriteFailed",
                    entry.bundle.name
                ))
            }
            // 旧描述文件随 ID 改写失效；签名器 prepare 步
            // 会写入新描述文件。删除失败不静默：残留旧
            // 文件若签名器写入失败会冒充新 profile。
            let embeddedURL = entry.bundle.fileURL
                .appendingPathComponent("embedded.mobileprovision")
            if FileManager.default.fileExists(atPath: embeddedURL.path) {
                do {
                    try FileManager.default.removeItem(at: embeddedURL)
                } catch {
                    logger.error(
                        error,
                        context: "删除旧描述文件失败（\(oldID)）",
                        category: .signing
                    )
                    throw AppError.signing(reason: LocalizedText.string(
                        "signing.error.bundleIdentifierRewriteFailed",
                        entry.bundle.name
                    ))
                }
            }
            logger.info(
                "签名前 Bundle ID 已改写：\(oldID) → \(newID)",
                category: .signing
            )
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
        let daysRemaining = notAfter.map { max(0, $0.remainingDays(asOf: now)) }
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
    /// 映射本体在 `SigningErrorMapping`（纯函数）；此处
    /// 统一把底层原文记 warning 日志（此前兜底分支只记
    /// debug，刷新记录与 error 日志都看不到原文，蜂窝
    /// 失败无法判别）。原文不含请求头 / 令牌 / 响应载荷。
    private func mapError(
        _ error: Error, afterFreshRetry: Bool = false
    ) -> AppError {
        if !(error is AppError) {
            logger.warning(
                "底层错误映射：\(SigningErrorMapping.underlyingDetail(error))",
                category: .signing
            )
        }
        return SigningErrorMapping.appError(
            for: error, afterFreshRetry: afterFreshRetry
        )
    }
}

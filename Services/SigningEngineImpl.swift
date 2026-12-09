// SigningEngineImpl.swift — LiveStore Phase 2
//
// 签名引擎的实现：`SigningEngine` 门面， over 底层 SPI 与证书服务。
// 输入 IPA 或 .app，输出签名后的 IPA；刷新已安装应用时重签磁盘上的 .app。
//
// 本引擎只做签名：Info.plist / Entitlements 改写、扩展移除、图标更换
// 属于安装流程的定制步骤（Wave 4），此处收到相关选项时明确失败，
// 不静默忽略。安装前检查同样由安装流程负责，`skipPreflightChecks`
// 在本引擎是无操作开关。
// 设备重装不在本引擎范围内（Phase 4 的步骤）；`refreshApplication`
// 只做本地重签。

import Foundation
import SideSign

/// 签名引擎的实现。
public final class SigningEngineImpl: SigningEngine, Sendable {

    private let certificateService: any CertificateService
    private let adapter: any SideSignServiceProvider
    private let logger: UnifiedLogger

    /// 创建一个签名引擎。
    ///
    /// - Parameters:
    ///   - certificateService: 证书服务，用于解析活动证书。
    ///   - adapter: 底层签名 SPI。
    ///   - logger: 统一日志。
    public init(
        certificateService: any CertificateService,
        adapter: any SideSignServiceProvider,
        logger: UnifiedLogger = .shared
    ) {
        self.certificateService = certificateService
        self.adapter = adapter
        self.logger = logger
    }

    // MARK: - SigningEngine

    /// 对一个 IPA 或 .app 包签名，返回签名后 IPA 的本地 URL。
    ///
    /// IPA 先在临时目录解包、签名、再重新打包；.app 先复制到临时目录
    /// 再签名打包，调用方传入的原始文件不被改动。
    public func signIPA(input: URL, options: SigningOptions) async throws -> URL {
        guard FileManager.default.fileExists(atPath: input.path) else {
            throw AppError.signing(reason: LocalizedText.string("signing.error.fileNotFound", input.lastPathComponent))
        }
        try validateOptions(options)
        let ext = input.pathExtension.lowercased()
        guard ext == "app" || ext == "ipa" else {
            throw AppError.validation(reason: LocalizedText.string("signing.error.unsupportedFileType", input.pathExtension))
        }
        let certificateIdentifier = try await resolveCertificateIdentifier(requested: options.certificateIdentifier)

        let fileManager = FileManager.default
        let workDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("LiveStore-Signing-\(UUID().uuidString)")
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDirectory) }

        let appURL: URL
        switch ext {
        case "app":
            appURL = workDirectory.appendingPathComponent(input.lastPathComponent)
            do {
                try fileManager.copyItem(at: input, to: appURL)
            } catch {
                logger.error(error, context: "复制 .app 失败", category: .signing)
                throw AppError.signing(reason: LocalizedText.string("signing.error.prepareAppBundleFailed"))
            }
        case "ipa":
            try validateArchiveEntries(at: input)
            do {
                appURL = try fileManager.unzipAppBundle(at: input, to: workDirectory)
            } catch {
                logger.error(error, context: "解包 IPA 失败", category: .signing)
                throw AppError.signing(reason: LocalizedText.string("signing.error.unpackIPAFailed"))
            }
        default:
            throw AppError.validation(reason: LocalizedText.string("signing.error.unsupportedFileType", input.pathExtension))
        }

        try await adapter.signAppBundle(
            appURL: appURL,
            certificateIdentifier: certificateIdentifier,
            entitlements: nil
        )

        let packagedURL: URL
        do {
            packagedURL = try fileManager.zipAppBundle(at: appURL, compressionLevel: .none)
        } catch {
            logger.error(error, context: "打包 IPA 失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.packageAfterSigningFailed"))
        }
        let outputURL = fileManager.temporaryDirectory
            .appendingPathComponent("\(input.deletingPathExtension().lastPathComponent)-signed.ipa")
        do {
            if fileManager.fileExists(atPath: outputURL.path) {
                try fileManager.removeItem(at: outputURL)
            }
            try fileManager.moveItem(at: packagedURL, to: outputURL)
        } catch {
            logger.error(error, context: "移动签名产物失败", category: .signing)
            throw AppError.signing(reason: LocalizedText.string("signing.error.saveAfterSigningFailed"))
        }
        logger.debug("签名完成：\(outputURL.lastPathComponent)", category: .signing)
        return outputURL
    }

    /// 校验当前活动证书是否可用于签名。
    public func validateCertificate() async throws -> CertificateStatus {
        let certificates = try await certificateService.listCertificates()
        guard let active = certificates.first(where: \.isActive) else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
        }
        return try await certificateService.certificateStatus(certificateID: active.id)
    }

    /// 从一个 .p12 文件导入证书，并设为活动证书。
    public func importCertificate(from fileURL: URL, password: String? = nil) async throws -> CertificateStatus {
        let record = try await certificateService.importCertificate(from: fileURL, password: password)
        let now = Date()
        let isValid = !record.isRevoked && (record.expiryDate == nil || record.expiryDate! > now)
        let daysRemaining = record.expiryDate.map { max(0, Calendar.current.dateComponents([.day], from: now, to: $0).day ?? 0) }
        return CertificateStatus(
            isValid: isValid,
            serialNumber: record.id,
            teamIdentifier: record.teamIdentifier,
            expiryDate: record.expiryDate,
            daysRemaining: daysRemaining,
            reason: isValid ? nil : LocalizedText.string("cert.status.expired")
        )
    }

    /// 刷新（重签）一个已安装应用。
    ///
    /// 在应用目录中找到该 Bundle ID 的 .app 就地重签；不做设备重装
    /// （设备重装是 Phase 4 的步骤）。
    public func refreshApplication(bundleID: String) async throws -> RefreshResult {
        let appURL = try findInstalledApp(bundleID: bundleID)
        let certificateIdentifier = try await resolveCertificateIdentifier(requested: nil)
        try await adapter.signAppBundle(
            appURL: appURL,
            certificateIdentifier: certificateIdentifier,
            entitlements: nil
        )
        // 剩余天数按重签后内嵌描述文件 ExpirationDate
        // 算（免费账号约 7 天），不用证书到期日（约
        // 364 天）冒充；读不到如实为 nil。
        let profileURL = appURL.appendingPathComponent("embedded.mobileprovision")
        let profileExpiry = (try? Data(contentsOf: profileURL))
            .flatMap { ProvisioningProfileInfo.parse(data: $0)?.expirationDate }
        return RefreshResult(
            bundleIdentifier: bundleID,
            isSuccess: true,
            method: .inAppManual,
            finishedAt: Date(),
            daysRemaining: profileExpiry.map {
                max(0, Calendar.current.dateComponents(
                    [.day], from: Date(), to: $0
                ).day ?? 0)
            }
        )
    }

    // MARK: - 证书解析

    /// 解析本次签名用的证书标识：调用方指定优先，否则用活动证书。
    private func resolveCertificateIdentifier(requested: String?) async throws -> String {
        let certificates = try await certificateService.listCertificates()
        if let requested, !requested.isEmpty {
            guard certificates.contains(where: { $0.id == requested }) else {
                throw AppError.signing(reason: LocalizedText.string("signing.error.certificateNotFound", requested))
            }
            return requested
        }
        guard let active = certificates.first(where: \.isActive) else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
        }
        return active.id
    }

    /// 校验签名选项：本引擎不支持的定制选项明确失败，不静默忽略。
    private func validateOptions(_ options: SigningOptions) throws {
        if options.customizeInfoPlist {
            throw AppError.validation(reason: LocalizedText.string("signing.error.rewriteInfoPlistUnsupported"))
        }
        if options.customizeEntitlements {
            throw AppError.validation(reason: LocalizedText.string("signing.error.rewriteEntitlementsUnsupported"))
        }
        if options.removeAppExtensions {
            throw AppError.validation(reason: LocalizedText.string("signing.error.removeExtensionsUnsupported"))
        }
        if options.replaceAppIcon {
            throw AppError.validation(reason: LocalizedText.string("signing.error.replaceIconUnsupported"))
        }
    }

    // MARK: - IPA 解包

    /// 解包前的最小路径检查：拒绝绝对路径与 `..` 条目。
    ///
    /// 完整的逐条校验由 Wave 3 的 `SecureArchive` 负责（安装路径）；
    /// 这里只做签名路径上的底线防护。
    private func validateArchiveEntries(at ipaURL: URL) throws {
        let reader: Archive.Reader
        do {
            reader = try Archive.Reader.open(at: ipaURL)
        } catch {
            throw AppError.signing(reason: LocalizedText.string("signing.error.readIPAFailed"))
        }
        let entries: [Archive.Entry]
        do {
            entries = try reader.entries()
        } catch {
            throw AppError.signing(reason: LocalizedText.string("signing.error.readIPAFailed"))
        }
        for entry in entries {
            let filename = entry.filename
            let components = filename.split(separator: "/")
            if filename.hasPrefix("/") || filename.hasPrefix("\\") || components.contains("..") {
                throw AppError.validation(reason: LocalizedText.string("signing.error.illegalPathInIPA", filename))
            }
        }
    }

    // MARK: - 已安装应用定位

    /// 应用目录：App Group 容器下的 `Apps`（SideStore 安装位置）。
    private func appsDirectoryURL() -> URL {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) {
            return container.appendingPathComponent("Apps")
        }
        logger.warning("App Group 容器不可用，应用目录回落到应用支持目录", category: .signing)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Apps")
    }

    /// 在应用目录中找到指定 Bundle ID 的 .app。
    ///
    /// 先查 `Apps/<BundleID>.app`，再扫描一层目录、按 Info.plist 的
    /// Bundle ID 匹配；找不到时明确失败。
    private func findInstalledApp(bundleID: String) throws -> URL {
        let appsDirectory = appsDirectoryURL()
        let direct = appsDirectory.appendingPathComponent(bundleID + ".app")
        if FileManager.default.fileExists(atPath: direct.path),
           AppBundle(fileURL: direct)?.bundleIdentifier == bundleID {
            return direct
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: appsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for candidate in contents where candidate.pathExtension.lowercased() == "app" {
            if AppBundle(fileURL: candidate)?.bundleIdentifier == bundleID {
                return candidate
            }
        }
        throw AppError.runtime(reason: LocalizedText.string("signing.error.installedAppNotFound", bundleID))
    }
}

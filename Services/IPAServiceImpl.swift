// IPAServiceImpl.swift — LiveStore Phase 2 Wave 3
//
// IPA 解析 / 打包 / 导出已签名 IPA 的实现。
// 解压只走 SecureArchive（S3），一切由 Bundle ID 派生的路径都先经
// BundleIDValidator 校验再做应用目录前缀断言（S4）。
// 已安装应用布局：应用目录/〈Bundle ID〉/App.app，与旧版落盘布局一致。

import Foundation
import SideSign

/// `IPAService` 的实现。
public final class IPAServiceImpl: IPAService, @unchecked Sendable {

    private let fileManager: FileManager
    private let appsDirectory: URL
    private let temporaryDirectory: URL

    /// - Parameters:
    ///   - appsDirectory: 已安装应用目录；nil 时用 App Group 容器下的 Apps，
    ///     无 App Group 时回落到 Application Support 下的 Apps。
    ///   - temporaryDirectory: 临时工作目录；nil 时用系统临时目录。
    ///   - fileManager: 文件管理器（默认共享实例）。
    public init(
        appsDirectory: URL? = nil,
        temporaryDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let appsDirectory {
            self.appsDirectory = appsDirectory
        } else if let groupURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) {
            self.appsDirectory = groupURL.appendingPathComponent("Apps", isDirectory: true)
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.appsDirectory = support.appendingPathComponent("Apps", isDirectory: true)
        }
        self.temporaryDirectory = temporaryDirectory ?? fileManager.temporaryDirectory
    }

    // MARK: - IPAService

    public func parseIPA(at ipaURL: URL) async throws -> IPAMetadata {
        guard fileManager.fileExists(atPath: ipaURL.path) else {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.fileNotFound", ipaURL.lastPathComponent))
        }
        let workDirectory = temporaryDirectory
            .appendingPathComponent("LiveStore-parse-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.createExtractDirectoryFailed", error.localizedDescription))
        }
        defer { try? fileManager.removeItem(at: workDirectory) }

        try await SecureArchive.extract(archiveURL: ipaURL, to: workDirectory)

        let payloadURL = workDirectory.appendingPathComponent("Payload", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: payloadURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.missingPayload", ipaURL.lastPathComponent))
        }
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(at: payloadURL, includingPropertiesForKeys: nil)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.listPayloadFailed", error.localizedDescription))
        }
        guard let appURL = contents.first(where: { $0.pathExtension == "app" }) else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.appBundleNotFound", ipaURL.lastPathComponent))
        }
        return try await parseAppBundle(at: appURL)
    }

    public func parseAppBundle(at appURL: URL) async throws -> IPAMetadata {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: appURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.appBundleMissing", appURL.lastPathComponent))
        }
        guard appURL.pathExtension == "app" else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.notAppBundle", appURL.lastPathComponent))
        }
        let infoPlist = try readInfoPlist(of: appURL)
        guard let bundleID = infoPlist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.missingBundleIdentifier"))
        }
        try BundleIDValidator.validate(bundleID)
        return IPAMetadata(
            bundleIdentifier: bundleID,
            displayName: infoPlist["CFBundleDisplayName"] as? String
                ?? infoPlist["CFBundleName"] as? String,
            version: infoPlist["CFBundleShortVersionString"] as? String,
            buildNumber: infoPlist["CFBundleVersion"] as? String,
            minimumOSVersion: infoPlist["MinimumOSVersion"] as? String
                ?? infoPlist["LSMinimumSystemVersion"] as? String,
            iconData: findIconData(in: appURL, infoPlist: infoPlist),
            entitlementsSummary: entitlementsSummary(in: appURL),
            appExtensionBundleIDs: appExtensionBundleIDs(in: appURL)
        )
    }

    public func createIPA(from appURL: URL) async throws -> URL {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: appURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.appBundleMissing", appURL.lastPathComponent))
        }
        guard appURL.pathExtension == "app" else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.notAppBundle", appURL.lastPathComponent))
        }
        do {
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("common.error.createTempDirectoryFailed", error.localizedDescription))
        }
        let outputURL = temporaryDirectory
            .appendingPathComponent("LiveStore-export-\(UUID().uuidString).ipa")
        let writer: Archive.Writer
        do {
            writer = try Archive.Writer.create(at: outputURL)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.createFileFailed", error.localizedDescription))
        }
        do {
            let appName = appURL.deletingPathExtension().lastPathComponent
            try addDirectoryRecursively(appURL, as: "Payload/\(appName).app", using: writer)
            try writer.close()
        } catch let error as AppError {
            try? fileManager.removeItem(at: outputURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw AppError.storage(reason: LocalizedText.string("ipa.error.packageFailed", error.localizedDescription))
        }
        return outputURL
    }

    public func exportSignedIPA(bundleID: String) async throws -> URL {
        let directory = try installedAppDirectory(for: bundleID)
        // 已安装布局：应用目录/〈Bundle ID〉/App.app；找不到时在该目录下
        // 直接搜索 *.app 兜底。
        let directURL = directory.appendingPathComponent("App.app", isDirectory: true)
        var isDirectory: ObjCBool = false
        let appURL: URL
        if fileManager.fileExists(atPath: directURL.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            appURL = directURL
        } else if let contents = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ), let found = contents.first(where: { $0.pathExtension == "app" }) {
            appURL = found
        } else {
            throw AppError.storage(reason: LocalizedText.string("ipa.error.installedAppNotFound", bundleID))
        }
        return try await createIPA(from: appURL)
    }

    // MARK: - 私有辅助

    /// 由 Bundle ID 派生的已安装应用目录，带应用目录前缀断言。
    private func installedAppDirectory(for bundleID: String) throws -> URL {
        let component = try BundleIDValidator.sanitizedPathComponent(for: bundleID)
        let basePath = appsDirectory.standardizedFileURL.path
        let directory = appsDirectory.appendingPathComponent(component, isDirectory: true)
        let standardized = directory.standardizedFileURL.path
        guard standardized == basePath || standardized.hasPrefix(basePath + "/") else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.installDirectoryEscapes"))
        }
        return directory
    }

    /// 读取 .app 包的 Info.plist。
    private func readInfoPlist(of appURL: URL) throws -> [String: Any] {
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppError.validation(reason: LocalizedText.string("ipa.error.readInfoPlistFailed", appURL.lastPathComponent))
        }
        return plist
    }

    /// 找应用图标（最佳努力；找不到时返回 nil，不伪造图标）。
    ///
    /// 先按 Info.plist 的 CFBundleIconFiles 逐名尝试 .png 与 @2x/@3x 变体，
    /// 再在包根目录取最大的 AppIcon*.png；Assets.car 内的图标需专用解析，
    /// 这里不展开，找不到即为 nil。
    private func findIconData(in appURL: URL, infoPlist: [String: Any]) -> Data? {
        if let icons = infoPlist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            for base in files {
                for suffix in ["", "@2x", "@3x"] {
                    let url = appURL.appendingPathComponent(base + suffix + ".png")
                    if let data = try? Data(contentsOf: url) {
                        return data
                    }
                }
                let url = appURL.appendingPathComponent(base)
                if let data = try? Data(contentsOf: url) {
                    return data
                }
            }
        }
        guard let contents = try? fileManager.contentsOfDirectory(at: appURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        var bestURL: URL?
        var bestSize = 0
        for url in contents where url.lastPathComponent.hasPrefix("AppIcon")
            && url.pathExtension.lowercased() == "png" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if bestURL == nil || size > bestSize {
                bestURL = url
                bestSize = size
            }
        }
        guard let bestURL else { return nil }
        return try? Data(contentsOf: bestURL)
    }

    /// Entitlements 摘要（最佳努力）：包内 .entitlements 文件与
    /// embedded.mobileprovision 内 Entitlements 字典的键集合。
    private func entitlementsSummary(in appURL: URL) -> [String] {
        var keys: [String] = []
        if let contents = try? fileManager.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil) {
            for url in contents where url.pathExtension == "entitlements" {
                if let data = try? Data(contentsOf: url),
                   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    keys.append(contentsOf: plist.keys)
                }
            }
        }
        let provisionURL = appURL.appendingPathComponent("embedded.mobileprovision")
        if let data = try? Data(contentsOf: provisionURL),
           let entitlements = extractEntitlements(fromProvisioningProfile: data) {
            keys.append(contentsOf: entitlements.keys)
        }
        return Array(Set(keys)).sorted()
    }

    /// 从描述文件（CMS 包裹的 plist）中提取 Entitlements 字典。
    private func extractEntitlements(fromProvisioningProfile data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(
                of: Data("</plist>".utf8),
                options: [],
                in: start.lowerBound..<data.endIndex
              ) else {
            return nil
        }
        let plistData = data[start.lowerBound..<end.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            return nil
        }
        return entitlements
    }

    /// 列出 PlugIns/*.appex 的 Bundle ID（最佳努力）。
    private func appExtensionBundleIDs(in appURL: URL) -> [String] {
        let pluginsURL = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard let contents = try? fileManager.contentsOfDirectory(at: pluginsURL, includingPropertiesForKeys: nil) else {
            return []
        }
        var ids: [String] = []
        for url in contents where url.pathExtension == "appex" {
            guard let plist = try? readInfoPlist(of: url),
                  let id = plist["CFBundleIdentifier"] as? String,
                  !id.isEmpty else {
                continue
            }
            ids.append(id)
        }
        return ids.sorted()
    }

    /// 递归把一个目录写进 IPA：根目录与各级子目录先写目录条目，
    /// 再写文件。符号链接由 Writer 无法直接表示：
    /// 指向目录的链接按目标目录内容展开，指向文件的链接按目标内容写为普通文件。
    private func addDirectoryRecursively(_ directoryURL: URL, as zipPath: String, using writer: Archive.Writer) throws {
        try writer.writeFile(path: zipPath + "/", data: nil, permissions: 0o755)
        let children = try fileManager.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        for url in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let entryPath = zipPath + "/" + url.lastPathComponent
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let resolved = url.resolvingSymlinksInPath()
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
                   isDirectory.boolValue {
                    try addDirectoryRecursively(resolved, as: entryPath, using: writer)
                } else {
                    try writer.addFile(at: url, pathInZip: entryPath)
                }
            } else if values.isDirectory == true {
                try addDirectoryRecursively(url, as: entryPath, using: writer)
            } else {
                try writer.addFile(at: url, pathInZip: entryPath)
            }
        }
    }
}

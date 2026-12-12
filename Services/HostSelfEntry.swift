// HostSelfEntry.swift — LiveStore 宿主自条目（ID 签列表）
//
// 宿主应用本身也是 ID 签名安装的应用：原版 SideStore 在
// My Apps 列表里自带一条自身条目，可刷新（自续签）、不可
// 删除 / 停用。此前 LiveStore 从未为宿主生成数据库记录：
// ID 签列表只读 InstalledApp 中 target == sideloaded 的行，
// 宿主不在其中；单刷宿主（快捷指令「刷新主应用」）因无
// 记录误走客人路径报「应用未找到」；全部刷新同样不含宿主。
//
// 本文件补齐自条目生成：从宿主 bundle 读名称 / 版本 /
// embedded.mobileprovision 到期日 / 扩展 Bundle ID，幂等
// 落一条 sideloaded 记录（与普通侧载应用同一张表、同一
// 刷新管线：取新描述文件 → 回环注入）。刷新成功后过期日
// 由 recordRefreshResult 推进，与普通条目一致；注入的新
// 描述文件不改 bundle 内的 embedded.mobileprovision，
// 故列表天数以数据库过期日为准，embedded 只作首次生成与
// 重装更新后的同步来源（只进不退；唯误存的证书到期日
// 超出描述文件有效期窗口时纠正回 embedded，见
// expirationToSync）。剩余天数一律按描述文件
// ExpirationDate 算，绝不用证书到期日（约 364 天）。

import Foundation

/// 宿主应用的自描述（自条目生成原料）。
public struct HostAppDescriptor: Sendable, Equatable {
    /// 宿主 Bundle ID（重签后的实际标识，刷新描述文件按它取）。
    public var bundleIdentifier: String
    /// 显示名称。
    public var name: String
    /// 版本号（未知为空串）。
    public var version: String
    /// 构建号 CFBundleVersion（未知为空串）。源更新判定
    /// 同版本靠它区分新旧。
    public var buildVersion: String
    /// embedded.mobileprovision 过期日（包内无描述文件时为 nil，
    /// 如模拟器构建；条目仍生成，天数如实未知）。
    public var profileExpirationDate: Date?
    /// embedded.mobileprovision 创建日（包内无描述文件
    /// 或无此字段时为 nil）。与过期日之差即描述文件
    /// 有效期长度，用于识别误存的证书到期日（见
    /// `expirationToSync`）。
    public var profileCreationDate: Date?
    /// 宿主扩展（PlugIns/*.appex）的 Bundle ID。
    public var extensionBundleIdentifiers: [String]
    /// 主包内嵌描述文件的 Bundle ID（application-identifier
    /// 去团队前缀；包内无描述文件时为 nil）。
    public var profileBundleIdentifier: String?
    /// 各扩展内嵌描述文件的 Bundle ID（扩展 ID → profile
    /// ID，去团队前缀；扩展无内嵌描述文件时不在表中）。
    /// 扩展模式识别的证据：与主 profile 相同 = 共用主
    /// profile（Keep App Extensions），与扩展自身 ID
    /// 相同 = 单独注册，缺失 = 无依据保守处理（见
    /// `ExtensionProfileMode.resolve` / `profileFetchTargets`）。
    public var extensionProfileBundleIdentifiers: [String: String]
    /// 宿主图标数据（包内无可读图标文件时为 nil，列表占位）。
    public var iconData: Data?

    public init(
        bundleIdentifier: String,
        name: String,
        version: String,
        buildVersion: String = "",
        profileExpirationDate: Date?,
        profileCreationDate: Date? = nil,
        extensionBundleIdentifiers: [String] = [],
        profileBundleIdentifier: String? = nil,
        extensionProfileBundleIdentifiers: [String: String] = [:],
        iconData: Data? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.buildVersion = buildVersion
        self.profileExpirationDate = profileExpirationDate
        self.profileCreationDate = profileCreationDate
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
        self.profileBundleIdentifier = profileBundleIdentifier
        self.extensionProfileBundleIdentifiers =
            extensionProfileBundleIdentifiers
        self.iconData = iconData
    }
}

/// 宿主自条目：描述读取 + 数据库记录幂等生成 / 同步。
public enum HostSelfEntry {

    /// 从宿主 bundle 读取自描述；无 Bundle ID 时返回 nil
    /// （此时不生成自条目，不伪造标识）。
    public static func currentDescriptor(bundle: Bundle = .main) -> HostAppDescriptor? {
        guard let bundleIdentifier = bundle.bundleIdentifier,
              !bundleIdentifier.isEmpty else {
            return nil
        }
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? bundleIdentifier
        let version = (info["CFBundleShortVersionString"] as? String) ?? ""
        let buildVersion = (info["CFBundleVersion"] as? String) ?? ""
        let embedded = embeddedProfileInfo(bundleURL: bundle.bundleURL)
        let extensions = extensionDescriptors(bundleURL: bundle.bundleURL)
        return HostAppDescriptor(
            bundleIdentifier: bundleIdentifier,
            name: name,
            version: version,
            buildVersion: buildVersion,
            profileExpirationDate: embedded?.expirationDate,
            profileCreationDate: embedded?.creationDate,
            extensionBundleIdentifiers: extensions.map(\.bundleIdentifier),
            profileBundleIdentifier: profileBundleIdentifier(
                applicationIdentifier: embedded?.applicationIdentifier
            ),
            extensionProfileBundleIdentifiers: Dictionary(
                uniqueKeysWithValues: extensions.compactMap { ext in
                    ext.profileBundleIdentifier.map {
                        (ext.bundleIdentifier, $0)
                    }
                }
            ),
            iconData: iconData(bundle: bundle, info: info)
        )
    }

    /// 某 Bundle ID 是否为宿主自身。
    public static func isHost(bundleID: String, descriptor: HostAppDescriptor?) -> Bool {
        guard let descriptor else { return false }
        return descriptor.bundleIdentifier == bundleID
    }

    /// 已有记录是否需要与 embedded 描述文件同步：仅当
    /// embedded 过期日晚于记录过期日（重装 / 更新宿主后
    /// 包内描述文件更新），或记录尚无过期日而 embedded 有。
    /// 刷新推进过的记录过期日更新时绝不回退——注入的新
    /// 描述文件不在 bundle 内，embedded 仍是安装时的旧证。
    public static func shouldSyncExpiration(
        existing: Date?,
        embedded: Date?
    ) -> Bool {
        guard let embedded else { return false }
        guard let existing else { return true }
        return embedded > existing
    }

    /// 本次 ensure 应把记录过期日同步成的值（nil =
    /// 不同步，保留记录现有值）：
    /// - 无记录过期日、或 embedded 更新（重装 / 更新
    ///   宿主）：同步 embedded；
    /// - 记录过期日晚于 embedded，但超出了「上次刷新
    ///   时间 + 描述文件有效期长度 + 2 天余量」：这不
    ///   可能是任何一张同口径描述文件的过期日，而是
    ///   旧版安装管线误存的证书到期日（免费账号
    ///   embedded 有效期约 7 天、误存值约 364 天后），
    ///   纠正回 embedded；
    /// - 其余（自刷新注入的新描述文件推进的过期日，
    ///   在有效期窗口内）：只进不退，保留。
    /// embedded 创建日未知时无法判定窗口，不纠正
    /// （宁可保留，也不误伤刷新推进值）。
    public static func expirationToSync(
        existing: Date?,
        refreshedDate: Date?,
        descriptor: HostAppDescriptor
    ) -> Date? {
        guard let embedded = descriptor.profileExpirationDate else {
            return nil
        }
        if shouldSyncExpiration(existing: existing, embedded: embedded) {
            return embedded
        }
        guard let existing,
              let refreshedDate,
              let creation = descriptor.profileCreationDate else {
            return nil
        }
        let validity = embedded.timeIntervalSince(creation)
        guard validity > 0 else { return nil }
        let latestPlausible = refreshedDate
            .addingTimeInterval(validity + 2 * 24 * 3600)
        return existing > latestPlausible ? embedded : nil
    }

    /// 幂等确保宿主自条目记录存在并处于活动侧载状态，
    /// 返回可直接进刷新批次的记录（扩展 ID 以 bundle 实读
    /// 为准叠加，数据库无扩展行时也不丢扩展刷新）。
    ///
    /// - 无记录：以 embedded 过期日 / 名称 / 版本 / 图标新建。
    /// - 有记录：embedded 更新时同步过期日与名称 / 版本；
    ///   被停用过则重新启用（自条目不可停用，原版语义）；
    ///   target 不是 sideloaded 时纠正（宿主只可能是侧载）。
    /// - descriptor 为 nil：返回 nil，调用方按无自条目处理。
    public static func ensureRecord(
        database: DatabaseStack,
        descriptor: HostAppDescriptor?
    ) async throws -> InstalledAppRecord? {
        guard let descriptor else { return nil }
        let existing = try await database.installedAppRecord(
            bundleID: descriptor.bundleIdentifier
        )
        // 同步值：embedded 更新时推进；误存证书到期日
        // （超出描述文件有效期窗口）时纠正回 embedded；
        // 自刷新推进值只进不退（见 expirationToSync）。
        let syncExpiration = expirationToSync(
            existing: existing?.expirationDate,
            refreshedDate: existing?.refreshedDate,
            descriptor: descriptor
        )
        let needsUpsert = existing == nil
            || existing?.target != InstallationTarget.sideloaded.rawValue
            || syncExpiration != nil
        if needsUpsert {
            try await database.recordInstallation(InstallationRecord(
                taskIdentifier: UUID().uuidString,
                bundleIdentifier: descriptor.bundleIdentifier,
                target: .sideloaded,
                installedAt: Date(),
                // 纠正 target 时若不同步过期日，传 nil 保留
                // 记录现有过期日（recordInstallation 不覆盖）。
                profileExpirationDate: syncExpiration,
                appName: descriptor.name,
                appVersion: descriptor.version.isEmpty ? nil : descriptor.version,
                appBuildVersion: descriptor.buildVersion.isEmpty
                    ? nil : descriptor.buildVersion,
                iconData: descriptor.iconData
            ))
        }
        if let existing, !existing.isActive {
            _ = try await database.setAppActive(
                bundleID: descriptor.bundleIdentifier, active: true
            )
        }
        guard var record = try await database.installedAppRecord(
            bundleID: descriptor.bundleIdentifier
        ) else {
            return nil
        }
        record.extensionBundleIdentifiers = descriptor.extensionBundleIdentifiers
        return record
    }

    /// 刷新时要取描述文件的目标列表（首项为主应用，其余
    /// 为带模式的扩展，与管线层 `ProfileFetchPlanner`
    /// 的决策输入一致；应用内刷新与快捷指令共用）。
    ///
    /// 宿主自条目按包内证据识别模式：侧载时选 Keep App
    /// Extensions（共用主 profile）则扩展内嵌 profile
    /// 与主相同，刷新只取主 profile、不单独注册扩展
    /// App ID 占名额；选单独注册则扩展内嵌 profile 是
    /// 自己的，逐个取。扩展无内嵌 profile（证据缺失）
    /// 记 unknown，管线层只复用门户已注册、绝不新建。
    /// 普通侧载应用的已安装包不在本地沙盒、读不到内嵌
    /// profile，一律 unknown：安装时单独注册过的扩展
    /// App ID 已在门户，刷新复用下载；共用 / 未注册的
    /// 不新建、不占额度。
    public static func profileFetchTargets(
        record: InstalledAppRecord,
        descriptor: HostAppDescriptor?
    ) -> [ProvisioningProfileFetchTarget] {
        let isHostRecord = isHost(
            bundleID: record.bundleIdentifier, descriptor: descriptor
        )
        var extensionIDs = record.extensionBundleIdentifiers
        if isHostRecord, extensionIDs.isEmpty, let descriptor {
            extensionIDs = descriptor.extensionBundleIdentifiers
        }
        let targets = extensionIDs.map { extensionID in
            let mode: ExtensionProfileMode
            if isHostRecord, let descriptor {
                mode = ExtensionProfileMode.resolve(
                    mainBundleIdentifier: descriptor.bundleIdentifier,
                    mainProfileBundleIdentifier:
                        descriptor.profileBundleIdentifier,
                    extensionBundleIdentifier: extensionID,
                    extensionProfileBundleIdentifier:
                        descriptor.extensionProfileBundleIdentifiers[extensionID]
                )
            } else {
                mode = .unknown
            }
            return ProvisioningProfileFetchTarget.appExtension(
                extensionID, mode: mode
            )
        }
        return [.mainApp(record.bundleIdentifier)] + targets
    }

    /// 把宿主扩展 ID 叠加到批次记录上（全部刷新时宿主行
    /// 来自 activeSideloadedApps，扩展行可能为空）。
    public static func overlayingHostExtensions(
        _ records: [InstalledAppRecord],
        descriptor: HostAppDescriptor?
    ) -> [InstalledAppRecord] {
        guard let descriptor, !descriptor.extensionBundleIdentifiers.isEmpty else {
            return records
        }
        return records.map { record in
            guard record.bundleIdentifier == descriptor.bundleIdentifier else {
                return record
            }
            var record = record
            record.extensionBundleIdentifiers = descriptor.extensionBundleIdentifiers
            return record
        }
    }

    // MARK: - bundle 实读

    /// embedded.mobileprovision 解析结果（过期日 +
    /// 创建日）；缺失 / 解析不出为 nil。
    static func embeddedProfileInfo(
        bundleURL: URL
    ) -> ProvisioningProfileInfo? {
        let profileURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: profileURL) else { return nil }
        return ProvisioningProfileInfo.parse(data: data)
    }

    /// 一个宿主扩展的实读结果（ID + 内嵌 profile ID）。
    struct ExtensionDescriptor {
        var bundleIdentifier: String
        var profileBundleIdentifier: String?
    }

    /// PlugIns 下各 .appex 的 CFBundleIdentifier 与其内嵌
    /// 描述文件的 Bundle ID（按 ID 排序去重）。内嵌
    /// profile 缺失 / 解析不出时 profile ID 为 nil，
    /// 模式识别按无依据保守处理，不伪造。
    static func extensionDescriptors(
        bundleURL: URL
    ) -> [ExtensionDescriptor] {
        let plugInsURL = bundleURL.appendingPathComponent("PlugIns", isDirectory: true)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: plugInsURL, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        var descriptors: [ExtensionDescriptor] = []
        for candidate in contents where candidate.pathExtension.lowercased() == "appex" {
            let info = NSDictionary(
                contentsOf: candidate.appendingPathComponent("Info.plist")
            ) as? [String: Any] ?? [:]
            guard let identifier = info["CFBundleIdentifier"] as? String,
                  !identifier.isEmpty,
                  !descriptors.contains(where: {
                      $0.bundleIdentifier == identifier
                  })
            else { continue }
            let embedded = embeddedProfileInfo(bundleURL: candidate)
            descriptors.append(ExtensionDescriptor(
                bundleIdentifier: identifier,
                profileBundleIdentifier: profileBundleIdentifier(
                    applicationIdentifier: embedded?.applicationIdentifier
                )
            ))
        }
        return descriptors.sorted {
            $0.bundleIdentifier < $1.bundleIdentifier
        }
    }

    /// application-identifier（`团队ID.BundleID`）去掉
    /// 团队前缀段；无点号 / 为空时 nil。
    static func profileBundleIdentifier(
        applicationIdentifier: String?
    ) -> String? {
        guard let applicationIdentifier,
              let dot = applicationIdentifier.firstIndex(of: ".")
        else { return nil }
        let bundleID = String(
            applicationIdentifier[applicationIdentifier.index(after: dot)...]
        )
        return bundleID.isEmpty ? nil : bundleID
    }

    /// 主图标文件数据：CFBundleIcons → CFBundlePrimaryIcon →
    /// CFBundleIconFiles，逐个试 @3x / @2x / 原名 png。
    static func iconData(bundle: Bundle, info: [String: Any]) -> Data? {
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = (primary?["CFBundleIconFiles"] as? [String]) ?? []
        for file in files.reversed() {
            for suffix in ["@3x", "@2x", ""] {
                let name = file.hasSuffix(".png")
                    ? String(file.dropLast(4)) + suffix + ".png"
                    : file + suffix + ".png"
                let url = bundle.bundleURL.appendingPathComponent(name)
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    return data
                }
            }
        }
        return nil
    }
}

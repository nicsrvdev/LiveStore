// SourceManagerStore.swift — LiveStore Phase 7 Wave 4b（P1 源服务）
//
// 源管理模型 + Store 协议 + 自身 feed 白名单（P2-9）。
//
// 官方源与自身 nightly feed（base 核实，LiveStore-rename 只读参考）：
// - 官方源 = base `Source.altStoreSourceURL`，即 LiveStore 自身
//   apps_ss_lc.json（nicsrvdev/LiveStore release 1.0）；base 中该源
//   不可删除（SourcesViewController 无删除动作、AppManager.remove
//   对 altStoreIdentifier 抛 forbidden），本实现同规则。
// - 自身 nightly feed = base `AppConstants.Sources
//   .liveStoreNightlyFeedURL`（release nightly 的 apps_nightly.json）。
// 两者同列 `ownFeedURLs` 白名单：外来 feed 清理永不触碰自身 feed
// （P2-9 footgun 预防，清理逻辑与白名单同处定义，单测钉死
// own ∩ foreign = ∅）。
//
// 源标识 = 规范化 URL（base `URL.normalized()` /
// `Source.sourceID(from:)` 语义：忽略 scheme、去 www.、小写、
// 去尾斜杠、非默认端口保留、丢 query/fragment）。
//
// 对应 FEATURE_INVENTORY §6 SourceManager 全部行（源列表 / 添加 /
// 删除 / 详情 / 抓取刷新 / 更新检测 / 新闻流数据随源解析保留）。

import Combine
import Foundation

/// LiveStore 自身 feed 常量与白名单（P2-9）。
public enum LiveStoreFeeds {

    /// 官方源 URL（base `Source.altStoreSourceURL`）：LiveStore
    /// 自身 apps_ss_lc.json，列 LiveStore 本体，更新检查据此匹配。
    public static let officialSourceURL = URL(
        string: "https://github.com/nicsrvdev/LiveStore/releases/download/1.0/apps_ss_lc.json"
    )!

    /// 自身 nightly feed URL（base `AppConstants.Sources
    /// .liveStoreNightlyFeedURL`）。
    public static let nightlyFeedURL = URL(
        string: "https://github.com/nicsrvdev/LiveStore/releases/download/nightly/apps_nightly.json"
    )!

    /// 自身 feed 白名单：官方源 + nightly feed。外来 feed 清理
    /// （`foreignFeedURLs(in:)` / Store 的清理动作）永不删除
    /// 其中任何一条，即使它们以等价写法（http / www. / 尾斜杠 /
    /// 大小写）出现在候选列表里。
    public static let ownFeedURLs: [URL] = [officialSourceURL, nightlyFeedURL]

    /// 白名单的规范化标识集合。
    public static var ownFeedIdentifiers: Set<String> {
        Set(ownFeedURLs.compactMap { SourceIdentifier.normalized($0) })
    }

    /// 某 URL 是否为自身 feed（按规范化标识比对）。
    public static func isOwnFeed(_ url: URL) -> Bool {
        guard let identifier = SourceIdentifier.normalized(url) else { return false }
        return ownFeedIdentifiers.contains(identifier)
    }

    /// 某源标识是否为自身 feed。
    public static func isOwnFeed(identifier: String) -> Bool {
        ownFeedIdentifiers.contains(identifier)
    }

    /// 从候选 URL 中挑出外来 feed（可清理对象）：自身 feed
    /// 一律排除——own ∩ foreign = ∅ 由构造保证，单测钉死。
    /// 无法规范化的 URL 不算外来（不误删无法识别的条目）。
    public static func foreignFeedURLs(in candidates: [URL]) -> [URL] {
        candidates.filter { url in
            guard let identifier = SourceIdentifier.normalized(url) else { return false }
            return !ownFeedIdentifiers.contains(identifier)
        }
    }
}

/// 源标识规范化（base `URL.normalized()` 语义）。
public enum SourceIdentifier {

    /// 规范化 URL 为源标识；无 host 时返回 nil。
    public static func normalized(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return nil
        }
        if components.scheme == nil && components.host == nil {
            guard let updated = URLComponents(string: "https://" + url.absoluteString) else {
                return nil
            }
            components = updated
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        var normalized = host
        if let port = components.port, port != 80 && port != 443 {
            normalized += ":\(port)"
        }
        var path = components.path
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        normalized += path
        normalized = normalized.lowercased()
        if normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        if normalized.hasPrefix("www.") {
            normalized.removeFirst(4)
        }
        return normalized
    }

    /// 解析用户输入的源地址：无 scheme 时补 https://（base
    /// AddSource 行为）；只接受 http/https 且有 host。
    public static func parseUserInput(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate: URL?
        if trimmed.contains("://") {
            candidate = URL(string: trimmed)
        } else {
            candidate = URL(string: "https://" + trimmed)
        }
        guard let url = candidate,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              normalized(url) != nil
        else { return nil }
        return url
    }
}

/// 源内一个应用版本（AltSource `versions[]` / 旧格式顶层
/// version+downloadURL 归一后的形态）。
public struct SourceAppVersion: Sendable, Equatable, Codable {
    public var version: String
    public var buildVersion: String?
    public var date: Date?
    public var localizedDescription: String?
    public var downloadURL: URL
    public var size: Int64?
    public var sha256: String?
    public var minOSVersion: String?
    public var maxOSVersion: String?
    /// 通道（releaseChannels 的 track 名，如 nightly / stable；
    /// 无通道信息为 nil，按 stable 处理）。
    public var channel: String?

    public init(
        version: String,
        buildVersion: String? = nil,
        date: Date? = nil,
        localizedDescription: String? = nil,
        downloadURL: URL,
        size: Int64? = nil,
        sha256: String? = nil,
        minOSVersion: String? = nil,
        maxOSVersion: String? = nil,
        channel: String? = nil
    ) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.localizedDescription = localizedDescription
        self.downloadURL = downloadURL
        self.size = size
        self.sha256 = sha256
        self.minOSVersion = minOSVersion
        self.maxOSVersion = maxOSVersion
        self.channel = channel
    }
}

/// 源内一个应用（AltSource `apps[]` 一行，容错解析后形态）。
public struct SourceApp: Sendable, Equatable, Codable, Identifiable {
    public var name: String
    public var bundleIdentifier: String
    public var developerName: String?
    public var subtitle: String?
    public var localizedDescription: String?
    public var iconURL: URL?
    public var screenshotURLs: [URL]
    public var tintColorHex: String?
    public var category: String?
    /// 全部版本（源内顺序，首个为源宣称的最新版）。
    public var versions: [SourceAppVersion]

    public var id: String { bundleIdentifier }

    public init(
        name: String,
        bundleIdentifier: String,
        developerName: String? = nil,
        subtitle: String? = nil,
        localizedDescription: String? = nil,
        iconURL: URL? = nil,
        screenshotURLs: [URL] = [],
        tintColorHex: String? = nil,
        category: String? = nil,
        versions: [SourceAppVersion] = []
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.screenshotURLs = screenshotURLs
        self.tintColorHex = tintColorHex
        self.category = category
        self.versions = versions
    }

    /// 按 Beta 通道设置挑「最新可用版本」（base StoreApp
    /// betaReleases 语义）：Beta 开且所选通道有版本、且其
    /// 版本 ≥ stable 最新版时用通道版，否则用 stable 版；
    /// 无通道标注的版本按 stable 计。无任何版本为 nil。
    public func latestVersion(
        betaUpdatesEnabled: Bool,
        betaTrack: String
    ) -> SourceAppVersion? {
        let stable = versions.first { ($0.channel ?? "stable") == "stable" }
        guard betaUpdatesEnabled else { return stable ?? versions.first }
        let track = betaTrack.lowercased()
        guard let beta = versions.first(where: { $0.channel?.lowercased() == track })
        else { return stable ?? versions.first }
        guard let stable else { return beta }
        return VersionComparison.compare(beta.version, stable.version) == .orderedAscending
            ? stable
            : beta
    }
}

/// 源新闻条目（AltSource `news[]`，随源解析保留供展示）。
public struct SourceNewsItem: Sendable, Equatable, Codable, Identifiable {
    public var title: String
    public var identifier: String
    public var caption: String?
    public var date: Date?
    public var imageURL: URL?
    public var appBundleIdentifier: String?
    public var url: URL?

    public var id: String { identifier }

    public init(
        title: String,
        identifier: String,
        caption: String? = nil,
        date: Date? = nil,
        imageURL: URL? = nil,
        appBundleIdentifier: String? = nil,
        url: URL? = nil
    ) {
        self.title = title
        self.identifier = identifier
        self.caption = caption
        self.date = date
        self.imageURL = imageURL
        self.appBundleIdentifier = appBundleIdentifier
        self.url = url
    }
}

/// 一个已添加的软件源（含最近一次成功抓取的应用列表缓存）。
public struct SourceRecord: Sendable, Equatable, Codable, Identifiable {
    /// 源标识（规范化 URL）。
    public var id: String
    /// 抓取地址（用户添加时的 URL；官方源为官方 feed URL）。
    public var sourceURL: URL
    public var name: String
    public var subtitle: String?
    public var localizedDescription: String?
    public var iconURL: URL?
    public var headerImageURL: URL?
    public var websiteURL: URL?
    public var tintColorHex: String?
    public var apps: [SourceApp]
    public var news: [SourceNewsItem]
    public var featuredAppBundleIdentifiers: [String]
    /// 最近一次成功抓取时间；从未成功为 nil（种子行初始态）。
    public var lastRefreshedAt: Date?
    /// 最近一次抓取失败的诚实错误文案；成功后清空。
    public var lastRefreshError: String?

    public init(
        id: String,
        sourceURL: URL,
        name: String,
        subtitle: String? = nil,
        localizedDescription: String? = nil,
        iconURL: URL? = nil,
        headerImageURL: URL? = nil,
        websiteURL: URL? = nil,
        tintColorHex: String? = nil,
        apps: [SourceApp] = [],
        news: [SourceNewsItem] = [],
        featuredAppBundleIdentifiers: [String] = [],
        lastRefreshedAt: Date? = nil,
        lastRefreshError: String? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.name = name
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.headerImageURL = headerImageURL
        self.websiteURL = websiteURL
        self.tintColorHex = tintColorHex
        self.apps = apps
        self.news = news
        self.featuredAppBundleIdentifiers = featuredAppBundleIdentifiers
        self.lastRefreshedAt = lastRefreshedAt
        self.lastRefreshError = lastRefreshError
    }

    /// 是否官方源（不可删除，与 base 一致）。
    public var isOfficial: Bool {
        id == SourceIdentifier.normalized(LiveStoreFeeds.officialSourceURL)
    }

    /// 是否自身 feed（官方源或 nightly feed，清理免疫）。
    public var isOwnFeed: Bool {
        LiveStoreFeeds.isOwnFeed(identifier: id)
    }

    /// 官方源种子行：首次启动即存在（base makeAltStoreSource
    /// 占位名 "LiveStore"，首次刷新被 feed 自身名称替换）。
    public static func officialSeed() -> SourceRecord {
        SourceRecord(
            id: SourceIdentifier.normalized(LiveStoreFeeds.officialSourceURL)
                ?? LiveStoreFeeds.officialSourceURL.absoluteString,
            sourceURL: LiveStoreFeeds.officialSourceURL,
            name: "LiveStore"
        )
    }
}

/// 源行（只读展示模型）。
public struct SourceRow: Sendable, Equatable, Identifiable {
    /// 源标识（规范化 URL）。
    public var id: String
    /// 源名称。
    public var name: String
    /// 该源内应用数量。
    public var appCount: Int
    /// 抓取地址。
    public var sourceURL: URL?
    public var subtitle: String?
    public var iconURL: URL?
    /// 是否官方源（UI 不给删除入口）。
    public var isOfficial: Bool
    public var lastRefreshedAt: Date?
    /// 最近一次抓取失败文案（诚实展示，不藏失败）。
    public var lastRefreshError: String?

    public init(
        id: String,
        name: String,
        appCount: Int = 0,
        sourceURL: URL? = nil,
        subtitle: String? = nil,
        iconURL: URL? = nil,
        isOfficial: Bool = false,
        lastRefreshedAt: Date? = nil,
        lastRefreshError: String? = nil
    ) {
        self.id = id
        self.name = name
        self.appCount = appCount
        self.sourceURL = sourceURL
        self.subtitle = subtitle
        self.iconURL = iconURL
        self.isOfficial = isOfficial
        self.lastRefreshedAt = lastRefreshedAt
        self.lastRefreshError = lastRefreshError
    }

    public init(record: SourceRecord) {
        self.init(
            id: record.id,
            name: record.name,
            appCount: record.apps.count,
            sourceURL: record.sourceURL,
            subtitle: record.subtitle,
            iconURL: record.iconURL ?? record.apps.first?.iconURL,
            isOfficial: record.isOfficial,
            lastRefreshedAt: record.lastRefreshedAt,
            lastRefreshError: record.lastRefreshError
        )
    }
}

/// 一条可用更新（已装应用 vs 源最新版本；MyApps「更新」分区
/// 与源详情更新徽章共用同一判定结果）。
public struct SourceAppUpdate: Sendable, Equatable, Identifiable {
    /// 源内应用 Bundle ID（原始 ID）。
    public var bundleIdentifier: String
    /// 命中更新的已装记录 Bundle ID（重签记录与原始 ID
    /// 不同时首页客人卡按它匹配）；检测器组装时写入，
    /// 手工构造可缺省。
    public var installedBundleIdentifier: String?
    /// 命中更新的已装记录安装目标（guest / sideloaded）；
    /// 检测器组装时写入，手工构造 / 旧数据可缺省为 nil
    ///（未知目标不进侧载页更新区，见 `isSideloaded`）。
    public var installedTarget: InstallationTarget?
    public var appName: String
    public var installedVersion: String
    public var latestVersion: String
    public var downloadURL: URL
    public var sourceID: String
    public var sourceName: String
    public var iconURL: URL?
    public var versionDate: Date?
    public var versionDescription: String?

    /// 同一源应用可同时有客人版与侧载版两条更新，
    /// id 须带目标与已装记录 ID 区分，避免列表行冲突。
    public var id: String {
        [
            bundleIdentifier,
            installedTarget?.rawValue ?? "",
            installedBundleIdentifier ?? "",
        ].joined(separator: "|")
    }

    /// 是否侧载安装的更新（侧载页更新区只显示这类；
    /// 客人更新在首页图标 / 源页显示，未知目标不冒充侧载）。
    public var isSideloaded: Bool { installedTarget == .sideloaded }

    public init(
        bundleIdentifier: String,
        installedBundleIdentifier: String? = nil,
        installedTarget: InstallationTarget? = nil,
        appName: String,
        installedVersion: String,
        latestVersion: String,
        downloadURL: URL,
        sourceID: String,
        sourceName: String,
        iconURL: URL? = nil,
        versionDate: Date? = nil,
        versionDescription: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.installedBundleIdentifier = installedBundleIdentifier
        self.installedTarget = installedTarget
        self.appName = appName
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.downloadURL = downloadURL
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.iconURL = iconURL
        self.versionDate = versionDate
        self.versionDescription = versionDescription
    }
}

/// 已装应用的版本投影（更新检测输入；由数据库 InstalledApp
/// 的 bundleIdentifier / originalBundleIdentifier /
/// resignedBundleIdentifier / target / version 组装）。
public struct InstalledAppVersion: Sendable, Equatable {
    /// 已装记录 Bundle ID：客人版为原始 ID，侧载版通常为
    /// 重签 ID（原始 ID + "." + 10 位团队 ID）。
    public var bundleIdentifier: String
    /// 原始 Bundle ID（记录携带时为权威映射；现行落盘
    /// 路径未写此列，多数记录为 nil，靠剥团队后缀匹配）。
    public var originalBundleIdentifier: String?
    /// 重签 Bundle ID（记录单独携带时参与匹配）。
    public var resignedBundleIdentifier: String?
    /// 安装目标（guest / sideloaded）；未知为 nil。
    public var target: InstallationTarget?
    public var version: String
    /// 已装构建号（记录 buildNumber；宿主自身取运行中
    /// bundle 的 CFBundleVersion）。版本号相同时靠它
    /// 判更新；未知为 nil（不判同版本更新）。
    public var buildVersion: String?

    public init(
        bundleIdentifier: String,
        originalBundleIdentifier: String? = nil,
        resignedBundleIdentifier: String? = nil,
        target: InstallationTarget? = nil,
        version: String,
        buildVersion: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.originalBundleIdentifier = originalBundleIdentifier
        self.resignedBundleIdentifier = resignedBundleIdentifier
        self.target = target
        self.version = version
        self.buildVersion = buildVersion
    }
}

/// 源应用与已装记录的 Bundle ID 匹配纯判定。
///
/// 源内 ID 是原始 ID；客人记录 ID 即原始 ID，侧载记录 ID
/// 是重签 ID（原始 ID + "." + 团队 ID，见
/// `ResignedAppIDResolver`），且原始 ID 列现行落盘未写，
/// 只做精确相等会让侧载应用永远匹配不到源更新。匹配
/// 规则（全部大小写不敏感）：
/// - 记录携带原始 ID 时以它为权威映射（精确相等，或它
///   本身带团队后缀时剥后缀相等），不再看记录 ID；
/// - 否则记录 ID / 重签 ID 精确相等为强匹配；
/// - 记录 ID 恰为源 ID + "." + 单个 10 位字母数字团队
///   后缀为弱匹配（剥后缀）。后缀含点（重签扩展形态
///   `原始.TEAMID.widget`）、长度非 10、含非字母数字，
///   或是已知扩展后缀（如 10 位的 `livewidget`）都不剥，
///   扩展 ID 不误匹配主应用。强匹配存在时弱匹配让位
///   （原始 ID 末段恰为 10 位的另一应用不被误认）。
public enum SourceBundleIDMatcher {

    /// 匹配强度：强（原始 / 精确）胜弱（剥团队后缀）。
    public enum MatchQuality: Sendable, Equatable, Comparable {
        case teamSuffixStripped
        case exact

        public static func < (lhs: MatchQuality, rhs: MatchQuality) -> Bool {
            lhs == .teamSuffixStripped && rhs == .exact
        }
    }

    /// 已知扩展后缀（小写）：即使恰为 10 位也不当团队 ID
    /// 剥（与自装判定同一口径，见 `SelfInstallDetection`）。
    private static let knownExtensionSuffixes: Set<String> = [
        "liveprocess", "livestorewidget", "widget", "widgets",
        "livewidget", "intents", "intent", "share",
        "shareextension", "notificationservice",
        "notificationcontent", "messages", "stickers",
        "watchkitapp", "watchapp", "complication",
        "fileprovider", "networkextension", "tunnel",
        "broadcast", "clip", "appclip", "tests", "uitests",
        "extension", "appex",
    ]

    /// 已装记录与源应用 ID 的匹配强度；不匹配为 nil。
    public static func matchQuality(
        installed: InstalledAppVersion,
        sourceBundleIdentifier: String
    ) -> MatchQuality? {
        let source = normalized(sourceBundleIdentifier)
        guard isWellFormed(source) else { return nil }
        if let original = installed.originalBundleIdentifier
            .map(normalized), !original.isEmpty {
            // 原始 ID 为权威映射：只认它（精确或剥其
            // 团队后缀），记录 ID 与源 ID 形似也不认。
            return quality(of: original, against: source)
        }
        let candidates = [
            installed.bundleIdentifier,
            installed.resignedBundleIdentifier,
        ].compactMap { $0 }.map(normalized).filter { !$0.isEmpty }
        return candidates
            .compactMap { quality(of: $0, against: source) }
            .max()
    }

    /// 是否匹配（不区分强度）。
    public static func matches(
        installed: InstalledAppVersion,
        sourceBundleIdentifier: String
    ) -> Bool {
        matchQuality(
            installed: installed,
            sourceBundleIdentifier: sourceBundleIdentifier
        ) != nil
    }

    /// 单个候选 ID 对源 ID 的匹配强度。
    private static func quality(
        of candidate: String,
        against source: String
    ) -> MatchQuality? {
        guard isWellFormed(candidate) else { return nil }
        if candidate == source { return .exact }
        let prefix = source + "."
        guard candidate.hasPrefix(prefix) else { return nil }
        let suffix = String(candidate.dropFirst(prefix.count))
        guard isTeamSuffix(suffix) else { return nil }
        return .teamSuffixStripped
    }

    /// 团队后缀形态：单个组件、恰 10 位 ASCII 字母数字、
    /// 非已知扩展后缀。
    private static func isTeamSuffix(_ suffix: String) -> Bool {
        guard suffix.count == 10,
              !suffix.contains("."),
              !knownExtensionSuffixes.contains(suffix)
        else { return false }
        return suffix.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
        }
    }

    private static func normalized(_ bundleIdentifier: String) -> String {
        bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// ID 基本形态：含点、无空组件（无首尾点 / 双点）。
    private static func isWellFormed(_ bundleIdentifier: String) -> Bool {
        guard bundleIdentifier.contains(".") else { return false }
        return bundleIdentifier
            .split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty }
    }
}

/// 版本号比较（点分数字段为主，非数字后缀按字符串比；
/// 空版本视为最低，绝不把未知版本判成有更新）。
public enum VersionComparison {

    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.trimmingCharacters(in: .whitespaces)
        let right = rhs.trimmingCharacters(in: .whitespaces)
        if left.isEmpty && right.isEmpty { return .orderedSame }
        if left.isEmpty { return .orderedAscending }
        if right.isEmpty { return .orderedDescending }
        let leftParts = left.split(separator: ".", omittingEmptySubsequences: false)
        let rightParts = right.split(separator: ".", omittingEmptySubsequences: false)
        for index in 0..<max(leftParts.count, rightParts.count) {
            let leftPart = index < leftParts.count ? String(leftParts[index]) : "0"
            let rightPart = index < rightParts.count ? String(rightParts[index]) : "0"
            let leftDigits = leftPart.prefix(while: { $0.isNumber })
            let rightDigits = rightPart.prefix(while: { $0.isNumber })
            if let leftNumber = Int(leftDigits), let rightNumber = Int(rightDigits) {
                if leftNumber != rightNumber {
                    return leftNumber < rightNumber ? .orderedAscending : .orderedDescending
                }
                // 数字段相等时再比后缀（如 1.0beta < 1.0）。
                let leftSuffix = String(leftPart.dropFirst(leftDigits.count))
                let rightSuffix = String(rightPart.dropFirst(rightDigits.count))
                if leftSuffix != rightSuffix {
                    if leftSuffix.isEmpty { return .orderedDescending }
                    if rightSuffix.isEmpty { return .orderedAscending }
                    return leftSuffix < rightSuffix ? .orderedAscending : .orderedDescending
                }
            } else if leftPart != rightPart {
                return leftPart < rightPart ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    /// 源版本是否严格新于已装版本（已装版本为空/未知不判更新）。
    public static func isUpdate(installed: String, latest: String) -> Bool {
        guard !installed.trimmingCharacters(in: .whitespaces).isEmpty,
              !latest.trimmingCharacters(in: .whitespaces).isEmpty
        else { return false }
        return compare(latest, installed) == .orderedDescending
    }

    /// 带构建号的更新判定：版本号新即更新；版本号相同
    /// 时构建号严格大才算更新（如 1.0 (42) → 1.0 (43)，
    /// 此前只比版本号，同版本新构建永远判不出更新，
    /// 真机 2026-12-12）。任一构建号未知时同版本不判
    /// 更新（不把未知当新）。
    public static func isUpdate(
        installed: String,
        installedBuild: String?,
        latest: String,
        latestBuild: String?
    ) -> Bool {
        if isUpdate(installed: installed, latest: latest) {
            return true
        }
        guard compare(latest, installed) == .orderedSame,
              let installedBuild = installedBuild?
                .trimmingCharacters(in: .whitespaces),
              !installedBuild.isEmpty,
              let latestBuild = latestBuild?
                .trimmingCharacters(in: .whitespaces),
              !latestBuild.isEmpty
        else { return false }
        return compare(latestBuild, installedBuild) == .orderedDescending
    }
}

/// 更新检测纯判定：已装应用 × 全部源应用 → 可用更新列表。
/// 同一已装应用多源都有时取版本最高者（同版取先出现者）；
/// 同一源应用的客人版与侧载版是两条独立更新（各自版本
/// 判定、各自展示面），不互相覆盖。
public enum SourceUpdateDetector {

    public static func updates(
        installed: [InstalledAppVersion],
        sources: [SourceRecord],
        betaUpdatesEnabled: Bool,
        betaTrack: String
    ) -> [SourceAppUpdate] {
        // key = 源应用 ID（小写）+ 安装目标：客人 / 侧载
        // 分开去重；目标未知时按已装记录 ID 分开，不合并
        // 两条来历不明的记录。
        var bestByKey: [String: SourceAppUpdate] = [:]
        for app in installed {
            // 先收全部匹配再按强度过滤：有强匹配（原始 /
            // 精确）时丢弃剥后缀的弱匹配，避免原始 ID
            // 末段恰为 10 位的应用被误认成另一源应用。
            var matches: [(
                quality: SourceBundleIDMatcher.MatchQuality,
                source: SourceRecord,
                sourceApp: SourceApp
            )] = []
            for source in sources {
                for sourceApp in source.apps {
                    guard let quality = SourceBundleIDMatcher
                        .matchQuality(
                            installed: app,
                            sourceBundleIdentifier:
                                sourceApp.bundleIdentifier
                        )
                    else { continue }
                    matches.append((quality, source, sourceApp))
                }
            }
            guard let bestQuality = matches.map({ $0.quality }).max()
            else { continue }
            for match in matches where match.quality == bestQuality {
                let sourceApp = match.sourceApp
                guard let latest = sourceApp.latestVersion(
                    betaUpdatesEnabled: betaUpdatesEnabled,
                    betaTrack: betaTrack
                ), VersionComparison.isUpdate(
                    installed: app.version,
                    installedBuild: app.buildVersion,
                    latest: latest.version,
                    latestBuild: latest.buildVersion
                ) else { continue }
                let update = SourceAppUpdate(
                    bundleIdentifier: sourceApp.bundleIdentifier,
                    installedBundleIdentifier: app.bundleIdentifier,
                    installedTarget: app.target,
                    appName: sourceApp.name,
                    installedVersion: app.version,
                    latestVersion: latest.version,
                    downloadURL: latest.downloadURL,
                    sourceID: match.source.id,
                    sourceName: match.source.name,
                    iconURL: sourceApp.iconURL,
                    versionDate: latest.date,
                    versionDescription: latest.localizedDescription
                )
                let key = [
                    sourceApp.bundleIdentifier.lowercased(),
                    app.target?.rawValue
                        ?? app.bundleIdentifier.lowercased(),
                ].joined(separator: "|")
                if let existing = bestByKey[key] {
                    if VersionComparison.compare(
                        update.latestVersion, existing.latestVersion
                    ) == .orderedDescending {
                        bestByKey[key] = update
                    }
                } else {
                    bestByKey[key] = update
                }
            }
        }
        return bestByKey.values.sorted { lhs, rhs in
            let byName = lhs.appName.localizedCaseInsensitiveCompare(
                rhs.appName
            )
            if byName != .orderedSame { return byName == .orderedAscending }
            // 同名（客人 / 侧载双条目）次序确定：侧载在前，
            // 再按已装记录 ID。
            if lhs.isSideloaded != rhs.isSideloaded {
                return lhs.isSideloaded
            }
            return (lhs.installedBundleIdentifier ?? "")
                .localizedCaseInsensitiveCompare(
                    rhs.installedBundleIdentifier ?? ""
                ) == .orderedAscending
        }
    }

    /// 侧载页更新区条目：仅侧载安装的应用更新。客人
    /// 更新只在首页图标 / 源页显示，不进侧载页；目标
    /// 未知的条目不冒充侧载。
    public static func sideloadedUpdates(
        from updates: [SourceAppUpdate]
    ) -> [SourceAppUpdate] {
        updates.filter(\.isSideloaded)
    }
}

/// 源内安装请求（P8-050 固定分流）：首次安装恒直达侧载，更新
/// 直达原安装目标覆盖；由 store.beginInstall 内建，不经 UI 选择。
public struct PendingSourceInstall: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var appName: String
    public var bundleIdentifier: String
    public var version: String
    public var downloadURL: URL
    public var sourceID: String

    public init(
        id: UUID = UUID(),
        appName: String,
        bundleIdentifier: String,
        version: String,
        downloadURL: URL,
        sourceID: String
    ) {
        self.id = id
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.downloadURL = downloadURL
        self.sourceID = sourceID
    }
}

/// 源管理状态快照（只读）。
public struct SourceManagerSnapshot: Sendable, Equatable {
    /// 源列表（官方源在首位）。
    public var sources: [SourceRow]
    /// 有可用更新的应用 Bundle ID 列表。
    public var appsWithUpdates: [String]
    /// 可用更新明细（全部目标；侧载页只取其中侧载条目）。
    public var updates: [SourceAppUpdate]

    public init(
        sources: [SourceRow] = [],
        appsWithUpdates: [String] = [],
        updates: [SourceAppUpdate] = []
    ) {
        self.sources = sources
        self.appsWithUpdates = appsWithUpdates
        self.updates = updates
    }
}

/// 源管理 Store 协议。
@MainActor
public protocol SourceManagerStore: AnyObject, ObservableObject {
    /// 当前源管理状态快照（只读）。
    var snapshot: SourceManagerSnapshot { get }

    /// 全部源记录（含应用缓存；源详情页数据）。
    var records: [SourceRecord] { get }

    /// 刷新全部源（逐源抓取；单源失败记在该源行上，
    /// 全部失败才抛错）。
    func refreshSources() async throws

    /// 刷新单个源。
    func refreshSource(sourceID: String) async throws

    /// 添加一个源（fetch + parse + 校验 + 去重后落盘）。
    func addSource(url sourceURL: URL) async throws

    /// 删除一个源（官方源不可删，抛 validation 错误）。
    func removeSource(sourceID: String) async throws

    /// 检查应用更新（刷新全部源后按已装版本判定；
    /// 结果进 snapshot.updates）。
    func checkForUpdates() async throws

    /// 清理外来 feed：删除不在自身白名单内的源记录，
    /// 自身 feed（官方源 / nightly）永不删除（P2-9）。
    /// - Returns: 被删除的源标识列表。
    @discardableResult
    func cleanupForeignFeeds() async throws -> [String]
}

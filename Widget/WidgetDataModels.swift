// WidgetDataModels.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 小组件数据模型与共享容器读写：主 App 发布侧
// （`Services/WidgetDataPublisher.swift`）与 Widget 扩展读取侧共用
// 本文件同一份定义，禁止两处各写一份（编解码一旦漂移，小组件会
// 静默读到空数据）。pbxproj 侧的共享方式：`Widget/` 同步组挂
// Widget 扩展 target，本文件再经同步组例外集包含进主 App target
// （异 target 例外＝包含，与 LiveProcess 的 LaunchCore 同款机制）。
//
// 数据通道（与 base AltWidget 一致）：App Group 容器
// （`group.com.nicsrvdev.livestore`）下 `widget_data.json` +
// `WidgetIcons/<bundleID>.png` 图标缓存。扩展不读数据库、不联网，
// 只读这份快照；无文件 / 解码失败一律诚实空态，不编造应用。
//
// 本文件只依赖 Foundation：主 App 与扩展两个编译上下文都能编。

import Foundation

/// 分页方向（活动应用小组件的上下翻页）。
public enum WidgetPageDirection: String, Sendable {
    case up
    case down
}

/// 快照里的一条应用记录。
public struct WidgetAppItem: Codable, Sendable, Equatable {
    public var name: String
    public var bundleIdentifier: String
    /// 描述文件到期日；未知为 nil（容器应用 / 尚无描述文件时诚实为空，
    /// 界面显示「无到期日」，不拿刷新日 + 7 天冒充）。
    public var expirationDate: Date?
    public var refreshedDate: Date
    /// 商店色调（十六进制）；当前发布侧无此数据来源，恒为 nil，
    /// 界面走默认渐变。字段保留与 base 快照格式兼容。
    public var tintColorHex: String?

    public init(
        name: String,
        bundleIdentifier: String,
        expirationDate: Date?,
        refreshedDate: Date,
        tintColorHex: String? = nil
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.expirationDate = expirationDate
        self.refreshedDate = refreshedDate
        self.tintColorHex = tintColorHex
    }

    /// 相对 `date` 的剩余天数（按日历日）；到期日未知为 nil，
    /// 已过期为负数。
    public func daysRemaining(asOf date: Date) -> Int? {
        guard let expirationDate else { return nil }
        return expirationDate.widgetCalendarDays(since: date)
    }

    /// 点击小组件行打开主 App 对应应用的深链（D-19 协议：
    /// `livestore://apps/<bundleID>`，主 App 路由到我的应用页）。
    public var deepLinkURL: URL? {
        WidgetDataStore.appDeepLinkURL(bundleIdentifier: bundleIdentifier)
    }
}

/// 一次发布写下的完整快照。
public struct WidgetDataSnapshot: Codable, Sendable, Equatable {
    /// 活动侧载应用（活动应用小组件与锁屏小组件的数据源）。
    public var activeApps: [WidgetAppItem]
    /// 全部可见应用（应用状态小组件的选择器数据源）。
    public var allApps: [WidgetAppItem]
    public var lastUpdated: Date

    public init(
        activeApps: [WidgetAppItem] = [],
        allApps: [WidgetAppItem] = [],
        lastUpdated: Date = Date()
    ) {
        self.activeApps = activeApps
        self.allApps = allApps
        self.lastUpdated = lastUpdated
    }

    /// 空态判定：两组都为空（从未发布 / 发布时无应用 / 读取失败
    /// 回退的空快照）时界面显示诚实空态。
    public var isEmpty: Bool {
        activeApps.isEmpty && allApps.isEmpty
    }
}

extension Date {
    /// 与 `date` 相差的日历天数（self 晚于 date 为正）。
    /// 与 base `Date+Widget.numberOfCalendarDays(since:)` 同语义，
    /// 放共享文件供发布侧排序与扩展界面共用。
    public func widgetCalendarDays(since date: Date) -> Int {
        let calendar = Calendar.current
        let startOfSelf = calendar.startOfDay(for: self)
        let startOfOther = calendar.startOfDay(for: date)
        let components = calendar.dateComponents([.day], from: startOfOther, to: startOfSelf)
        return components.day ?? 0
    }
}

/// App Group 共享容器内小组件数据的路径与编解码（发布 / 读取同源）。
public enum WidgetDataStore {

    /// App Group 标识（与 `Configuration.appGroupIdentifier` 一致；
    /// 本文件不能引用 Core，故在此写死同一字面量，两处须同步）。
    public static let appGroupIdentifier = "group.com.nicsrvdev.livestore"

    public static let snapshotFileName = "widget_data.json"
    public static let iconFolderName = "WidgetIcons"
    public static let logFileName = "widget.log"

    /// 共享容器目录；App Group 未配置 / 无权限时为 nil（调用方
    /// 必须诚实报错或空态，不许回退到各自沙盒冒充共享）。
    public static func containerURL(
        fileManager: FileManager = .default
    ) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    public static func snapshotURL(in containerURL: URL) -> URL {
        containerURL.appendingPathComponent(snapshotFileName)
    }

    public static func iconDirectoryURL(in containerURL: URL) -> URL {
        containerURL.appendingPathComponent(iconFolderName, isDirectory: true)
    }

    /// 图标缓存文件名：bundle ID 只保留文件名安全字符，其余替换为
    /// `_`，杜绝 `../` 之类路径穿越写出缓存目录。
    public static func iconFileName(bundleIdentifier: String) -> String {
        let safe = bundleIdentifier.unicodeScalars.map { scalar -> Character in
            let isSafe = CharacterSet.alphanumerics.contains(scalar)
                || scalar == "." || scalar == "-" || scalar == "_"
            return isSafe ? Character(scalar) : "_"
        }
        return String(safe) + ".png"
    }

    public static func iconURL(in containerURL: URL, bundleIdentifier: String) -> URL {
        iconDirectoryURL(in: containerURL)
            .appendingPathComponent(iconFileName(bundleIdentifier: bundleIdentifier))
    }

    /// `livestore://apps/<bundleID>` 深链（bundle ID 做路径段转义）。
    public static func appDeepLinkURL(bundleIdentifier: String) -> URL? {
        var components = URLComponents()
        components.scheme = "livestore"
        components.host = "apps"
        components.path = "/" + bundleIdentifier
        return components.url
    }

    /// 空态点击落点：我的应用页。
    public static var appsDeepLinkURL: URL? {
        URL(string: "livestore://apps")
    }

    // MARK: - 编解码

    public static func encode(_ snapshot: WidgetDataSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }

    public static func decode(_ data: Data) throws -> WidgetDataSnapshot {
        try JSONDecoder().decode(WidgetDataSnapshot.self, from: data)
    }

    // MARK: - 读写

    /// 读快照：文件不存在 / 解码失败返回 nil（与「发布过但无应用」
    /// 的空快照区分，界面空态文案据此可分；两者都不编造数据）。
    public static func readSnapshot(
        in containerURL: URL,
        fileManager: FileManager = .default
    ) -> WidgetDataSnapshot? {
        let url = snapshotURL(in: containerURL)
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decode(data)
    }

    /// 写快照 + 图标缓存，并清掉已不在快照里的陈旧图标
    /// （应用卸载 / 隐藏后小组件不许再显示它的图标）。
    ///
    /// - Parameter icons: bundle ID → 图标图片数据（原样落盘；
    ///   读取侧 `UIImage(contentsOfFile:)` 按内容识别格式）。
    public static func write(
        _ snapshot: WidgetDataSnapshot,
        icons: [String: Data],
        in containerURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let data = try encode(snapshot)
        try data.write(to: snapshotURL(in: containerURL), options: [.atomic])

        let iconDirectory = iconDirectoryURL(in: containerURL)
        try fileManager.createDirectory(
            at: iconDirectory, withIntermediateDirectories: true
        )
        var expectedFileNames: Set<String> = []
        for (bundleIdentifier, iconData) in icons where !iconData.isEmpty {
            let fileName = iconFileName(bundleIdentifier: bundleIdentifier)
            expectedFileNames.insert(fileName)
            try iconData.write(
                to: iconDirectory.appendingPathComponent(fileName),
                options: [.atomic]
            )
        }
        let existing = (try? fileManager.contentsOfDirectory(
            atPath: iconDirectory.path
        )) ?? []
        for fileName in existing where !expectedFileNames.contains(fileName) {
            try? fileManager.removeItem(
                at: iconDirectory.appendingPathComponent(fileName)
            )
        }
    }
}

/// 活动应用小组件的分页状态（与 base `PaginationDataHolder` 同语义：
/// 页码越界钳制、翻页到头停在当前页不回绕）。
public final class WidgetPagination: @unchecked Sendable {
    public let itemsPerPage: Int
    public private(set) var currentPageIndex: Int

    public init(itemsPerPage: Int, startPageIndex: Int = 0) {
        self.itemsPerPage = max(1, itemsPerPage)
        self.currentPageIndex = max(0, startPageIndex)
    }

    public init(other: WidgetPagination) {
        self.itemsPerPage = other.itemsPerPage
        self.currentPageIndex = other.currentPageIndex
    }

    public func pageCount(itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        return (itemCount + itemsPerPage - 1) / itemsPerPage
    }

    /// 当前页条目；条目变少导致页码越界时钳制到最后一页。
    public func currentPage<T>(inItems items: [T]) -> [T] {
        guard !items.isEmpty else { return [] }
        currentPageIndex = min(currentPageIndex, pageCount(itemCount: items.count) - 1)
        let start = currentPageIndex * itemsPerPage
        let end = min(start + itemsPerPage, items.count)
        return Array(items[start..<end])
    }

    /// 向某方向翻一页并返回该页条目；已到头 / 到尾时停在当前页。
    public func targetPage<T>(
        for direction: WidgetPageDirection,
        inItems items: [T]
    ) -> [T] {
        guard !items.isEmpty else { return [] }
        let target = currentPageIndex + (direction == .down ? 1 : -1)
        if target >= 0, target < pageCount(itemCount: items.count) {
            currentPageIndex = target
        }
        return currentPage(inItems: items)
    }
}

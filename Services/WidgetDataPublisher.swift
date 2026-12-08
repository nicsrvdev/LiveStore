// WidgetDataPublisher.swift — LiveStore Phase 7 Wave 5c（Widget 发布侧）
//
// 从已安装应用记录组装小组件快照，写 App Group 共享容器
// （`widget_data.json` + `WidgetIcons/` 图标缓存），再请 WidgetKit
// 重载时间线。数据模型与读写路径与扩展读取侧共用
// `Widget/WidgetDataModels.swift` 同一份定义。
//
// 接线（协调者串行事项，本文件不自作主张挂钩子）：DI 构造
// `WidgetDataPublisher(database:)` 后，在启动完成、安装 / 卸载、
// 刷新完成（成功与否都发，到期日以库里为准）等记录变化点调用
// `publish()`；失败只记日志，不阻断主流程。

import Foundation
import WidgetKit

public final class WidgetDataPublisher: @unchecked Sendable {

    /// 记录来源（生产为数据库全部已安装应用；测试注入固定记录）。
    public typealias RecordsProvider = @Sendable () async throws -> [InstalledAppRecord]

    private let recordsProvider: RecordsProvider
    private let containerURLProvider: @Sendable () -> URL?
    private let reloadTimelines: @Sendable () -> Void
    private let now: @Sendable () -> Date

    /// 生产构造：读数据库、写 App Group 容器、重载全部小组件时间线。
    public init(database: DatabaseStack) {
        self.recordsProvider = { try await database.allInstalledApps() }
        self.containerURLProvider = { WidgetDataStore.containerURL() }
        self.reloadTimelines = { WidgetCenter.shared.reloadAllTimelines() }
        self.now = { Date() }
    }

    /// 可注入构造（测试与接线预览用）：三处外部依赖全部显式传入。
    public init(
        recordsProvider: @escaping RecordsProvider,
        containerURLProvider: @escaping @Sendable () -> URL?,
        reloadTimelines: @escaping @Sendable () -> Void,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.recordsProvider = recordsProvider
        self.containerURLProvider = containerURLProvider
        self.reloadTimelines = reloadTimelines
        self.now = now
    }

    /// 组装并发布一次快照，返回写下的快照。
    ///
    /// App Group 容器不可用时抛 `AppError.storage`——不回退到
    /// 主 App 沙盒假装发布成功（扩展读不到，等于没发）。
    @discardableResult
    public func publish() async throws -> WidgetDataSnapshot {
        guard let containerURL = containerURLProvider() else {
            throw AppError.storage(
                reason: LocalizedText.string(
                    "widget.error.publishContainerUnavailable",
                    WidgetDataStore.appGroupIdentifier
                )
            )
        }
        let records = try await recordsProvider()
        let assembled = Self.assemble(records: records, now: now())
        try WidgetDataStore.write(
            assembled.snapshot, icons: assembled.icons, in: containerURL
        )
        reloadTimelines()
        return assembled.snapshot
    }

    /// 纯组装：记录 → 快照 + 图标表（不读库、不写盘，可单测）。
    ///
    /// 规则：
    /// - 隐藏应用与空 bundle ID 不进快照（小组件不暴露隐藏应用）；
    /// - 同 bundle ID 只保留第一条；
    /// - `allApps` 为全部可见应用按名称排序（选择器数据源）；
    /// - `activeApps` 为活动侧载应用（`isActive` 且
    ///   `target == "sideloaded"`，与刷新管线口径一致），
    ///   按到期日升序、未知到期日排最后（最紧迫的排前面）；
    /// - 图标取记录的 `iconData` 原样落盘，无图标不写文件，
    ///   界面走占位图，不编造图标。
    public static func assemble(
        records: [InstalledAppRecord],
        now: Date
    ) -> (snapshot: WidgetDataSnapshot, icons: [String: Data]) {
        var seen: Set<String> = []
        var visible: [InstalledAppRecord] = []
        for record in records
        where !record.isHidden && !record.bundleIdentifier.isEmpty {
            guard seen.insert(record.bundleIdentifier).inserted else { continue }
            visible.append(record)
        }

        let allApps = visible
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(makeItem)

        let activeApps = visible
            .filter { $0.isActive && $0.target == "sideloaded" }
            .sorted { lhs, rhs in
                switch (lhs.expirationDate, rhs.expirationDate) {
                case let (left?, right?) where left != right:
                    return left < right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                        == .orderedAscending
                }
            }
            .map(makeItem)

        var icons: [String: Data] = [:]
        for record in visible {
            if let iconData = record.iconData, !iconData.isEmpty {
                icons[record.bundleIdentifier] = iconData
            }
        }

        let snapshot = WidgetDataSnapshot(
            activeApps: activeApps, allApps: allApps, lastUpdated: now
        )
        return (snapshot, icons)
    }

    private static func makeItem(_ record: InstalledAppRecord) -> WidgetAppItem {
        WidgetAppItem(
            name: record.name,
            bundleIdentifier: record.bundleIdentifier,
            expirationDate: record.expirationDate,
            refreshedDate: record.refreshedDate,
            tintColorHex: nil
        )
    }
}

// AppSnapshot.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 时间线条目里的一条应用：快照条目 + 图标缓存 + 色调的界面投影。
// 只由真实快照组装；无数据时条目为空数组走空态，不造预览应用
// 充当真实数据（base 的 makePreviewSnapshots 未迁入）。

import UIKit

struct AppSnapshot {
    var name: String
    var bundleIdentifier: String
    var expirationDate: Date?
    var refreshedDate: Date
    var tintColor: UIColor?
    var icon: UIImage?

    init(item: WidgetAppItem) {
        self.name = item.name
        self.bundleIdentifier = item.bundleIdentifier
        self.expirationDate = item.expirationDate
        self.refreshedDate = item.refreshedDate
        self.tintColor = item.tintColorHex.flatMap { UIColor(widgetHexString: $0) }
        self.icon = WidgetDataReader.loadCachedIcon(
            bundleIdentifier: item.bundleIdentifier
        )
    }

    /// 相对 `date` 的剩余天数；到期日未知为 nil，已过期为负数。
    func daysRemaining(asOf date: Date) -> Int? {
        expirationDate?.widgetCalendarDays(since: date)
    }

    var deepLinkURL: URL? {
        WidgetDataStore.appDeepLinkURL(bundleIdentifier: bundleIdentifier)
    }
}

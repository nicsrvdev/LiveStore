// WidgetDataReader.swift — LiveStore Phase 7 Wave 5c（Widget 读取侧）
//
// 扩展只读 App Group 容器里主 App 发布侧写下的快照与图标缓存
// （路径 / 编解码与发布侧共用 `WidgetDataModels.swift`）。
// 无快照（从未发布 / 容器不可用 / 解码失败）返回 nil，界面走
// 诚实空态，不编造应用与到期日。

import Foundation
import UIKit

enum WidgetDataReader {

    /// 读当前快照；无数据为 nil。
    static func fetchSnapshot() -> WidgetDataSnapshot? {
        guard let containerURL = WidgetDataStore.containerURL() else {
            widgetDebugLog("[WidgetDataReader] App Group container unavailable")
            return nil
        }
        let snapshot = WidgetDataStore.readSnapshot(in: containerURL)
        if let snapshot {
            widgetVerboseLog(
                "[WidgetDataReader] snapshot: \(snapshot.activeApps.count) active, "
                    + "\(snapshot.allApps.count) total, updated \(snapshot.lastUpdated)"
            )
        } else {
            widgetDebugLog("[WidgetDataReader] no readable widget_data.json")
        }
        return snapshot
    }

    /// 读图标缓存；无缓存为 nil（界面走占位图）。
    static func loadCachedIcon(bundleIdentifier: String) -> UIImage? {
        guard let containerURL = WidgetDataStore.containerURL() else { return nil }
        let url = WidgetDataStore.iconURL(
            in: containerURL, bundleIdentifier: bundleIdentifier
        )
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

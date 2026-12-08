// PageInfoManager.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 活动应用小组件各实例的翻页状态（进程内内存，与 base 一致：
// 扩展进程重启后回到第一页，不持久化——翻页位置不是用户数据）。

import Foundation

final class PageInfoManager: @unchecked Sendable {
    static let shared = PageInfoManager()

    private let lock = NSLock()
    private var pageInfoMap: [String: WidgetNavigationEvent] = [:]

    private init() {}

    private func key(widgetKind: String, widgetID: Int) -> String {
        "\(widgetKind)@\(widgetID)"
    }

    func setPageInfo(widgetKind: String, widgetID: Int, event: WidgetNavigationEvent?) {
        lock.withLock {
            pageInfoMap[key(widgetKind: widgetKind, widgetID: widgetID)] = event
        }
    }

    func pageInfo(widgetKind: String, widgetID: Int) -> WidgetNavigationEvent? {
        lock.withLock {
            pageInfoMap[key(widgetKind: widgetKind, widgetID: widgetID)]
        }
    }

    func clearAll() {
        lock.withLock { pageInfoMap.removeAll() }
    }
}

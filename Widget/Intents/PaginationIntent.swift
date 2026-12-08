// PaginationIntent.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 活动应用小组件上下翻页按钮的 intent：在扩展进程内把翻页事件
// 投递到 PageInfoManager，再请 WidgetKit 重载该 kind 的时间线，
// provider 生成下一条目时消费事件（与 base 同款机制）。

import AppIntents
import Foundation
import WidgetKit

/// 一次待消费的翻页事件（含该小组件实例的分页状态）。
struct WidgetNavigationEvent {
    let direction: WidgetPageDirection?
    var consumed: Bool = false
    var pagination: WidgetPagination?
}

final class PaginationIntent: AppIntent, @unchecked Sendable {
    static var title: LocalizedStringResource = "widget.intent.page.title"
    static var isDiscoverable: Bool = false

    @Parameter(title: "widgetID")
    var widgetID: Int

    @Parameter(title: "Direction")
    var direction: String

    @Parameter(title: "widgetKind")
    var widgetKind: String

    required init() {}

    init(widgetID: Int?, direction: WidgetPageDirection, widgetKind: String) {
        // 未配置 ID 时用共用 ID：provider 查不到记录就显示第一页。
        self.widgetID = widgetID ?? WidgetUpdateIntent.commonWidgetID
        self.direction = direction.rawValue
        self.widgetKind = widgetKind
    }

    func perform() async throws -> some IntentResult {
        widgetVerboseLog(
            "[PaginationIntent] kind=\(widgetKind) id=\(widgetID) direction=\(direction)"
        )
        let existing = PageInfoManager.shared.pageInfo(
            widgetKind: widgetKind, widgetID: widgetID
        )
        PageInfoManager.shared.setPageInfo(
            widgetKind: widgetKind,
            widgetID: widgetID,
            event: WidgetNavigationEvent(
                direction: WidgetPageDirection(rawValue: direction),
                consumed: false,
                pagination: existing?.pagination
            )
        )
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        return .result()
    }
}

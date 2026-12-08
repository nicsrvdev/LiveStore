// ActiveAppsTimelineProvider.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 活动应用小组件 provider：读快照活动列表，按配置 ID 记住各
// 实例的翻页位置（PaginationIntent 投递事件，本 provider 消费）。
// 与 base 的差异：去掉模拟器假数据生成——模拟器也只显示真实
// 快照，无数据即空态。

import Foundation
import WidgetKit

/// 条目上下文：小组件实例的配置 ID（翻页按钮据此投递事件）。
struct WidgetInstanceContext {
    let widgetID: Int?
}

final class ActiveAppsTimelineProvider: AppsTimelineProviderBase<WidgetInstanceContext>,
    AppIntentTimelineProvider
{
    typealias Intent = WidgetUpdateIntent

    static let maxRowsPerPage = 3

    private let widgetKind: String

    init(widgetKind: String) {
        self.widgetKind = widgetKind
        super.init()
    }

    func snapshot(for intent: WidgetUpdateIntent, in context: Context) async -> Entry {
        snapshot(
            forBundleIDs: fetchActiveAppBundleIDs(),
            in: WidgetInstanceContext(widgetID: intent.ID)
        )
    }

    func timeline(for intent: WidgetUpdateIntent, in context: Context) async -> Timeline<Entry> {
        timeline(
            forBundleIDs: fetchActiveAppBundleIDs(),
            in: WidgetInstanceContext(widgetID: intent.ID)
        )
    }

    override func updatedApps(
        _ apps: [AppSnapshot],
        context: WidgetInstanceContext?
    ) -> [AppSnapshot] {
        let widgetID = context?.widgetID ?? WidgetUpdateIntent.commonWidgetID
        var event = PageInfoManager.shared.pageInfo(
            widgetKind: widgetKind, widgetID: widgetID
        )
        let pagination = event?.pagination
            ?? WidgetPagination(itemsPerPage: Self.maxRowsPerPage)

        let page: [AppSnapshot]
        if let event, let direction = event.direction, !event.consumed {
            // 消费一次翻页事件：重复的时间线请求不许连翻两页。
            page = pagination.targetPage(for: direction, inItems: apps)
            event.consumed = true
            event.pagination = pagination
            PageInfoManager.shared.setPageInfo(
                widgetKind: widgetKind, widgetID: widgetID, event: event
            )
        } else {
            page = pagination.currentPage(inItems: apps)
            PageInfoManager.shared.setPageInfo(
                widgetKind: widgetKind,
                widgetID: widgetID,
                event: WidgetNavigationEvent(
                    direction: nil, consumed: true, pagination: pagination
                )
            )
        }
        widgetVerboseLog(
            "[ActiveAppsTimelineProvider] id=\(widgetID) page=\(pagination.currentPageIndex) "
                + "rows=\(page.count)/\(apps.count)"
        )
        return page
    }
}

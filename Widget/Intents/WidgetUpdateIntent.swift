// WidgetUpdateIntent.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 活动应用小组件的配置 intent：一个数字 ID 区分同一 kind 的
// 多个小组件实例，各自记住翻页位置（见 PageInfoManager）。

import AppIntents

final class WidgetUpdateIntent: WidgetConfigurationIntent, @unchecked Sendable {
    /// 未配置 ID 的小组件共用的默认标识。
    static let commonWidgetID = 1

    static var title: LocalizedStringResource = "widget.intent.updateID.title"
    static var isDiscoverable: Bool = false

    @Parameter(
        title: "ID",
        description: LocalizedStringResource("widget.intent.updateID.parameter.description"),
        default: 1
    )
    var ID: Int?
}

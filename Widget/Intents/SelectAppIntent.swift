// SelectAppIntent.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 应用状态 / 锁屏小组件的配置 intent：从发布快照里选一个应用
// 显示。选择器数据源就是快照本身（扩展不读数据库）；无快照时
// 建议列表为空，不编造可选项。

import AppIntents
import Foundation

/// 选择器里的一条已安装应用（id 为 bundle ID）。
struct WidgetInstalledAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: LocalizedStringResource("widget.intent.selectApp.entity"))
    }
    static var defaultQuery = WidgetInstalledAppQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetInstalledAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetInstalledAppEntity] {
        guard let snapshot = WidgetDataReader.fetchSnapshot() else { return [] }
        return snapshot.allApps
            .filter { identifiers.contains($0.bundleIdentifier) }
            .map { WidgetInstalledAppEntity(id: $0.bundleIdentifier, name: $0.name) }
    }

    func suggestedEntities() async throws -> [WidgetInstalledAppEntity] {
        guard let snapshot = WidgetDataReader.fetchSnapshot() else { return [] }
        let items = snapshot.activeApps.isEmpty ? snapshot.allApps : snapshot.activeApps
        return items
            .map { WidgetInstalledAppEntity(id: $0.bundleIdentifier, name: $0.name) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct SelectAppIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "widget.intent.selectApp.title"
    /// 只供小组件配置选应用，不出现在快捷指令 / Spotlight
    /// （与其余 Widget intent 一致；srv 2026-12-10 要求从
    /// 快捷指令删除「选择应用」）。
    static var isDiscoverable: Bool = false
    static var description = IntentDescription("widget.intent.selectApp.description")

    @Parameter(title: LocalizedStringResource("widget.intent.selectApp.parameter"))
    var app: WidgetInstalledAppEntity?

    func perform() async throws -> some IntentResult { .result() }
}

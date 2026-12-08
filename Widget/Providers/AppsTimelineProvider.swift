// AppsTimelineProvider.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 时间线 provider 基类 + 应用状态 / 锁屏小组件的配置 provider。
// 数据只来自 App Group 快照（`WidgetDataReader`）；无快照时
// 条目为空数组，界面走诚实空态。条目按天生成（剩余天数逐日
// 递减），最多覆盖一周 + 到期日 + 过期后一条，与 base 一致。

import Foundation
import WidgetKit

struct AppsEntry<Context>: TimelineEntry {
    var date: Date
    var relevance: TimelineEntryRelevance?
    var apps: [AppSnapshot]
    var isPlaceholder: Bool = false
    var context: Context?
}

class AppsTimelineProviderBase<Context> {
    typealias Entry = AppsEntry<Context>

    func placeholder(in context: TimelineProviderContext) -> Entry {
        Entry(date: Date(), apps: [], isPlaceholder: true)
    }

    func snapshot(forBundleIDs bundleIDs: [String], in context: Context? = nil) -> Entry {
        let apps = updatedApps(fetchApps(bundleIDs: bundleIDs), context: context)
        return Entry(date: Date(), apps: apps, context: context)
    }

    func timeline(forBundleIDs bundleIDs: [String], in context: Context? = nil) -> Timeline<Entry> {
        let apps = updatedApps(fetchApps(bundleIDs: bundleIDs), context: context)
        let (entries, policy) = makeEntries(for: apps, in: context)
        widgetVerboseLog("[AppsTimelineProvider] timeline: \(entries.count) entries")
        return Timeline(entries: entries, policy: policy)
    }

    /// 子类加工点（活动应用小组件在此分页）；默认原样返回。
    func updatedApps(_ apps: [AppSnapshot], context: Context?) -> [AppSnapshot] {
        apps
    }

    /// 快照中匹配 bundle ID 的应用，按传入 ID 顺序返回
    /// （活动列表的到期日序由发布侧排好，不许被 allApps 的
    /// 名称序冲掉）。
    func fetchApps(bundleIDs: [String]) -> [AppSnapshot] {
        guard let snapshot = WidgetDataReader.fetchSnapshot() else { return [] }
        let byID = Dictionary(
            snapshot.allApps.map { ($0.bundleIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return bundleIDs.compactMap { byID[$0] }.map(AppSnapshot.init(item:))
    }

    /// 活动应用的 bundle ID 列表（发布侧已按到期日排序）。
    /// 无活动应用返回空——不拿主 App 自身 bundle ID 冒充一条
    /// 应用记录（base 的回退会显示不存在的到期日）。
    func fetchActiveAppBundleIDs() -> [String] {
        WidgetDataReader.fetchSnapshot()?.activeApps.map(\.bundleIdentifier) ?? []
    }

    func makeEntries(
        for snapshots: [AppSnapshot],
        in context: Context? = nil
    ) -> (entries: [Entry], policy: TimelineReloadPolicy) {
        let currentDate = Calendar.current.startOfDay(for: Date())
        let expirations = snapshots.compactMap(\.expirationDate).sorted()
        guard let firstExpiration = expirations.first,
              let lastExpiration = expirations.last,
              let firstExpiringApp = snapshots.first(where: {
                  $0.expirationDate == firstExpiration
              }) else {
            // 无应用或全部到期日未知：单条目，明日再问系统重载
            // （发布侧写新快照时也会主动 reloadAllTimelines）。
            let entry = Entry(date: Date(), apps: snapshots, context: context)
            let tomorrow = Calendar.current.date(
                byAdding: .day, value: 1, to: currentDate
            ) ?? Date().addingTimeInterval(24 * 60 * 60)
            return ([entry], .after(tomorrow))
        }

        let numberOfDays = lastExpiration.widgetCalendarDays(since: currentDate)
        if numberOfDays < 0 {
            // 全部已过期：相关性 0，不抢占智能叠放。
            let entry = Entry(
                date: currentDate,
                relevance: TimelineEntryRelevance(score: 0.0),
                apps: snapshots,
                context: context
            )
            return ([entry], .atEnd)
        }
        if numberOfDays == 0 {
            let entry = Entry(
                date: currentDate,
                relevance: TimelineEntryRelevance(score: 1.0),
                apps: snapshots,
                context: context
            )
            return ([entry], .atEnd)
        }

        // 每日一条：最先到期应用有效期内至多 7 条 + 到期日 + 过期后。
        let numberOfEntries = min(numberOfDays, 7) + 2
        let totalDays = firstExpiration.widgetCalendarDays(
            since: firstExpiringApp.refreshedDate
        )
        let entries = (0..<numberOfEntries).map { dayOffset -> Entry in
            let entryDate = Calendar.current.date(
                byAdding: .day, value: dayOffset, to: currentDate
            ) ?? currentDate.addingTimeInterval(Double(dayOffset) * 24 * 60 * 60)
            let daysSinceRefresh = entryDate.widgetCalendarDays(
                since: firstExpiringApp.refreshedDate
            )
            let score: Float = entryDate <= firstExpiration
                ? Float(daysSinceRefresh + 1) / Float(totalDays + 1)
                : 1.0
            return Entry(
                date: entryDate,
                relevance: TimelineEntryRelevance(score: min(max(score, 0), 1)),
                apps: snapshots,
                context: context
            )
        }
        return (entries, .atEnd)
    }
}

/// 应用状态 / 锁屏小组件 provider（SelectAppIntent 配置）。
final class SelectAppTimelineProvider: AppsTimelineProviderBase<SelectAppIntent>,
    AppIntentTimelineProvider
{
    typealias Intent = SelectAppIntent

    func snapshot(for intent: SelectAppIntent, in context: Context) async -> Entry {
        snapshot(forBundleIDs: [resolvedBundleID(for: intent)].compactMap { $0 }, in: intent)
    }

    func timeline(for intent: SelectAppIntent, in context: Context) async -> Timeline<Entry> {
        timeline(forBundleIDs: [resolvedBundleID(for: intent)].compactMap { $0 }, in: intent)
    }

    /// 未选应用时回退到最先到期的活动应用；一条都没有返回 nil
    /// （空态），不硬编码不存在的 bundle ID。
    private func resolvedBundleID(for intent: SelectAppIntent) -> String? {
        if let id = intent.app?.id {
            return id
        }
        return fetchActiveAppBundleIDs().first
    }
}

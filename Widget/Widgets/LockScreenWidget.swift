// LockScreenWidget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 锁屏小组件（accessoryCircular，文字 / 图标两种）：环形进度 +
// 剩余天数，可配置选应用（与应用状态小组件共用 SelectAppIntent；
// base 的 legacy ViewAppIntent 路径在 iOS 17.5 部署目标下不再需要）。
// 无数据 / 到期日未知显示「-」，不编造天数；已过期显示已过期。

import SwiftUI
import WidgetKit

struct TextLockScreenWidget: Widget {
    static let kind = "LiveStoreTextLockAppDetail"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectAppIntent.self,
            provider: SelectAppTimelineProvider()
        ) { entry in
            ComplicationView(entry: entry, style: .text)
        }
        .supportedFamilies([.accessoryCircular])
        .configurationDisplayName("widget.lockText.name")
        .description("widget.lock.description")
    }
}

struct IconLockScreenWidget: Widget {
    static let kind = "LiveStoreIconLockAppDetail"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectAppIntent.self,
            provider: SelectAppTimelineProvider()
        ) { entry in
            ComplicationView(entry: entry, style: .icon)
        }
        .supportedFamilies([.accessoryCircular])
        .configurationDisplayName("widget.lockIcon.name")
        .description("widget.lock.description")
    }
}

private struct ComplicationView: View {
    enum Style {
        case text
        case icon
    }

    var entry: AppsEntry<SelectAppIntent>
    let style: Style

    var body: some View {
        let app = entry.apps.first
        let daysRemaining = app?.daysRemaining(asOf: entry.date)
        let totalDays = app.flatMap { snapshot in
            snapshot.expirationDate?.widgetCalendarDays(since: snapshot.refreshedDate)
        }
        let progress: Double = {
            guard let daysRemaining, let totalDays, totalDays > 0 else { return 0 }
            return min(max(Double(daysRemaining) / Double(totalDays), 0), 1)
        }()

        Gauge(value: progress) {
            if let daysRemaining, daysRemaining < 0 {
                Text(WLS("settings.common.expired"))
                    .font(.system(size: 10, weight: .bold))
                    .minimumScaleFactor(0.6)
            } else {
                switch style {
                case .text:
                    VStack(spacing: -1) {
                        Text(daysRemaining.map(String.init) ?? "-")
                            .font(.system(
                                size: (daysRemaining ?? 0) > 99 ? 18 : 20,
                                weight: .bold, design: .rounded
                            ))
                        Text(WLS(
                            daysRemaining == 1 ? "widget.lock.day" : "widget.lock.days"
                        ))
                        .font(.caption)
                    }
                    .fixedSize()
                    .offset(y: -1)
                case .icon:
                    ZStack {
                        Image("SmallIcon")
                            .resizable()
                            .aspectRatio(1.0, contentMode: .fill)
                            .scaleEffect(x: 0.8, y: 0.8)
                        Text(iconText(daysRemaining: daysRemaining))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.black)
                            .blendMode(.destinationOut)
                    }
                }
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .unredacted()
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(app?.deepLinkURL ?? WidgetDataStore.appsDeepLinkURL)
    }

    private func iconText(daysRemaining: Int?) -> String {
        guard let daysRemaining else { return "-" }
        return daysRemaining > 7 ? "7+" : "\(daysRemaining)"
    }
}

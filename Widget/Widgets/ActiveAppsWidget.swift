// ActiveAppsWidget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 活动应用小组件（systemMedium，每页 3 行可翻页）：图标 + 名称 +
// 到期剩余 + 倒计时环；点行经深链打开主 App 对应应用，点倒计时
// 触发续签全部。无数据走诚实空态。

import SwiftUI
import WidgetKit

private extension Color {
    static let widgetGradientLight = Color(
        .displayP3, red: 219.0 / 255.0, green: 38.0 / 255.0, blue: 200.0 / 255.0
    )
    static let widgetGradientDark = Color(
        .displayP3, red: 135.0 / 255.0, green: 22.0 / 255.0, blue: 232.0 / 255.0
    )
    static let widgetGradientExtraDark = Color(
        .displayP3, red: 58.0 / 255.0, green: 8.0 / 255.0, blue: 135.0 / 255.0
    )
}

struct ActiveAppsWidget: Widget {
    static let kind = "LiveStoreActiveApps"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: WidgetUpdateIntent.self,
            provider: ActiveAppsTimelineProvider(widgetKind: Self.kind)
        ) { entry in
            ActiveAppsWidgetView(entry: entry)
        }
        .supportedFamilies([.systemMedium])
        .configurationDisplayName("widget.activeApps.name")
        .description("widget.activeApps.description")
    }
}

private struct ActiveAppsWidgetView: View {
    var entry: AppsEntry<WidgetInstanceContext>

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Group {
            if entry.apps.isEmpty {
                EmptyWidgetView()
            } else {
                content
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            if renderingMode == .accented {
                Color.black
            } else if colorScheme == .dark {
                LinearGradient(
                    colors: [.widgetGradientDark, .widgetGradientExtraDark],
                    startPoint: .top, endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [.widgetGradientLight, .widgetGradientDark],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
    }

    private var content: some View {
        GeometryReader { geometry in
            HStack(alignment: .center) {
                let rowsPerPage = ActiveAppsTimelineProvider.maxRowsPerPage
                let preferredRowHeight = geometry.size.height / Double(rowsPerPage) - 8
                let rowHeight = min(preferredRowHeight, geometry.size.height / 2)

                LazyVStack(spacing: 12) {
                    ForEach(Array(entry.apps.enumerated()), id: \.offset) { _, app in
                        row(app: app, rowHeight: rowHeight)
                            .frame(height: rowHeight)
                    }
                }

                Spacer(minLength: 16)

                VStack {
                    Image(systemName: "arrow.up")
                        .resizable()
                        .frame(width: 16, height: 16)
                        .opacity(0.3)
                        .pageUpButton(
                            widgetID: entry.context?.widgetID,
                            widgetKind: ActiveAppsWidget.kind
                        )
                    Spacer()
                    Image(systemName: "arrow.down")
                        .resizable()
                        .frame(width: 16, height: 16)
                        .opacity(0.3)
                        .pageDownButton(
                            widgetID: entry.context?.widgetID,
                            widgetKind: ActiveAppsWidget.kind
                        )
                }
                .padding(.vertical)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func row(app: AppSnapshot, rowHeight: CGFloat) -> some View {
        HStack(spacing: 10) {
            // 点图标 / 名称经深链打开主 App 对应应用（D-19）。
            if let url = app.deepLinkURL {
                Link(destination: url) {
                    identity(app: app, rowHeight: rowHeight)
                }
            } else {
                identity(app: app, rowHeight: rowHeight)
            }

            Spacer()

            Countdown(
                startDate: app.refreshedDate,
                endDate: app.expirationDate,
                currentDate: entry.date,
                strokeWidth: 3.0
            )
            .background {
                Color.black.opacity(0.1)
                    .mask(Capsule())
                    .padding(.all, -5)
            }
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .activatesRefreshAllAppsIntent()
            .invalidatableContent()
            .widgetAccentable()
        }
    }

    private func identity(app: AppSnapshot, rowHeight: CGFloat) -> some View {
        HStack(spacing: 10) {
            let icon = (app.icon ?? UIImage(named: "LiveStoreIcon")
                ?? UIImage(systemName: "app.fill")!).widgetPreviewSafe
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .luminanceToAlphaInAccentedMode()
                .mask(RoundedRectangle(
                    cornerRadius: rowHeight / 5.0, style: .continuous
                ))
                .widgetAccentable()

            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Text(expirationText(app: app))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .widgetAccentable()
        }
    }

    private func expirationText(app: AppSnapshot) -> String {
        guard let days = app.daysRemaining(asOf: entry.date) else {
            return WLS("cert.row.no.expiry")
        }
        if days < 0 {
            return WLS("settings.common.expired")
        }
        return days == 1
            ? WLS("widget.expiresIn.one")
            : WLS("widget.expiresIn.many", days)
    }
}

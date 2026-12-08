// AppDetailWidget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 应用状态小组件（systemSmall，可配置选一个应用）：图标模糊
// 背景 + 名称 + 到期剩余 + 倒计时环；点倒计时续签全部，
// 点其余区域经深链打开主 App 对应应用。无数据走诚实空态。

import SwiftUI
import WidgetKit

struct AppDetailWidget: Widget {
    static let kind = "LiveStoreAppDetail"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectAppIntent.self,
            provider: SelectAppTimelineProvider()
        ) { entry in
            AppDetailWidgetView(entry: entry)
        }
        .supportedFamilies([.systemSmall])
        .configurationDisplayName("widget.appDetail.name")
        .description("widget.appDetail.description")
        .contentMarginsDisabled()
    }
}

private struct AppDetailWidgetView: View {
    var entry: AppsEntry<SelectAppIntent>

    var body: some View {
        Group {
            if let app = entry.apps.first {
                content(app: app)
                    .widgetURL(app.deepLinkURL)
            } else {
                EmptyWidgetView()
            }
        }
        .containerBackground(for: .widget) {
            backgroundView(app: entry.apps.first)
        }
    }

    private func content(app: AppSnapshot) -> some View {
        GeometryReader { geometry in
            VStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 5) {
                    let imageHeight = geometry.size.height * 0.4
                    AppIconView(icon: app.icon, imageHeight: imageHeight)
                    Text(app.name.uppercased())
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .fixedSize(horizontal: false, vertical: true)
                .widgetAccentable()

                Spacer(minLength: 0)

                HStack(alignment: .center) {
                    expirationLabel(app: app)
                        .lineLimit(2)
                        .lineSpacing(1.0)
                        .minimumScaleFactor(0.5)

                    Spacer()

                    if let days = app.daysRemaining(asOf: entry.date), days >= 0 {
                        Countdown(
                            startDate: app.refreshedDate,
                            endDate: app.expirationDate,
                            currentDate: entry.date
                        )
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .opacity(0.8)
                        .fixedSize(horizontal: true, vertical: false)
                        .offset(x: 5)
                        .invalidatableContent()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .activatesRefreshAllAppsIntent()
                .widgetAccentable()
            }
            .padding()
        }
    }

    private func expirationLabel(app: AppSnapshot) -> some View {
        let value: String
        if let days = app.daysRemaining(asOf: entry.date) {
            switch days {
            case ..<0:
                value = WLS("settings.common.expired")
            case 1:
                value = WLS("widget.day.one")
            default:
                value = WLS("widget.day.many", days)
            }
        } else {
            value = WLS("cert.row.no.expiry")
        }
        return (
            Text(WLS("widget.expiresIn.label") + "\n")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.45))
            + Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        )
    }

    @ViewBuilder
    private func backgroundView(app: AppSnapshot?) -> some View {
        if let app {
            let icon = (app.icon ?? UIImage(named: "LiveStoreIcon")
                ?? UIImage(systemName: "app.fill")!).widgetPreviewSafe
            let tintColor = app.tintColor ?? .gray
            ZStack(alignment: .topTrailing) {
                GeometryReader { geometry in
                    ZStack {
                        Image(uiImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 60, height: 60, alignment: .center)
                            .saturation(1.8)
                            .blur(radius: 5, opaque: true)
                            .scaleEffect(geometry.size.width / 60, anchor: .center)
                        Color(tintColor).opacity(0.45)
                    }
                }
                if let badge = UIImage(named: "LiveStoreIcon") {
                    Image(uiImage: badge.widgetPreviewSafe)
                        .resizable()
                        .frame(width: 26, height: 26)
                        .mask(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding()
                }
            }
        } else {
            LinearGradient(
                colors: [
                    Color(.displayP3, red: 135.0 / 255.0, green: 22.0 / 255.0, blue: 232.0 / 255.0),
                    Color(.displayP3, red: 58.0 / 255.0, green: 8.0 / 255.0, blue: 135.0 / 255.0),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }
}

private struct AppIconView: View {
    let icon: UIImage?
    let imageHeight: CGFloat

    var body: some View {
        let image = (icon ?? UIImage(named: "LiveStoreIcon")
            ?? UIImage(systemName: "app.fill")!).widgetPreviewSafe
        Image(uiImage: image)
            .resizable()
            .aspectRatio(CGSize(width: 1, height: 1), contentMode: .fit)
            .frame(height: imageHeight)
            .luminanceToAlphaInAccentedMode()
            .mask(RoundedRectangle(
                cornerRadius: imageHeight / 5.0, style: .continuous
            ))
            .widgetAccentable()
    }
}

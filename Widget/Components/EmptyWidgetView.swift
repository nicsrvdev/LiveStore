// EmptyWidgetView.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 诚实空态：无快照 / 快照无应用时显示，引导打开主 App 发布
// 数据。不编造应用名、图标或剩余天数充当真实状态。

import SwiftUI
import WidgetKit

struct EmptyWidgetView: View {
    var body: some View {
        VStack(spacing: 4) {
            Text(WLS("widget.empty.title"))
                .font(.system(.body, design: .rounded))
                .fontWeight(.semibold)
                .foregroundStyle(Color.white.opacity(0.85))
            Text(WLS("widget.empty.detail"))
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .padding()
        .unredacted()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(WidgetDataStore.appsDeepLinkURL)
    }
}

// View+Widget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 小组件界面修饰器（与 base View+AltWidget 同款，部署目标
// iOS 17.5 后去掉可用性分支）：倒计时按钮触发续签 intent、
// 翻页按钮、tinted（accented）模式适配。

import SwiftUI
import WidgetKit

extension View {

    /// 点按触发「续签全部应用」widget intent（在主 App 进程执行，
    /// 见 `RefreshAllAppsWidgetIntent`）。
    func activatesRefreshAllAppsIntent() -> some View {
        Button(intent: RefreshAllAppsWidgetIntent()) {
            self
        }
        .buttonStyle(.plain)
    }

    func pageUpButton(widgetID: Int?, widgetKind: String) -> some View {
        Button(intent: PaginationIntent(
            widgetID: widgetID, direction: .up, widgetKind: widgetKind
        )) {
            self
        }
        .buttonStyle(.plain)
    }

    func pageDownButton(widgetID: Int?, widgetKind: String) -> some View {
        Button(intent: PaginationIntent(
            widgetID: widgetID, direction: .down, widgetKind: widgetKind
        )) {
            self
        }
        .buttonStyle(.plain)
    }

    /// tinted 模式下把图标亮度转 alpha 供系统染色；其余模式原样。
    /// 须在 mask 之前调用（先转 alpha 再裁圆角，避免角部溢色）。
    func luminanceToAlphaInAccentedMode() -> some View {
        LuminanceToAlphaWrapper(content: self)
    }
}

private struct LuminanceToAlphaWrapper<Content: View>: View {
    let content: Content
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if renderingMode == .accented {
            content.luminanceToAlpha()
        } else {
            content
        }
    }
}

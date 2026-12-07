import SwiftUI

// MARK: - AppFanSwitch（扇形快切 pill + dock 外观）
//
// 原型：COMPONENT_GUIDELINES §8，类名 `.fanpill` / `.fandock`。
// 右边缘 pill（14×64pt，毛玻璃，圆角左 8pt）；点按弹出 dock
//（毛玻璃，圆角 30pt，内边距 12pt 10pt，纵向 gap 12pt）；
// dock 内应用图标 46×46pt 圆角 12pt；当前应用图标外有呼吸边框
//（2pt 主色描边，breathe 动画 1.8s；减弱动效时动画关闭）。
// Phase 1 只实现点按开关的外观与开关态（原型演示级交互）。
// 三段式滑动手势（渐进召唤 / 上下选择 / 越过弧线回 LC）、弧线、
// 触觉反馈均不在原型内，留 Phase 3 按真实手势规范实现——
// 此处不得把点按当成手势实现。
// dock 内容是真实 guest 列表（业务数据）：Phase 1 无数据时 dock 内
// 显示 AppEmptyState（Pending），不得用演示应用图标冒充。
// 接线点（Phase 3）：手势控制器（FEATURE_INVENTORY §5 · 三阶段风扇快速切换）
// 与 Container guest 列表接线后，dock 内渲染真实应用图标。

struct AppFanSwitch: View {
    @Binding var isDockOpen: Bool
    /// dock 是否有真实应用可显示；false 时 dock 内显示空态（Pending）。
    var hasApps: Bool = false

    init(isDockOpen: Binding<Bool>, hasApps: Bool = false) {
        self._isDockOpen = isDockOpen
        self.hasApps = hasApps
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if isDockOpen {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { isDockOpen = false }
                dock
                    .transition(.scale.combined(with: .opacity))
            }
            edgePill
        }
        .animation(.easeInOut(duration: 0.2), value: isDockOpen)
    }

    private var edgePill: some View {
        Button(action: { isDockOpen.toggle() }) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.ultraThinMaterial)
                .frame(width: 14, height: 64)
                .overlay(
                    Image(systemName: isDockOpen ? "chevron.right" : "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(AppColors.secondaryLabel)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LS("fan.toggle.label"))
    }

    private var dock: some View {
        VStack(spacing: 12) {
            if hasApps {
                // 接线点（Phase 3）：此处渲染真实 guest 图标（46pt），
                // 当前应用图标加呼吸边框。Phase 1 不造演示图标。
                AppEmptyState(
                    title: LS("fan.empty.title"),
                    detail: LS("fan.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §5 · 三阶段风扇快速切换"
                )
            } else {
                AppEmptyState(
                    title: LS("fan.empty.title"),
                    detail: LS("fan.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §5 · 三阶段风扇快速切换"
                )
            }
            Button(action: { isDockOpen = false }) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(width: 30, height: 30)
                    .background(AppColors.insetBackground)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LS("common.close"))
        }
        .padding(.init(top: 12, leading: 10, bottom: 12, trailing: 10))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
        .padding(.trailing, 18)
    }
}

import SwiftUI

// MARK: - AppDaysBadge（剩余天数徽章，绿 / 橙两态）
//
// 原型：COMPONENT_GUIDELINES §6.1，类名 `.daysbadge`。
// pill，字 12.5/600，内边距 5pt 10pt，行高 1.25；
// 正常（演示 >2 天）绿底 rgba(52,199,89,.16) + 字 #1d8a3e（深色 #5fd97a）；
// 警告（演示 2 天）橙底 rgba(255,149,0,.18) + 字 #b25f00（深色 #ffb340）。
// 绿/橙分界天数原型未说明（演示仅显示 6/5 天绿、2 天橙），
// Phase 1 按演示分界：>2 天绿，==2 天橙。
// ⚠️ 0–1 天 / 已过期态原型未定义：本组件不编造红/灰态。
// daysRemaining <= 1 时渲染一个可见的“待定”灰 pill（Pending），
// 真实态待 Phase 2+ 定义；调用方不得用本组件渲染假的剩余天数。

struct AppDaysBadge: View {
    let daysRemaining: Int

    init(daysRemaining: Int) {
        self.daysRemaining = daysRemaining
    }

    var body: some View {
        if daysRemaining > 2 {
            badge(
                text: LS("days.remaining").replacingOccurrences(of: "%lld", with: "\(daysRemaining)"),
                background: AppColors.daysBadgeGreenBackground,
                foreground: AppColors.daysBadgeGreenText
            )
        } else if daysRemaining == 2 {
            badge(
                text: LS("days.remaining").replacingOccurrences(of: "%lld", with: "\(daysRemaining)"),
                background: AppColors.daysBadgeOrangeBackground,
                foreground: AppColors.daysBadgeOrangeText
            )
        } else {
            // 0–1 天 / 已过期：原型未定义，不编造颜色态，可见地标注待定。
            badge(
                text: LS("days.remaining.pending"),
                background: AppColors.insetBackground,
                foreground: AppColors.tertiaryLabel
            )
            .accessibilityLabel(LS("days.remaining.pending.accessibility"))
        }
    }

    private func badge(text: String, background: Color, foreground: Color) -> some View {
        Text(text)
            .font(AppFont.smallSemibold())
            .lineSpacing(12.5 * 0.25)
            .foregroundStyle(foreground)
            .padding(.init(top: 5, leading: 10, bottom: 5, trailing: 10))
            .background(background)
            .clipShape(Capsule())
    }
}

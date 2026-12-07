import SwiftUI

// MARK: - AppTextBack（文字返回）
//
// 原型：COMPONENT_GUIDELINES §1.2，类名 `.textback`；NAVIGATION_MAP §3。
// 蓝色文字返回（chevron + 上级屏名，16pt），无背景。
// 只用于「上级屏名明确且为一级返回」的屏（我的应用、设置）；
// 不要与圆形返回混用在同一屏。
// 行为：调用方传入的 action 应为真实导航栈回退（dismiss），
// 不得写死返回目标——“从哪来回哪去”是 NavigationStack 的栈行为。

struct AppTextBack: View {
    /// 上级屏名，例如“应用”“首页”（NSLocalizedString key 或已本地化文字）。
    let parentTitle: String
    let action: () -> Void

    init(parentTitle: String, action: @escaping () -> Void) {
        self.parentTitle = parentTitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                Text(parentTitle)
                    .font(.system(size: 16))
            }
            .foregroundStyle(AppColors.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LS("common.back.to") + " " + parentTitle)
    }
}

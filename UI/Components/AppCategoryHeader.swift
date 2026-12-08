import SwiftUI

// MARK: - AppCategoryHeader（设置大类头）
//
// 原型：COMPONENT_GUIDELINES §9（`.cathead`），SCREEN_INVENTORY Screen 3。
// 30×30pt 图标（圆角 8pt）+ 标题 18/700 + 右侧折叠 chevron。
// Phase 7 Wave 2：图标换真实 LC/SS 图标 asset（`LCAppIcon` /
// `SSAppIcon`，源自 base LiveStore-rename 同名 imageset，
// 不再用 SF Symbol 渐变占位）；整行可点折叠/展开，状态由
// 调用方持久化。默认展开（与原型一致）。

struct AppCategoryHeader: View {
    let title: String
    /// 图标 asset 名（LCAppIcon / SSAppIcon）。
    let imageName: String
    let isExpanded: Bool
    let action: () -> Void

    init(title: String, imageName: String, isExpanded: Bool, action: @escaping () -> Void) {
        self.title = title
        self.imageName = imageName
        self.isExpanded = isExpanded
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(imageName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title)
                    .font(AppFont.title3())
                    .foregroundStyle(AppColors.label)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? LS("settings.category.expanded") : LS("settings.category.collapsed"))
    }
}

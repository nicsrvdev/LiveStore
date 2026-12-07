import SwiftUI

// MARK: - AppCard（首页应用卡，列表 + 网格变体）
//
// 原型：COMPONENT_GUIDELINES §2.5，类名 `.appcard`。
// 白底圆角 16pt，内边距 12pt 14pt，gap 12pt；图标 52×52pt 圆角 12pt
// （渐变底 + 28pt 白图标）；名称 16.5/600（单行省略）；副标题 13pt 次要文字；
// 右侧剩余天数徽章（AppDaysBadge）。
// 网格变体：两列网格，卡片改纵向排列（图标在上、文字在下）。
// 注意：原型应用卡不可点、无应用详情页（缺失，见 docs/UI_SKELETON.md）。
// Phase 1 因此不给卡片加跳转；详情页待 Phase 2+ 决策后接线。
// 接线点（Phase 2+）：Core/Container 提供真实 guest 列表后，
// HomeView 以真实数据构造本组件；iconGradient 由应用图标派生，
// 不得使用原型演示应用的渐变色冒充真实数据。

struct AppCard: View {
    enum Layout {
        case list
        case grid
    }

    let name: String
    let subtitle: String
    /// 剩余天数（nil = 未知，不渲染徽章）。
    /// 0–1 天 / 已过期态原型未定义，见 AppDaysBadge 注释。
    let daysRemaining: Int?
    /// 应用图标渐变（由真实应用图标派生；Phase 1 占位用 accent 单色）。
    let iconGradient: [Color]
    let iconSystemImage: String
    let layout: Layout

    init(
        name: String,
        subtitle: String,
        daysRemaining: Int?,
        iconGradient: [Color] = [AppColors.accent],
        iconSystemImage: String = "app.fill",
        layout: Layout = .list
    ) {
        self.name = name
        self.subtitle = subtitle
        self.daysRemaining = daysRemaining
        self.iconGradient = iconGradient
        self.iconSystemImage = iconSystemImage
        self.layout = layout
    }

    var body: some View {
        switch layout {
        case .list:
            HStack(spacing: 12) {
                appIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(AppColors.label)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(AppFont.secondary())
                        .foregroundStyle(AppColors.secondaryLabel)
                        .lineLimit(1)
                }
                Spacer()
                if let daysRemaining {
                    AppDaysBadge(daysRemaining: daysRemaining)
                }
            }
            .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
            .background(AppColors.groupBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .grid:
            VStack(alignment: .leading, spacing: 8) {
                appIcon
                Text(name)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(AppColors.label)
                    .lineLimit(1)
                Text(subtitle)
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
                    .lineLimit(1)
                if let daysRemaining {
                    AppDaysBadge(daysRemaining: daysRemaining)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(AppColors.groupBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var appIcon: some View {
        Image(systemName: iconSystemImage)
            .font(.system(size: 28))
            .foregroundStyle(.white)
            .frame(width: 52, height: 52)
            .background(
                LinearGradient(
                    colors: iconGradient.count > 1 ? iconGradient : [iconGradient[0], iconGradient[0]],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

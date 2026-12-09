import SwiftUI

// MARK: - AppCard（首页应用卡，列表 + 网格变体）
//
// 原型：COMPONENT_GUIDELINES §2.5，类名 `.appcard`。
// 白底圆角 16pt，内边距 12pt 14pt，gap 12pt；图标 52×52pt 圆角 12pt
// （渐变底 + 28pt 白图标）；名称 16.5/600（单行省略）；副标题 13pt 次要文字；
// 右侧剩余天数徽章（AppDaysBadge）。
// 网格变体：两列网格，卡片改纵向排列（图标在上、文字在下）。
// 图标网格变体（srv UI 清单 6，LC 式排列）：无卡片底，
// 图标占满格宽（圆角约边长 1/4），下方居中名称
// （footnote、最多两行、预留两行高对齐），不显示副标题
// 与天数徽章；点按 / 长按仍由调用方挂在外层。
// Phase 7 Wave 3：点按启动与长按菜单由调用方以手势 /
// contextMenu 挂在本组件外层；图标优先真实图标数据
// （客人 bundle 图标文件 / 数据库 iconData），缺失才占位。

struct AppCard: View {
    enum Layout {
        case list
        case grid
        /// LC 式图标网格：图标 + 名称，无卡片。
        case icons
    }

    let name: String
    let subtitle: String
    /// 剩余天数（nil = 未知，不渲染徽章；0–1 天时徽章显示「即将到期」）。
    let daysRemaining: Int?
    /// 应用图标渐变（由真实应用图标派生；Phase 1 占位用 accent 单色）。
    let iconGradient: [Color]
    let iconSystemImage: String
    /// 真实应用图标数据；nil 或解码失败时显示占位图标。
    let iconData: Data?
    let layout: Layout

    init(
        name: String,
        subtitle: String,
        daysRemaining: Int?,
        iconGradient: [Color] = [AppColors.accent],
        iconSystemImage: String = "app.fill",
        iconData: Data? = nil,
        layout: Layout = .list
    ) {
        self.name = name
        self.subtitle = subtitle
        self.daysRemaining = daysRemaining
        self.iconGradient = iconGradient
        self.iconSystemImage = iconSystemImage
        self.iconData = iconData
        self.layout = layout
    }

    var body: some View {
        switch layout {
        case .list:
            HStack(spacing: 12) {
                appIcon(flexible: false)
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
                appIcon(flexible: false)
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
        case .icons:
            VStack(spacing: 6) {
                appIcon(flexible: true)
                Text(name)
                    .font(.footnote)
                    .foregroundStyle(AppColors.label)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .top)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 应用图标：列表 / 卡片网格固定 52pt；图标网格占满
    /// 格宽保持正方形（圆角随之放大，约边长 1/4，LC 观感）。
    @ViewBuilder
    private func appIcon(flexible: Bool) -> some View {
        Group {
            if let iconData, let uiImage = UIImage(data: iconData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholderIcon
            }
        }
        .frame(width: flexible ? nil : 52, height: flexible ? nil : 52)
        .frame(maxWidth: flexible ? .infinity : nil)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(
            cornerRadius: flexible ? 15 : 12, style: .continuous
        ))
    }

    private var placeholderIcon: some View {
        Image(systemName: iconSystemImage)
            .font(.system(size: 28))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                LinearGradient(
                    colors: iconGradient.count > 1 ? iconGradient : [iconGradient[0], iconGradient[0]],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }
}

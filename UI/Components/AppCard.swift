import SwiftUI

// MARK: - AppCard（首页客人应用卡，列表 + 网格变体）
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
// 图标尺寸三档（srv 2026-12-10）：大 / 中 / 小作用于
// 首页客人应用图标，布局菜单选择并持久化；中档即上述
// 原有尺寸（默认，视觉不变），大档图标 / 字号放大且
// 网格列数减少，小档反之。尺寸度量集中在 IconSize。

struct AppCard: View {
    enum Layout {
        case list
        case grid
        /// LC 式图标网格：图标 + 名称，无卡片。
        case icons
    }

    /// 客人应用图标尺寸档位（大 / 中 / 小）。
    /// 中档为原有尺寸默认值；度量供 HomeView 网格列数 /
    /// 间距与本组件图标 / 字号共用，保证两处一致。
    enum IconSize: CaseIterable {
        case small
        case medium
        case large

        /// 持久化值（Configuration.homeIconSize）。
        var storageValue: String {
            switch self {
            case .small: return "small"
            case .medium: return "medium"
            case .large: return "large"
            }
        }

        /// 由持久化值还原；未知 / 旧值回退中档，不崩。
        init(storageValue: String) {
            switch storageValue {
            case "small": self = .small
            case "large": self = .large
            default: self = .medium
            }
        }

        /// 列表 / 卡片网格的固定图标边长（中档 52 为原值）。
        var fixedIconSide: CGFloat {
            switch self {
            case .small: return 40
            case .medium: return 52
            case .large: return 68
            }
        }

        /// 固定图标圆角（约边长 1/4，中档 12 为原值）。
        var fixedIconCornerRadius: CGFloat {
            switch self {
            case .small: return 9
            case .medium: return 12
            case .large: return 16
            }
        }

        /// 图标网格（占满格宽）圆角，随格宽档位缩放
        /// （中档 15 为原值）。
        var flexibleIconCornerRadius: CGFloat {
            switch self {
            case .small: return 12
            case .medium: return 15
            case .large: return 18
            }
        }

        /// 占位图标字形大小（中档 28 为原值），随图标缩放，
        /// 图标网格与固定图标共用同一档位值。
        var placeholderGlyphSize: CGFloat {
            switch self {
            case .small: return 22
            case .medium: return 28
            case .large: return 36
            }
        }

        /// 列表 / 卡片名称字号（中档 16.5 为原值）。
        var nameFontSize: CGFloat {
            switch self {
            case .small: return 15
            case .medium: return 16.5
            case .large: return 18
            }
        }

        /// 列表 / 卡片副标题字号（中档 13 为原值）。
        var subtitleFontSize: CGFloat {
            switch self {
            case .small: return 12
            case .medium: return 13
            case .large: return 14
            }
        }

        /// 图标网格名称字体（中档 footnote 为原值；小档
        /// caption 配六列窄格，大档 subheadline 配四列宽格）。
        var iconsNameFont: Font {
            switch self {
            case .small: return .caption
            case .medium: return .footnote
            case .large: return .subheadline
            }
        }

        /// 图标网格名称预留高度（两行对齐，中档 34 为原值，
        /// 随字号缩放防大档截断第二行）。
        var iconsNameMinHeight: CGFloat {
            switch self {
            case .small: return 30
            case .medium: return 34
            case .large: return 42
            }
        }

        /// 卡片网格列数：大档一列（大卡）、中档两列（原值）、
        /// 小档三列紧凑卡。
        var cardColumnCount: Int {
            switch self {
            case .small: return 3
            case .medium: return 2
            case .large: return 1
            }
        }

        /// 图标网格列数：大档四列、中档五列（原值）、
        /// 小档六列。
        var iconsColumnCount: Int {
            switch self {
            case .small: return 6
            case .medium: return 5
            case .large: return 4
            }
        }

        /// 卡片网格间距（中档 12 为原值）。
        var cardGridSpacing: CGFloat {
            switch self {
            case .small: return 10
            case .medium: return 12
            case .large: return 12
            }
        }

        /// 图标网格列距（中档 16 为原值）。
        var iconsColumnSpacing: CGFloat {
            switch self {
            case .small: return 12
            case .medium: return 16
            case .large: return 18
            }
        }

        /// 图标网格行距（中档 12 为原值）。
        var iconsRowSpacing: CGFloat {
            switch self {
            case .small: return 10
            case .medium: return 12
            case .large: return 14
            }
        }

        /// 卡片内边距（中档列表 12/14、卡片 12 为原值；
        /// 大档放宽、小档收紧与图标比例协调）。
        var cardPadding: CGFloat {
            switch self {
            case .small: return 10
            case .medium: return 12
            case .large: return 14
            }
        }

        /// 运行中指示点直径（中档 10 为原值），随图标缩放。
        var runningDotSize: CGFloat {
            switch self {
            case .small: return 8
            case .medium: return 10
            case .large: return 12
            }
        }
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
    /// 客人应用图标尺寸档位；默认中档（原有尺寸）。
    let iconSize: IconSize

    init(
        name: String,
        subtitle: String,
        daysRemaining: Int?,
        iconGradient: [Color] = [AppColors.accent],
        iconSystemImage: String = "app.fill",
        iconData: Data? = nil,
        layout: Layout = .list,
        iconSize: IconSize = .medium
    ) {
        self.name = name
        self.subtitle = subtitle
        self.daysRemaining = daysRemaining
        self.iconGradient = iconGradient
        self.iconSystemImage = iconSystemImage
        self.iconData = iconData
        self.layout = layout
        self.iconSize = iconSize
    }

    var body: some View {
        switch layout {
        case .list:
            HStack(spacing: iconSize.cardPadding) {
                appIcon(flexible: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(
                            size: iconSize.nameFontSize, weight: .semibold
                        ))
                        .foregroundStyle(AppColors.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(subtitle)
                        .font(.system(size: iconSize.subtitleFontSize))
                        .foregroundStyle(AppColors.secondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                if let daysRemaining {
                    AppDaysBadge(daysRemaining: daysRemaining)
                }
            }
            .padding(.init(
                top: iconSize.cardPadding,
                leading: iconSize.cardPadding + 2,
                bottom: iconSize.cardPadding,
                trailing: iconSize.cardPadding + 2
            ))
            .background(AppColors.groupBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .grid:
            VStack(alignment: .leading, spacing: 8) {
                appIcon(flexible: false)
                Text(name)
                    .font(.system(
                        size: iconSize.nameFontSize, weight: .semibold
                    ))
                    .foregroundStyle(AppColors.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: iconSize.subtitleFontSize))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let daysRemaining {
                    AppDaysBadge(daysRemaining: daysRemaining)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(iconSize.cardPadding)
            .background(AppColors.groupBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .icons:
            VStack(spacing: 6) {
                appIcon(flexible: true)
                Text(name)
                    .font(iconSize.iconsNameFont)
                    .foregroundStyle(AppColors.label)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: iconSize.iconsNameMinHeight,
                        alignment: .top
                    )
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 应用图标：列表 / 卡片网格按档位固定边长；图标网格
    /// 占满格宽保持正方形（列数随档位变化即图标变大 /
    /// 变小，圆角随之缩放，约边长 1/4，LC 观感）。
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
        .frame(
            width: flexible ? nil : iconSize.fixedIconSide,
            height: flexible ? nil : iconSize.fixedIconSide
        )
        .frame(maxWidth: flexible ? .infinity : nil)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(
            cornerRadius: flexible
                ? iconSize.flexibleIconCornerRadius
                : iconSize.fixedIconCornerRadius,
            style: .continuous
        ))
    }

    private var placeholderIcon: some View {
        Image(systemName: iconSystemImage)
            .font(.system(size: iconSize.placeholderGlyphSize))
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

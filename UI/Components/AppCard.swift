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
// 运行中客人角标（srv 2026-12-10，2026-12-11 去除
// 左侧绿色呼吸灯）：仅右上角骑可点按的红色关闭角标；
// 角标挂在图标本体上，三种布局共用同一位置口径，
// 不再挂卡片右上角。关闭动作由调用方注入，点按角标
// 走 Button 手势，优先于卡片外层的点按启动。
// 可更新客人徽标（srv 2026-12-10 软件源更新改版）：
// 图标下方中间骑更新箭头，点按直接更新；更新中箭头
// 位置同高度内改显进度条（真实下载进度或不定进度，
// 口径见 SourceUpdateBadge）。与关闭角标（右上角）
// 锚点互不冲突；拖动 / 重新排序
// 时由调用方不传状态，徽标不渲染不响应。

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

        /// 关闭角标可见直径，随图标缩放；骑在图标右上角，
        /// 只占角部、不遮图标主体（小档图标 40 时角标 16，
        /// 中心压角、半个在图标外）。
        var closeBadgeSize: CGFloat {
            switch self {
            case .small: return 16
            case .medium: return 18
            case .large: return 20
            }
        }

        /// 关闭角标点按热区边长（可见角标居中）：三档
        /// 均 ≥30pt，明显大于可见直径防误触启动；热区
        /// 中心压图标右上角，向外只伸出半个热区，不整片
        /// 压住相邻格 / 名称区。
        var closeBadgeHitSize: CGFloat {
            switch self {
            case .small: return 30
            case .medium: return 32
            case .large: return 36
            }
        }

        /// 更新箭头可见直径（与关闭角标同档位口径）；
        /// 更新中进度条占同一高度槽，不撑高卡片。
        var updateBadgeSize: CGFloat { closeBadgeSize }

        /// 更新箭头点按热区边长（与关闭角标同口径）：
        /// 中心压图标下边缘中点，向下伸出半个热区。
        var updateBadgeHitSize: CGFloat { closeBadgeHitSize }

        /// 更新进度条宽度：居中于图标下方，不超过最小
        /// 图标边长（小档固定图标 40），三档随图标缩放。
        var updateProgressBarWidth: CGFloat {
            switch self {
            case .small: return 26
            case .medium: return 32
            case .large: return 38
            }
        }

        /// 更新进度条厚度（箭头高度槽内居中）。
        var updateProgressBarHeight: CGFloat {
            switch self {
            case .small: return 5
            case .medium: return 6
            case .large: return 6
            }
        }
    }

    /// 运行中角标显隐与锚点（纯逻辑，单测钉死）：
    /// 关闭角标锚图标右上角，仅运行中显示，且需调用方
    /// 注入关闭动作（无动作不渲染假按钮）。左侧绿色
    /// 呼吸灯已按 srv 2026-12-11 要求去除，不再渲染。
    enum RunningBadgeLayout {
        /// 关闭角标锚点（图标坐标系比例）：右上角。
        static let closeBadgeAnchor = CGPoint(x: 1, y: 0)
        /// 更新徽标锚点（图标坐标系比例）：下边缘中点
        /// （图标下方中间），与关闭角标不冲突。
        static let updateBadgeAnchor = CGPoint(x: 0.5, y: 1)

        static func showsCloseBadge(
            isRunning: Bool,
            hasCloseAction: Bool
        ) -> Bool {
            isRunning && hasCloseAction
        }

        /// 更新徽标显隐：无状态不渲染；可更新态需调用方
        /// 注入更新动作（无动作不渲染假按钮）；更新中
        /// 进度条只呈现、不响应，无动作也显示。
        static func showsUpdateBadge(
            state: SourceUpdateBadgeState?,
            hasUpdateAction: Bool
        ) -> Bool {
            switch state {
            case .none:
                return false
            case .available:
                return hasUpdateAction
            case .updating:
                return true
            }
        }
    }

    /// 桌面图标加边框（P8-063，srv 2026-12-12）：
    /// 外观设置开关 `lcFrameShortcutIcons` 开时首页
    /// 图标描边，关时无边框。边框样式为纯逻辑，单测钉死；
    /// 视图只按结果渲染，不另行判断开关。
    enum IconBorder {
        /// 线宽 1pt：与 AppDashedAddButton 的 1pt 实线
        /// 描边、续签提醒药丸的 1pt 描边同口径。
        static let lineWidth: CGFloat = 1
        /// 描边颜色：系统分割线色（AppColors.separator），
        /// 深浅模式自适应，不自造新色。
        static var color: Color { AppColors.separator }

        /// 开关关时无边框（nil）；开时描边圆角与图标
        /// 圆角一致——固定图标（列表 / 卡片网格）用
        /// fixedIconCornerRadius，图标网格用
        /// flexibleIconCornerRadius，三档随图标缩放。
        static func cornerRadius(
            framed: Bool,
            flexible: Bool,
            iconSize: IconSize
        ) -> CGFloat? {
            guard framed else { return nil }
            return flexible
                ? iconSize.flexibleIconCornerRadius
                : iconSize.fixedIconCornerRadius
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
    /// 是否运行中：true 时图标右上角显示关闭角标
    /// （需同时注入关闭动作）。
    let isRunning: Bool
    /// 关闭进行中：角标禁用防重复点按，关闭完成 /
    /// 失败后由调用方复位。
    let isClosingRunningApp: Bool
    /// 点按关闭角标的动作（关闭该运行中客人）；
    /// nil 时不渲染关闭角标。
    let onCloseRunningApp: (() -> Void)?
    /// 更新徽标状态（图标下方中间箭头 / 进度条）；
    /// nil 时不渲染（无更新，或拖动 / 重新排序中）。
    let updateState: SourceUpdateBadgeState?
    /// 点按更新箭头的动作（直接更新该客人）；
    /// nil 时可更新态不渲染箭头。
    let onUpdate: (() -> Void)?
    /// 更新箭头无障碍标签（调用方带目标版本组装）；
    /// nil 时按应用名回落。
    let updateAccessibilityLabel: String?
    /// 桌面图标加边框（P8-063）：true 时图标描边，
    /// false 时无边框。默认读外观设置开关
    /// `Configuration.lcFrameShortcutIcons`（与调用方
    /// 读 `homeIconSize` 后传档位同口径：配置在调用方
    /// 或默认值处读，AppCard 只收 plain 值）；测试可
    /// 显式注入。快照语义：开关切换后下次重建卡片时
    /// 生效（回首页即重建，与图标档位一致）。
    let showIconBorder: Bool
    /// 图标网格图标缩放（0.7–1.0，默认 1.0；仅图标网格
    /// 布局生效，列表 / 卡片网格忽略，P8-063）。
    let iconGridScale: CGFloat

    init(
        name: String,
        subtitle: String,
        daysRemaining: Int?,
        iconGradient: [Color] = [AppColors.accent],
        iconSystemImage: String = "app.fill",
        iconData: Data? = nil,
        layout: Layout = .list,
        iconSize: IconSize = .medium,
        isRunning: Bool = false,
        isClosingRunningApp: Bool = false,
        onCloseRunningApp: (() -> Void)? = nil,
        updateState: SourceUpdateBadgeState? = nil,
        onUpdate: (() -> Void)? = nil,
        updateAccessibilityLabel: String? = nil,
        showIconBorder: Bool = Configuration().lcFrameShortcutIcons,
        iconGridScale: CGFloat = CGFloat(Configuration().homeIconGridScale)
    ) {
        self.name = name
        self.subtitle = subtitle
        self.daysRemaining = daysRemaining
        self.iconGradient = iconGradient
        self.iconSystemImage = iconSystemImage
        self.iconData = iconData
        self.layout = layout
        self.iconSize = iconSize
        self.isRunning = isRunning
        self.isClosingRunningApp = isClosingRunningApp
        self.onCloseRunningApp = onCloseRunningApp
        self.updateState = updateState
        self.onUpdate = onUpdate
        self.updateAccessibilityLabel = updateAccessibilityLabel
        self.showIconBorder = showIconBorder
        self.iconGridScale = iconGridScale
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
                // 图标网格图标缩放（P8-063）：按滑块比例缩
                // 放图标本体（含边框），布局占位不变、名
                // 称位置不动；列表 / 卡片网格不用此值。
                appIcon(flexible: true)
                    .scaleEffect(iconGridScale)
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
        // 桌面图标加边框（P8-063）：开关开时描边，圆角
        // 与图标圆角一致；关时无边框。描边画在裁剪后、
        // 角标之下：strokeBorder 收进图标内沿，不撑大
        // 布局；关闭 / 更新角标仍骑在边框之上。
        .overlay {
            if let cornerRadius = IconBorder.cornerRadius(
                framed: showIconBorder,
                flexible: flexible,
                iconSize: iconSize
            ) {
                RoundedRectangle(
                    cornerRadius: cornerRadius,
                    style: .continuous
                )
                .strokeBorder(
                    IconBorder.color,
                    lineWidth: IconBorder.lineWidth
                )
            }
        }
        // 关闭角标挂图标本体（clip 之后不被图标圆角
        // 裁掉），骑右上角：overlay 对齐先把角标放进
        // 图标内侧，再偏移半个热区，使其中心正压角上。
        .overlay(alignment: .topTrailing) {
            if RunningBadgeLayout.showsCloseBadge(
                isRunning: isRunning,
                hasCloseAction: onCloseRunningApp != nil
            ), let onCloseRunningApp {
                closeBadgeButton(action: onCloseRunningApp)
                    .offset(
                        x: iconSize.closeBadgeHitSize / 2,
                        y: -iconSize.closeBadgeHitSize / 2
                    )
            }
        }
        // 更新徽标骑图标下边缘中点（图标下方中间）：
        // overlay 先贴下边缘内侧，再下移半个槽高使槽
        // 中心正压下边缘；箭头与进度条共用同一槽高。
        .overlay(alignment: .bottom) {
            if RunningBadgeLayout.showsUpdateBadge(
                state: updateState,
                hasUpdateAction: onUpdate != nil
            ), let updateState {
                updateBadge(state: updateState)
                    .offset(y: iconSize.updateBadgeHitSize / 2)
            }
        }
    }

    /// 更新徽标：可更新态为强调色圆底白下箭头按钮
    /// （Button 优先于卡片点按启动，点箭头只更新）；
    /// 更新中为同槽高进度条，不拦截点按（点卡片仍
    /// 可启动当前版本）。
    @ViewBuilder
    private func updateBadge(state: SourceUpdateBadgeState) -> some View {
        switch state {
        case .available:
            if let onUpdate {
                Button(action: onUpdate) {
                    ZStack {
                        Circle()
                            .fill(AppColors.accent)
                            .frame(
                                width: iconSize.updateBadgeSize,
                                height: iconSize.updateBadgeSize
                            )
                            .overlay(
                                Circle().stroke(Color.white, lineWidth: 1.5)
                            )
                            .shadow(
                                color: Color.black.opacity(0.25),
                                radius: 2, x: 0, y: 1
                            )
                        Image(systemName: "arrow.down")
                            .font(.system(
                                size: iconSize.updateBadgeSize * 0.5,
                                weight: .bold
                            ))
                            .foregroundStyle(.white)
                    }
                    .frame(
                        width: iconSize.updateBadgeHitSize,
                        height: iconSize.updateBadgeHitSize
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    updateAccessibilityLabel
                        ?? String(
                            format: LS("home.update.accessibility.name"),
                            name
                        )
                )
            }
        case .updating(let progress):
            UpdateProgressBarView(
                progress: progress,
                width: iconSize.updateProgressBarWidth,
                height: iconSize.updateProgressBarHeight
            )
            .frame(
                width: iconSize.updateBadgeHitSize,
                height: iconSize.updateBadgeHitSize
            )
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(
                format: LS("home.update.updating.accessibility"),
                name
            ))
            .accessibilityValue(
                progress.map { "\(Int(($0 * 100).rounded()))%" } ?? ""
            )
        }
    }

    /// 关闭角标：红色圆底白 ×（与多任务红 × 同语义），
    /// 可见直径 closeBadgeSize、热区 closeBadgeHitSize
    /// 居中放大。Button 手势优先于卡片外层点按启动，
    /// 点角标只关闭、不打开应用；长按菜单仍挂卡片外层。
    private func closeBadgeButton(
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(AppColors.danger)
                    .frame(
                        width: iconSize.closeBadgeSize,
                        height: iconSize.closeBadgeSize
                    )
                    .overlay(
                        Circle().stroke(Color.white, lineWidth: 1.5)
                    )
                    .shadow(
                        color: Color.black.opacity(0.25),
                        radius: 2, x: 0, y: 1
                    )
                if isClosingRunningApp {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                } else {
                    Image(systemName: "xmark")
                        .font(.system(
                            size: iconSize.closeBadgeSize * 0.45,
                            weight: .bold
                        ))
                        .foregroundStyle(.white)
                }
            }
            .frame(
                width: iconSize.closeBadgeHitSize,
                height: iconSize.closeBadgeHitSize
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isClosingRunningApp)
        .accessibilityLabel(String(
            format: LS("home.running.close.accessibility"),
            name
        ))
    }

    private var placeholderIcon: some View {
        Image(systemName: iconSystemImage)
            .font(.system(size: iconSize.placeholderGlyphSize))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                LinearGradient(
                    colors: iconGradient.count > 1 ? iconGradient : [iconGradient.first ?? .gray, iconGradient.first ?? .gray],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }
}

/// 更新进度条（图标下方箭头槽高内居中）：有真实下载
/// 进度时按比例填充；无真实进度（下载阶段之外 / 进度
/// 归属不明）时为不定进度——一段强调色在轨道内往返
/// 滑动，不冒充百分比。系统「减弱动态效果」开启时
/// 不定段静止居中。不拦截点按，无障碍语义由调用方承担。
private struct UpdateProgressBarView: View {
    /// 真实进度 0...1；nil 为不定进度。
    let progress: Double?
    let width: CGFloat
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSliding = false

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(AppColors.secondaryLabel.opacity(0.35))
                .overlay(
                    Capsule().stroke(Color.white.opacity(0.7), lineWidth: 0.5)
                )
            if let progress {
                Capsule()
                    .fill(AppColors.accent)
                    .frame(width: width * CGFloat(progress))
            } else {
                Capsule()
                    .fill(AppColors.accent)
                    .frame(width: width * 0.4)
                    .offset(
                        x: reduceMotion
                            ? width * 0.3
                            : (isSliding ? width * 0.6 : 0)
                    )
            }
        }
        .frame(width: width, height: height)
        .shadow(color: Color.black.opacity(0.2), radius: 1.5, x: 0, y: 0.5)
        .onAppear {
            guard progress == nil, !reduceMotion else { return }
            withAnimation(
                .easeInOut(duration: 0.9)
                    .repeatForever(autoreverses: true)
            ) {
                isSliding = true
            }
        }
    }
}

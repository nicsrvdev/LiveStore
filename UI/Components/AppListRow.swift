import SwiftUI

// MARK: - AppListRow（列表行，含全部变体槽）
//
// 原型：COMPONENT_GUIDELINES §2.2，类名 `.row`。
// 全应用只实现一次：行高、内边距、分割线、chevron 样式统一；
// 新行类型先判断能否用现有变体拼出，不能再新增变体并登记。
// 形态：最小高 44pt，内边距 9pt 14pt，gap 10pt，主文字 16pt，
// 右侧值 15pt 次要文字，chevron 8×14pt 第三级文字色。
//
// 变体（同一组件的不同内容槽）：
//  - plain：整行可点（带或不带 chevron）
//  - danger：红色文字（删除证书、退出登录），无 chevron
//  - link：蓝色文字（刷新证书、清除通知、导出类），无 chevron
//  - keyValue：左次要文字 / 右主色值（关于致谢、账户页）
//  - icon：左侧 29pt 彩色圆角图标（圆角 7pt，图标 17×17pt 白）
//  - toggle：右侧开关（AppToggle）
//  - valuePicker：右侧值 + 上下小 chevron
//  - check：右侧蓝色粗 ✓（选中）或空（未选中）
//  - textOnly：无右侧元素（纯文本行）
//  - stepper：右侧步进器（带数字显示，见 AppStepper）
//  - slider：右侧滑杆 + 值文字（见 AppSlider）
//  - segmented：右侧分段控件（见 AppSegmentedControl）
//  - colorDot：右侧颜色点 + chevron（见 AppColorDot）
//
// 死端规则（硬性）：不得保留“有箭头、无反应”的行——
// 要么去掉 chevron 并标注「即将推出」（pending: true），
// 要么 disabled 配门控说明（isDisabled + 门控说明由调用方在行下放 AppFootnote）。
// 本组件用 pending 参数在行尾显示一个可见的「即将推出」胶囊。
//
// 实现注意：只有 action != nil 的行才包 Button；无 action 的行
//（开关行、步进器行等）直接渲染内容，否则 Button 的 disabled 环境
// 会连带禁用行内的 Toggle / Stepper 等交互控件。

/// 设置搜索高亮锚点环境：详情页注入当前高亮条目的 anchorKey，
/// 行据此定位（ScrollViewReader id）并高亮，数秒后由详情页清除。
private struct SettingsHighlightAnchorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsHighlightAnchor: String? {
        get { self[SettingsHighlightAnchorKey.self] }
        set { self[SettingsHighlightAnchorKey.self] = newValue }
    }
}

extension View {
    /// 注入当前搜索高亮锚点（设置详情页 / 设置首页权限区）。
    func settingsHighlightAnchor(_ anchor: String?) -> some View {
        environment(\.settingsHighlightAnchor, anchor)
    }

    /// 把本视图登记为搜索定位锚点：id 供滚动定位，命中当前
    /// 高亮锚点时背景高亮。
    func settingsSearchAnchor(_ anchor: String) -> some View {
        modifier(SettingsSearchAnchorModifier(anchor: anchor))
    }
}

private struct SettingsSearchAnchorModifier: ViewModifier {
    let anchor: String
    @Environment(\.settingsHighlightAnchor) private var highlighted

    func body(content: Content) -> some View {
        content
            .id(anchor)
            .background(
                highlighted == anchor
                    ? AppColors.accent.opacity(0.18) : Color.clear
            )
            .animation(.easeInOut(duration: 0.3), value: highlighted)
    }
}

struct AppListRow: View {
    enum Style {
        case plain
        case danger
        case link
        case keyValue
        case textOnly
    }

    enum Trailing {
        case none
        case chevron
        case value(String)
        case valuePicker(String)
        case check(Bool)
        case toggle(Binding<Bool>)
        case stepper(Binding<Int>, ClosedRange<Int>, String)
        case slider(Binding<Double>, ClosedRange<Double>, String)
        case segmented([String], Binding<Int>)
        case colorDot(Color)
    }

    let title: String
    /// 设置搜索定位锚点（通常即标题文案键）；nil 不参与定位。
    let anchorKey: String?
    let subtitle: String?
    let style: Style
    let trailing: Trailing
    /// 左侧 29pt 彩色图标（icon 变体）：图标名 + 底色。
    let icon: (systemImage: String, background: Color)?
    /// 死端行标注：行尾显示「即将推出」胶囊，chevron 必须为 false。
    let pending: Bool
    let isDisabled: Bool
    /// 动作进行中（P8-013）：行尾显示 spinner 并禁用点按，
    /// 让保存 / 确认类动作在行内就有进行中指示，不只变灰。
    let isBusy: Bool
    let showsDivider: Bool
    let action: (() -> Void)?

    init(
        title: String,
        anchorKey: String? = nil,
        subtitle: String? = nil,
        style: Style = .plain,
        trailing: Trailing = .chevron,
        icon: (systemImage: String, background: Color)? = nil,
        pending: Bool = false,
        isDisabled: Bool = false,
        isBusy: Bool = false,
        showsDivider: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.anchorKey = anchorKey
        self.subtitle = subtitle
        self.style = style
        self.trailing = trailing
        self.icon = icon
        self.pending = pending
        self.isDisabled = isDisabled
        self.isBusy = isBusy
        self.showsDivider = showsDivider
        self.action = action
    }

    private var titleColor: Color {
        switch style {
        case .danger: return AppColors.danger
        case .link: return AppColors.accent
        case .plain, .keyValue, .textOnly: return AppColors.label
        }
    }

    var body: some View {
        if let anchorKey {
            rowBody.settingsSearchAnchor(anchorKey)
        } else {
            rowBody
        }
    }

    private var rowBody: some View {
        VStack(spacing: 0) {
            if let action {
                Button(action: action) {
                    rowContent
                }
                .buttonStyle(.plain)
                .disabled(isDisabled || isBusy)
            } else {
                rowContent
            }
            if showsDivider {
                Divider()
                    .padding(.leading, icon == nil ? 14 : 53)
            }
        }
        // 进行中不压暗：spinner 必须看得清（isDisabled 常与 isBusy 同传）。
        .opacity(isDisabled && !isBusy ? 0.6 : 1.0)
    }

    private var rowContent: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(icon.background)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(style == .keyValue ? AppFont.secondary() : AppFont.body())
                    .foregroundStyle(style == .keyValue ? AppColors.secondaryLabel : titleColor)
                    .multilineTextAlignment(.leading)
                if let subtitle {
                    Text(subtitle)
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
            }
            Spacer()
            if pending {
                Text(LS("common.pending"))
                    .font(AppFont.tiny())
                    .fontWeight(.semibold)
                    .foregroundStyle(AppColors.tertiaryLabel)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppColors.insetBackground)
                    .clipShape(Capsule())
            }
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            trailingView
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailingView: some View {
        switch trailing {
        case .none:
            EmptyView()
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppColors.tertiaryLabel)
        case .value(let value):
            Text(value)
                .font(AppFont.value())
                .foregroundStyle(AppColors.accent)
        case .valuePicker(let value):
            HStack(spacing: 4) {
                Text(value)
                    .font(AppFont.value())
                    .foregroundStyle(AppColors.secondaryLabel)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
            }
        case .check(let checked):
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(AppColors.accent)
            }
        case .toggle(let binding):
            AppToggle(isOn: binding)
        case .stepper(let binding, let range, let unit):
            AppStepper(value: binding, range: range, unit: unit)
        case .slider(let binding, let range, let valueText):
            AppSlider(value: binding, range: range, valueText: valueText)
        case .segmented(let options, let selection):
            AppSegmentedControl(options: options, selection: selection)
        case .colorDot(let color):
            AppColorDot(color: color)
        }
    }
}

/// 动作状态行（P8-013）：紧贴动作所在卡片下方显示进行中 /
/// 完成 / 失败，就近反馈，不再只把结果放在页底脚注。
/// 进行中显示 spinner +「处理中…」，成功绿勾，失败红字。
struct SettingsActionStatusRow: View {
    let isBusy: Bool
    let message: String?
    let isError: Bool

    init(isBusy: Bool = false, message: String? = nil, isError: Bool = false) {
        self.isBusy = isBusy
        self.message = message
        self.isError = isError
    }

    var body: some View {
        if isBusy {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(LS("settings.action.working"))
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
                Spacer()
            }
            .padding(.init(top: 8, leading: 14, bottom: 0, trailing: 14))
        } else if let message {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(
                    systemName: isError
                        ? "exclamationmark.circle.fill"
                        : "checkmark.circle.fill"
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isError ? AppColors.danger : AppColors.success)
                Text(message)
                    .font(AppFont.secondary())
                    .foregroundStyle(
                        isError ? AppColors.danger : AppColors.secondaryLabel
                    )
                Spacer()
            }
            .padding(.init(top: 8, leading: 14, bottom: 0, trailing: 14))
        }
    }
}

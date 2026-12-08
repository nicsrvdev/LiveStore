import SwiftUI

// MARK: - MyAppRow（我的应用行）
//
// 原型：COMPONENT_GUIDELINES §2.6，类名 `.myapp-row`。
// AppCard 的紧凑版，不是另一个卡片组件；两者共享图标渐变与徽章组件。
// 分组内行：图标 44×44pt 圆角 10pt；名称 15.5/600；
// 副标题 12.5pt 次要文字；右侧圆形刷新按钮（蓝底 13% 圆，刷新箭头图标）。
// 接线点（Phase 2+）：onRefresh 接 Refresh 单应用刷新；
// 副标题文案由真实剩余天数与刷新状态派生，不得写死演示文案。

struct MyAppRow: View {
    let name: String
    let subtitle: String
    let iconGradient: [Color]
    let iconSystemImage: String
    /// 真实应用图标数据（数据库 iconData）；nil 时占位。
    let iconData: Data?
    var isRefreshing: Bool = false
    var isRefreshDisabled: Bool = false
    let onRefresh: () -> Void

    init(
        name: String,
        subtitle: String,
        iconGradient: [Color] = [AppColors.accent],
        iconSystemImage: String = "app.fill",
        iconData: Data? = nil,
        isRefreshing: Bool = false,
        isRefreshDisabled: Bool = false,
        onRefresh: @escaping () -> Void
    ) {
        self.name = name
        self.subtitle = subtitle
        self.iconGradient = iconGradient
        self.iconSystemImage = iconSystemImage
        self.iconData = iconData
        self.isRefreshing = isRefreshing
        self.isRefreshDisabled = isRefreshDisabled
        self.onRefresh = onRefresh
    }

    var body: some View {
        HStack(spacing: 10) {
            appIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(AppFont.bodySmallSemibold())
                    .foregroundStyle(AppColors.label)
                    .lineLimit(1)
                Text(subtitle)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 30, height: 30)
                    .background(AppColors.refreshButtonBackground)
                    .clipShape(Circle())
                    .rotationEffect(.degrees(isRefreshing ? 120 : 0))
            }
            .buttonStyle(.plain)
            .disabled(isRefreshDisabled)
            .accessibilityLabel(LS("myapps.refresh.app"))
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let iconData, let uiImage = UIImage(data: iconData) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            placeholderIcon
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: iconSystemImage)
                .font(.system(size: 23))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    LinearGradient(
                        colors: iconGradient.count > 1 ? iconGradient : [iconGradient[0], iconGradient[0]],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

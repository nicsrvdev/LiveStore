import SwiftUI

// MARK: - AppSettingsHeader（设置内固定居中标题头）
//
// 设置首页 / 分类详情 / 设置子页 / 关于共用：标题（及可选子标题）
// 水平居中，返回控件固定在左侧。标题头在 ScrollView 之外固定，
// 不随内容滚动——旧版标题头在 ScrollView 内，上划时标题与返回
// 文字一起滚到顶部安全区下叠字越界（截图「首页0设置」）。
// 标题两侧对称留白（76pt），长标题截断也不与返回文字重叠；
// 背景不透明，滚动内容不会透到标题头下。

struct AppSettingsHeader<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(title)
                    .font(AppFont.title2())
                    .foregroundStyle(AppColors.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle {
                    Text(subtitle)
                        .font(AppFont.secondary())
                        .foregroundStyle(AppColors.secondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            // 与返回控件对称留白：标题居中且不压到返回文字。
            .padding(.horizontal, 76)
            HStack(spacing: 0) {
                leading()
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(AppColors.pageBackground)
    }
}

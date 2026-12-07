import SwiftUI

// MARK: - AppGroupCard（分组列表容器）
//
// 原型：COMPONENT_GUIDELINES §2.1，类名 `.group`。
// 全应用只用一种分组容器：圆角 14pt，阴影 0 1px 2px rgba(0,0,0,.05)，
// 溢出裁剪；背景用系统语义色（见 AppTheme）。
// 行间分割线由调用方在行之间放 Divider（末行无线）；
// AppListRow 自带 showsDivider 参数，配合本容器使用。

struct AppGroupCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }
}

import SwiftUI

// MARK: - AppCategoryHeader（设置大类头）
//
// 原型：COMPONENT_GUIDELINES §9（`.cathead`），SCREEN_INVENTORY Screen 3。
// 30×30pt 渐变图标（圆角 8pt，图标 19×19pt 白）+ 标题 18/700。
// 容器设置：渐变 #48484e → #17171a；签名设置：渐变 #0a84ff → #0055b3。
// 原型两大类始终展开（无折叠/展开控件），Phase 1 同样默认展开。

struct AppCategoryHeader: View {
    let title: String
    let systemImage: String
    let gradient: [Color]

    init(title: String, systemImage: String, gradient: [Color]) {
        self.title = title
        self.systemImage = systemImage
        self.gradient = gradient
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 19))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    LinearGradient(
                        colors: gradient.count > 1 ? gradient : [gradient[0], gradient[0]],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title)
                .font(AppFont.title3())
                .foregroundStyle(AppColors.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }
}

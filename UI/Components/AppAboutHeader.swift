import SwiftUI

// MARK: - AppAboutHeader（关于头）
//
// 原型：COMPONENT_GUIDELINES §9（`.abouthead` / `.abouticon`），
// SCREEN_INVENTORY Screen 5。
// 居中：92×92pt 渐变圆角图标（圆角 22pt，渐变 #3a3a3f → #101012，
// 白色盒子图标）+ 应用名 24/700 + 版本 15pt 次要文字。
// 版本号由调用方传入真实版本号；Phase 1 骨架无真实版本，
// 调用方传 "Version 1.0" 并在下方用 AppFootnote 标注构建号 Pending。

struct AppAboutHeader: View {
    let appName: String
    let versionText: String
    let systemImage: String

    init(appName: String, versionText: String, systemImage: String = "shippingbox.fill") {
        self.appName = appName
        self.versionText = versionText
        self.systemImage = systemImage
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 44))
                .foregroundStyle(.white)
                .frame(width: 92, height: 92)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.227, green: 0.227, blue: 0.247),
                                 Color(red: 0.063, green: 0.063, blue: 0.071)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text(appName)
                .font(AppFont.largeTitle())
                .foregroundStyle(AppColors.label)
            Text(versionText)
                .font(AppFont.value())
                .foregroundStyle(AppColors.secondaryLabel)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

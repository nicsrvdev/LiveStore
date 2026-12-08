import SwiftUI

// MARK: - AppAboutHeader（关于头）
//
// 原型：COMPONENT_GUIDELINES §9（`.abouthead` / `.abouticon`），
// SCREEN_INVENTORY Screen 5。
// 居中：92×92pt 真实 App 图标（圆角 22pt；asset `LiveStoreAppIcon`，
// 与 AppIcon.appiconset 的 1024 图逐字节一致，源自 base
// LiveStore-rename 的同名 imageset）+ 应用名 24/700 +
// 版本 15pt 次要文字。版本号由调用方从 Bundle 派生传入
//（见 AppVersionText），本组件不写死版本。

struct AppAboutHeader: View {
    let appName: String
    let versionText: String

    init(appName: String, versionText: String) {
        self.appName = appName
        self.versionText = versionText
    }

    var body: some View {
        VStack(spacing: 8) {
            Image("LiveStoreAppIcon")
                .resizable()
                .scaledToFill()
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityLabel(appName)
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

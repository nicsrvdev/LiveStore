import SwiftUI

// MARK: - AppInstallNote（安装说明条）
//
// 原型：COMPONENT_GUIDELINES §2.2 / SCREEN_INVENTORY Screen 8，类名 `.install-note`。
// 蓝底 rgba(0,122,255,.09)，标题加粗 + 正文；默认隐藏，
// 点按对应安装入口行后显示（inline 展开）。
// ⚠️ 说明条是原型演示用的 inline 展开，不是真实文件选择器 / 输入框 / 登录页；
// Phase 1 保留 inline 展开的呈现方式，真实流程（文件选择、链接输入、
// 登录）待 Phase 2+ 按 iOS 规范以 sheet / 导航页实现，见 docs/UI_SKELETON.md。

struct AppInstallNote: View {
    let title: String
    let text: String

    init(title: String, text: String) {
        self.title = title
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(AppFont.bodySmallSemibold())
                .foregroundStyle(AppColors.label)
            Text(text)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppColors.installNoteBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

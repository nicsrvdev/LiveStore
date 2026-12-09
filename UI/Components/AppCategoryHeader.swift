import SwiftUI

// MARK: - AppCategoryHeader（设置大类头）
//
// 原型：COMPONENT_GUIDELINES §9（`.cathead`），SCREEN_INVENTORY Screen 3。
// 图标 asset（`LCAppIcon` / `SSAppIcon`，源自 base LiveStore-rename
// 同名 imageset）+ 大类标题，整组水平居中（设置内标题与子标题居中）。
// 不支持折叠：无箭头、不可点，两大类始终展开（srv UI 清单第 4 条，
// 推翻 Phase 7 Wave 2 的可折叠 + 展开状态持久化）。
// 图标 22×22pt（圆角 6pt）与 17/700 标题比例对齐——旧版 30pt
// 图标配 18pt 文字明显头重脚轻。

struct AppCategoryHeader: View {
    let title: String
    /// 图标 asset 名（LCAppIcon / SSAppIcon）。
    let imageName: String

    init(title: String, imageName: String) {
        self.title = title
        self.imageName = imageName
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(imageName)
                .resizable()
                .scaledToFill()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .font(AppFont.centeredNavTitle())
                .foregroundStyle(AppColors.label)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 16)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

import SwiftUI

// MARK: - AppFootnote（脚注）
//
// 原型：COMPONENT_GUIDELINES §2.4，类名 `.footnote`。
// 13pt，次要文字，行高 1.55，边距 8pt 4pt 0。
// 所有解释性文字用此样式；不要在正文区另起灰色小字样式。

struct AppFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(AppFont.secondary())
            .lineSpacing(13 * 0.55)
            .foregroundStyle(AppColors.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.init(top: 8, leading: 4, bottom: 0, trailing: 4))
    }
}

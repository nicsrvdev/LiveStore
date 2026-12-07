import SwiftUI

// MARK: - AppSearchBar（搜索框）
//
// 原型：COMPONENT_GUIDELINES §3.6，类名 `.searchbar`。
// 高 34pt，圆角 10pt，内嵌灰底；放大镜 15pt + 输入框 15pt +
// 清除 ×（18pt 灰圆，仅有文字时显示）。仅首页。
// 如其他屏需搜索，复用此形态，不要用导航栏内搜索。

struct AppSearchBar: View {
    @Binding var text: String
    let placeholder: String

    init(text: Binding<String>, placeholder: String) {
        self._text = text
        self.placeholder = placeholder
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15))
                .foregroundStyle(AppColors.secondaryLabel)
            TextField(placeholder, text: $text)
                .font(AppFont.value())
                .foregroundStyle(AppColors.label)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button(action: { text = "" }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.45))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LS("common.clear"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(AppColors.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

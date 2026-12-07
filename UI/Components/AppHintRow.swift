import SwiftUI

// MARK: - AppHintRow（提示行）
//
// 原型：COMPONENT_GUIDELINES §2.10，类名 `.hintrow`。
// 13pt 次要文字，左侧文字 + 右侧 20pt 灰色圆形 × 关闭按钮。
// 仅首页隐藏应用提示；关闭后隐藏（原型无恢复入口）。
// 应用内如需其他一次性提示，复用此形态。
// 关闭态是本地 UI 态（@State），不算业务数据。

struct AppHintRow: View {
    let text: String
    let onDismiss: () -> Void

    init(text: String, onDismiss: @escaping () -> Void) {
        self.text = text
        self.onDismiss = onDismiss
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(width: 20, height: 20)
                    .background(AppColors.insetBackground)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LS("common.close"))
        }
    }
}

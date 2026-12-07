import SwiftUI

// MARK: - AppColorDot（颜色点）
//
// 原型：COMPONENT_GUIDELINES §3.5，类名 `.colordot`。
// 22pt 圆形色块（原型为 #0a84ff）+ 右侧 chevron。
// 仅多任务页「呼吸灯颜色」。
// 缺失：点按后的颜色选择器未在原型中出现——Phase 1 只做颜色点外观，
// 点按行为标注 Pending（调用方传 pending: true 的行内使用），
// 颜色选择器待 Phase 2+ 按 iOS 规范设计（ColorPicker），不得声称按原型。

struct AppColorDot: View {
    let color: Color
    let action: (() -> Void)?

    init(color: Color, action: (() -> Void)? = nil) {
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: { action?() }) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 22, height: 22)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
            }
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityLabel(LS("multitask.breathing.color"))
    }
}

import SwiftUI

// MARK: - AppGlassRoundButton（毛玻璃圆按钮）
//
// 原型：COMPONENT_GUIDELINES §1.1 / §1.3，类名 `.roundbtn` / `.backbtn`。
// 全应用只实现一次：首页顶部栏圆按钮与各内页返回圆按钮是同一个组件，
// 仅图标不同。30×30pt 圆形，毛玻璃底，图标 17×17pt（返回用 16×16pt）。
// 接线点（Phase 2+）：调用方传入 action 即可；返回用途时 action 一般为 dismiss。

struct AppGlassRoundButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let action: () -> Void

    /// - Parameters:
    ///   - systemImage: SF Symbol 名（原型为内联 SVG，此处用系统图标近似）。
    ///   - accessibilityLabel: 朗读标签。
    ///   - action: 点按动作。
    init(systemImage: String, accessibilityLabel: String, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AppColors.accent)
                .frame(width: 30, height: 30)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

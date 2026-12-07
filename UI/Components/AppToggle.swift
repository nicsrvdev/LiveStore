import SwiftUI

// MARK: - AppToggle（开关）
//
// 原型：COMPONENT_GUIDELINES §3.1，类名 `.sw`。
// iOS 风格开关 51×31pt，圆角 16pt；关态底 rgba(120,120,128,.32)，
// 圆钮 27pt 白；开态底为绿色 #34c759。
// ⚠️ 待确认：原型开态明确是绿色（非系统蓝）。Phase 1 沿用原型绿色，
// 不要默改成系统蓝；是否改回系统蓝由 srv 在 Phase 2+ 定夺，
// 届时只改 AppColors.toggleOn 一处。
// 全应用只用这一种开关；禁止出现方形开关或其他尺寸。

struct AppToggle: View {
    @Binding var isOn: Bool

    init(isOn: Binding<Bool>) {
        self._isOn = isOn
    }

    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .tint(AppColors.toggleOn)
    }
}

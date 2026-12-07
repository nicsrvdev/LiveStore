import SwiftUI

// MARK: - AppSlider（滑杆 + 值文字）
//
// 原型：COMPONENT_GUIDELINES §3.4，类名 `.slider`。
// 轨道 104×4pt 内嵌灰；填充蓝色；圆钮 20pt 白 + 阴影；
// 右侧值文字 15pt（如 80px）。仅多任务页「Dock 宽度」。
// 数值型设置优先用滑杆 + 值文字的组合。

struct AppSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// 值文字，例如“80px”（由调用方按真实值格式化）。
    let valueText: String

    init(value: Binding<Double>, range: ClosedRange<Double>, valueText: String) {
        self._value = value
        self.range = range
        self.valueText = valueText
    }

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: $value, in: range)
                .tint(AppColors.accent)
                .frame(width: 104)
            Text(valueText)
                .font(AppFont.value())
                .foregroundStyle(AppColors.label)
                .monospacedDigit()
        }
    }
}

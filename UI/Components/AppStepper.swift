import SwiftUI

// MARK: - AppStepper（步进器，带数字显示）
//
// 原型：COMPONENT_GUIDELINES §3.3，类名 `.stepper`。
// 内嵌灰底圆角 8pt；− / ＋ 按钮各 42×30pt，17pt 次要文字；中间 1pt 分割线。
// 仅续签通知页「每 N 天续签一次」。
// ⚠️ 原型步进器无数字显示位（只有 − / ＋，天数写在行标题里）；
// Phase 1 补数字显示（中间显示当前值 + 单位），不要照搬无数字的步进器。
// 接线点（Phase 2+）：value 绑定真实续签间隔，onChange 做持久化与校验。

struct AppStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    /// 单位文案，例如“天”。
    let unit: String

    init(value: Binding<Int>, range: ClosedRange<Int> = 1 ... 30, unit: String) {
        self._value = value
        self.range = range
        self.unit = unit
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: { if value > range.lowerBound { value -= 1 } }) {
                Image(systemName: "minus")
                    .font(.system(size: 17))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(width: 42, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(value <= range.lowerBound)
            .accessibilityLabel(LS("common.decrease"))
            Divider()
                .frame(height: 20)
            Text("\(value) \(unit)")
                .font(AppFont.value())
                .monospacedDigit()
                .foregroundStyle(AppColors.label)
                .frame(minWidth: 56)
            Divider()
                .frame(height: 20)
            Button(action: { if value < range.upperBound { value += 1 } }) {
                Image(systemName: "plus")
                    .font(.system(size: 17))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(width: 42, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(value >= range.upperBound)
            .accessibilityLabel(LS("common.increase"))
        }
        .background(AppColors.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

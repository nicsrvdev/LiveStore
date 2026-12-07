import SwiftUI

// MARK: - AppSegmentedControl（分段控件）
//
// 原型：COMPONENT_GUIDELINES §3.2，类名 `.seg`。
// 内嵌灰底圆角 9pt，内边距 2pt；选项 13pt，选中项白底（深色为分组背景）
// + 600 字重 + 阴影。仅多任务页「多任务模式：虚拟窗口 / 原生窗口」。
// 二选一 / 三选一优先用此控件，不要用多行勾选代替。
// SwiftUI SegmentedPicker 即 iOS 规范实现，样式与原型一致。

struct AppSegmentedControl: View {
    let options: [String]
    @Binding var selection: Int

    init(options: [String], selection: Binding<Int>) {
        self.options = options
        self._selection = selection
    }

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Text(option)
                    .font(.system(size: 13, weight: selection == index ? .semibold : .regular))
                    .tag(index)
            }
        }
        .pickerStyle(.segmented)
    }
}

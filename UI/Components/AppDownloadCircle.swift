import SwiftUI

// MARK: - AppDownloadCircle（下载圆圈，44pt）
//
// 原型：COMPONENT_GUIDELINES §5.2，类名 `.dlcircle`。
// 44×44pt 毛玻璃圆；环形进度（r=19，描边 3.5，底内嵌灰，前景主色，
// 圆角端点，-90° 起始）；中央百分比 10.5/700。
// 原型交互：点按展开为胶囊露出取消 ×；拖拽跟随手指、松手吸附左右边缘；
// 取消 × 使圆圈与下载细线一并消失；默认位置右下。
// Phase 1 实现：点按展开/收起 + 取消回调（真实 UI 态）。
// 拖拽吸附与位置持久化（lc.downloadCircle.relX/relY/snappedEdge）不在
// Phase 1 做——属手势 + 持久化接线，留 Phase 2 按真实下载状态机实现，
// 注释与 docs/UI_SKELETON.md 已登记。
// 接线点（Phase 2+）：progress 由 Runtime 下载进度驱动；
// onCancel 接下载取消；progress == nil 时调用方隐藏本组件。

struct AppDownloadCircle: View {
    let progress: Double
    let onCancel: () -> Void

    @State private var isExpanded: Bool = false

    init(progress: Double, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.onCancel = onCancel
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: { isExpanded.toggle() }) {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                    Circle()
                        .stroke(AppColors.insetBackground, lineWidth: 3.5)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(max(progress, 0), 1)))
                        .stroke(AppColors.accent, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(progress * 100))%")
                        .font(AppFont.circlePercent())
                        .monospacedDigit()
                        .foregroundStyle(AppColors.label)
                }
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LS("download.circle.label"))
            if isExpanded {
                Button(action: {
                    isExpanded = false
                    onCancel()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppColors.secondaryLabel)
                        .frame(width: 30, height: 30)
                        .background(AppColors.insetBackground)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LS("common.cancel"))
            }
        }
        .padding(isExpanded ? 4 : 0)
        .background(isExpanded ? Color(.secondarySystemGroupedBackground) : Color.clear)
        .clipShape(Capsule())
        .shadow(color: Color.black.opacity(isExpanded ? 0.16 : 0), radius: 8, x: 0, y: 8)
    }
}

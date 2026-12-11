import SwiftUI

// MARK: - AppDownloadLine（下载细线）
//
// 原型：COMPONENT_GUIDELINES §5.1，类名 `.dl-line`。
// 3pt 轨道（内嵌灰）+ 蓝色填充 + 右侧百分比 11pt 次要文字（tabular-nums）。
// 首页搜索框下方，显示当前下载进度；取消时细线一并隐藏
// （调用方用 progress == nil 隐藏本组件）。
// 行尾 ×（P8-054，圆圈删除后的唯一取消入口）：取消全部
// 进行中的下载任务，走调用方传入的取消回调。
// 接线点（Phase 2+）：Runtime 下载进度驱动 progress。

struct AppDownloadLine: View {
    /// 0...1；nil 表示无进行中的下载，调用方应隐藏本组件。
    let progress: Double?
    /// 取消全部进行中的下载；nil 时不显示 ×。
    let onCancel: (() -> Void)?

    init(progress: Double?, onCancel: (() -> Void)? = nil) {
        self.progress = progress
        self.onCancel = onCancel
    }

    var body: some View {
        if let progress {
            HStack(spacing: 8) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(AppColors.insetBackground)
                            .frame(height: 3)
                        Capsule()
                            .fill(AppColors.accent)
                            .frame(width: geometry.size.width * CGFloat(min(max(progress, 0), 1)), height: 3)
                    }
                }
                .frame(height: 3)
                Text(LS("download.percent").replacingOccurrences(of: "%lld", with: "\(Int(progress * 100))"))
                    .font(AppFont.tiny())
                    .monospacedDigit()
                    .foregroundStyle(AppColors.secondaryLabel)
                if let onCancel {
                    Button(action: onCancel) {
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
        }
    }
}

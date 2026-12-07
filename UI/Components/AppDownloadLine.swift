import SwiftUI

// MARK: - AppDownloadLine（下载细线）
//
// 原型：COMPONENT_GUIDELINES §5.1，类名 `.dl-line`。
// 3pt 轨道（内嵌灰）+ 蓝色填充 + 右侧百分比 11pt 次要文字（tabular-nums）。
// 首页搜索框下方，显示当前下载进度；与下载圆圈进度一致；
// 取消圆圈时细线一并隐藏（调用方用 progress == nil 隐藏本组件）。
// 接线点（Phase 2+）：Runtime 下载进度驱动 progress。

struct AppDownloadLine: View {
    /// 0...1；nil 表示无进行中的下载，调用方应隐藏本组件。
    let progress: Double?

    init(progress: Double?) {
        self.progress = progress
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
            }
        }
    }
}

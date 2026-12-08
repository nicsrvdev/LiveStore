import SwiftUI

// MARK: - AppDownloadCircle（下载圆圈，44pt）
//
// 原型：COMPONENT_GUIDELINES §5.2，类名 `.dlcircle`。
// 44×44pt 毛玻璃圆；环形进度（描边 3.5，底内嵌灰，前景主色，
// 圆角端点，-90° 起始）；中央百分比。
//
// Phase 7 Wave 3 真实交互（几何与持久化在
// `Runtime/DownloadCircleState.swift`，base 键
// `lc.downloadCircle.relX/relY/snappedEdge`）：
// - 拖动跟随手指（前 8pt 扣除），松手距左右边缘 72pt 内
//   吸附边缘（圆心距边 26pt，44pt 固定尺寸、只显示 %），
//   否则停在落点；位置持久化，重启恢复；
// - 点按展开胶囊（宽度为旧底部卡片一半），逐个任务显示
//   百分比与取消 ×；× 经安装服务真取消（中断下载 / 阶段
//   检查点中止），进度条目与下载细线随之消失；
// - 多任务时圆圈显示进度最大者并带任务数徽章，展开后
//   可逐个取消，不丢任务（安装管线单飞，正常只有一个，
//   多个仅在进度字典残留多条时出现，仍如实呈现）。

/// 下载圆圈的一个任务条目。
struct DownloadCircleEntry: Identifiable, Equatable {
    let id: UUID
    let progress: Double
}

struct AppDownloadCircle: View {
    /// 全部进行中的下载任务（本组件按进度降序呈现）。
    let entries: [DownloadCircleEntry]
    /// 真取消一个任务（安装服务 cancelInstall）。
    let onCancel: (UUID) -> Void

    @State private var isExpanded: Bool = false
    @State private var circleState = DownloadCircleState(defaults: .standard)
    @State private var center: CGPoint? = nil
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging: Bool = false

    init(entries: [DownloadCircleEntry], onCancel: @escaping (UUID) -> Void) {
        self.entries = entries.sorted { $0.progress > $1.progress }
        self.onCancel = onCancel
    }

    private var primary: DownloadCircleEntry? { entries.first }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let insets = UIEdgeInsets(
                top: proxy.safeAreaInsets.top,
                left: proxy.safeAreaInsets.leading,
                bottom: proxy.safeAreaInsets.bottom,
                right: proxy.safeAreaInsets.trailing
            )
            let restingCenter = circleState.clamp(
                center ?? circleState.center(in: size, safeAreaInsets: insets),
                in: size,
                safeAreaInsets: insets
            )
            let dragOffset = DownloadCircleState.dragOffset(for: dragTranslation)
            var displayCenter = CGPoint(
                x: restingCenter.x + dragOffset.width,
                y: restingCenter.y + dragOffset.height
            )
            if isExpanded {
                // 展开胶囊比圆圈宽：吸附在边缘时把胶囊夹回屏内，
                // 圆圈的吸附位置本身不变。
                let halfPill = DownloadCircleState.pillWidth(in: size) / 2
                displayCenter.x = max(halfPill + 8, min(size.width - halfPill - 8, displayCenter.x))
            }
            circleContent(in: size)
                .position(displayCenter)
                .gesture(dragGesture(in: size, safeAreaInsets: insets, restingCenter: restingCenter))
                .animation(
                    isDragging ? nil : .spring(response: 0.32, dampingFraction: 0.82),
                    value: restingCenter
                )
                .animation(.easeInOut(duration: 0.18), value: isExpanded)
        }
    }

    // MARK: - 内容（圆圈 / 展开胶囊）

    @ViewBuilder
    private func circleContent(in size: CGSize) -> some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(entries) { entry in
                    HStack(spacing: 8) {
                        progressRing(progress: entry.progress, diameter: 30)
                        Text("\(Int(entry.progress * 100))%")
                            .font(AppFont.circlePercent())
                            .monospacedDigit()
                            .foregroundStyle(AppColors.label)
                        Spacer()
                        Button(action: { onCancel(entry.id) }) {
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
            .padding(8)
            .frame(width: DownloadCircleState.pillWidth(in: size))
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
            .onTapGesture { isExpanded = false }
        } else if let primary {
            progressRing(progress: primary.progress, diameter: DownloadCircleState.diameter)
                .overlay(alignment: .topTrailing) {
                    if entries.count > 1 {
                        Text("\(entries.count)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(AppColors.accent, in: Circle())
                            .offset(x: 4, y: -4)
                    }
                }
                .onTapGesture { isExpanded = true }
                .accessibilityLabel(LS("download.circle.label"))
                .accessibilityValue("\(Int(primary.progress * 100))%")
        }
    }

    private func progressRing(progress: Double, diameter: CGFloat) -> some View {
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
        .frame(width: diameter, height: diameter)
    }

    // MARK: - 拖动 + 边缘吸附 + 位置持久化

    private func dragGesture(
        in size: CGSize,
        safeAreaInsets: UIEdgeInsets,
        restingCenter: CGPoint
    ) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                isDragging = true
                isExpanded = false
                dragTranslation = value.translation
            }
            .onEnded { value in
                let offset = DownloadCircleState.dragOffset(for: value.translation)
                let dropped = CGPoint(
                    x: restingCenter.x + offset.width,
                    y: restingCenter.y + offset.height
                )
                let snapped = DownloadCircleState.snapTarget(
                    for: dropped, in: size, safeAreaInsets: safeAreaInsets
                )
                center = snapped.center
                circleState = DownloadCircleState(
                    relX: size.width > 0 ? Double(snapped.center.x / size.width) : -1,
                    relY: size.height > 0 ? Double(snapped.center.y / size.height) : -1,
                    snappedEdge: snapped.edge
                )
                circleState.save(to: .standard)
                dragTranslation = .zero
                isDragging = false
            }
    }
}

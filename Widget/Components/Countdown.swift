// Countdown.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 到期倒计时环（与 base Countdown 同款）：环内数字为剩余天数，
// 环的弧长为剩余比例。到期日未知时整环隐藏（不显示假天数）；
// 已过期显示 0。
// 注：Widget 受时间线条目机制限制无法逐秒刷新（条目按天
// 生成，见 AppsTimelineProvider），故保持剩余天数向上取整
// 口径；主 App ID 签列表已改为逐秒倒计时
// （RemainingCountdown），两处口径差异是平台限制所致。

import SwiftUI
import WidgetKit

struct Countdown: View {
    var startDate: Date?
    var endDate: Date?
    var currentDate: Date = Date()
    var strokeWidth: Double = 4.0

    @Environment(\.font) private var font

    private var numberOfDays: Int {
        guard let endDate else { return 0 }
        return max(endDate.remainingDays(asOf: currentDate), 0)
    }

    private var fractionComplete: CGFloat {
        guard let startDate, let endDate else { return 1.0 }
        let totalDays = endDate.remainingDays(asOf: startDate)
        guard totalDays > 0 else { return numberOfDays > 0 ? 1.0 : 0.0 }
        return min(max(CGFloat(numberOfDays) / CGFloat(totalDays), 0), 1)
    }

    @ViewBuilder
    private func overlay(progress: CGFloat) -> some View {
        let strokeStyle = StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
        if numberOfDays > 9 {
            Capsule(style: .continuous)
                .trim(from: 0.0, to: progress)
                .stroke(style: strokeStyle)
        } else {
            Circle()
                .trim(from: 0.0, to: progress)
                .rotation(Angle(degrees: -90), anchor: .center)
                .stroke(style: strokeStyle)
        }
    }

    var body: some View {
        Text("\(numberOfDays)")
            .font((font ?? .title).monospacedDigit())
            .bold()
            .opacity(endDate != nil ? 1 : 0)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(
                ZStack {
                    overlay(progress: 1.0)
                        .opacity(0.3)
                    overlay(progress: fractionComplete)
                }
            )
    }
}

import SwiftUI

// MARK: - RemainingCountdown（ID 签列表剩余时间倒计时）
//
// srv 2026-12-10 更正：剩余时间不取整成天数，ID 签列表行
// （含宿主自条目，同一行组件）显示「X 天 X 小时 X 分 X 秒」
// 逐秒动态倒计时；已过期显示已过期。颜色按实际剩余时长
// 判断，不按取整天数：
//   > 3 天绿、≤ 3 天橙、≤ 1 天 / 已过期红。
// 与既有阈值口径对齐说明：证书横幅本就是剩余 ≤ 3 天橙色
// 警告（向上取整天数 ≤ 3 与实际时长 ≤ 3 天等价）、已过期
// 红色；首页客人卡徽章（AppDaysBadge）是 > 2 天绿 / 2 天
// 橙 / ≤ 1 天灰，与本口径不同——客人应用通常无到期日、
// 徽章不渲染，本次按任务范围不改徽章，差异在此注明。
// Widget 受时间线条目机制限制无法逐秒刷新，保持剩余天数
// （向上取整）口径，见 Widget/Components/Countdown.swift。
//
// 逐秒刷新只发生在行内本视图：每行一个 TimelineView，
// 不整表重载、不触发列表数据重读；页面不在前台
// （scenePhase 非 active）或行已消失（onDisappear，如
// 导航离开）时停掉 TimelineView、只渲染静态文案，回前台
// / 重新出现时以当前时刻重建，显示立即校准。

/// 剩余时长紧迫度（颜色分档，纯逻辑供测试）。
enum RemainingUrgency: Equatable {
    /// 实际剩余 > 3 天：绿。
    case normal
    /// 实际剩余 ≤ 3 天且 > 1 天：橙。
    case warning
    /// 实际剩余 ≤ 1 天或已过期：红。
    case critical
}

/// 到期倒计时的纯逻辑拆分：天 / 小时 / 分 / 秒按实际
/// 剩余秒数向下截断（不取整：剩余 6.9 天显示 6 天
/// 21 小时……，不再显示 7 天）。到期时刻正好等于现在
/// 或已过为已过期（与证书横幅 expired 口径一致）。
struct RemainingCountdown: Equatable {
    let days: Int
    let hours: Int
    let minutes: Int
    let seconds: Int
    let isExpired: Bool
    let urgency: RemainingUrgency

    init(expirationDate: Date, now: Date) {
        let remaining = expirationDate.timeIntervalSince(now)
        guard remaining > 0 else {
            days = 0
            hours = 0
            minutes = 0
            seconds = 0
            isExpired = true
            urgency = .critical
            return
        }
        // 向下截断到整秒：不足 1 秒时显示 0 秒（仍未过期，
        // 红色），下一秒跳已过期，不向上凑整。
        let totalSeconds = Int(remaining)
        days = totalSeconds / 86_400
        hours = (totalSeconds % 86_400) / 3_600
        minutes = (totalSeconds % 3_600) / 60
        seconds = totalSeconds % 60
        isExpired = false
        if remaining > 3 * 86_400 {
            urgency = .normal
        } else if remaining > 86_400 {
            urgency = .warning
        } else {
            urgency = .critical
        }
    }

    /// 按模板格式化（模板含 %1$lld 天 %2$lld 小时
    /// %3$lld 分 %4$lld 秒四个位置参数）；已过期返回
    /// expiredText。模板注入便于单测钉死边界，不依赖
    /// 本地化表是否已补键。
    func text(template: String, expiredText: String) -> String {
        guard !isExpired else { return expiredText }
        return String(
            format: template,
            Int64(days), Int64(hours), Int64(minutes), Int64(seconds)
        )
    }

    /// 本地化文案。`myapps.app.countdown.remaining` 为
    /// 本次新键（英文 "%1$lld days %2$lld hours
    /// %3$lld minutes %4$lld seconds left"，中文
    /// 「剩余 %1$lld 天 %2$lld 小时 %3$lld 分
    /// %4$lld 秒」），待协调者补入 Localizable.xcstrings；
    /// 已过期复用既有 `cert.row.expired`。
    var localizedText: String {
        text(
            template: LS("myapps.app.countdown.remaining"),
            expiredText: LS("cert.row.expired")
        )
    }
}

/// 行内逐秒倒计时文案（颜色随紧迫度）。仅本视图随秒
/// 重绘，行其余部分与列表不受影响。
struct RemainingCountdownText: View {
    let expirationDate: Date

    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        Group {
            if isVisible && scenePhase == .active {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    label(now: context.date)
                }
            } else {
                // 不在前台 / 行未出现：静态文案，不起计时。
                label(now: Date())
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func label(now: Date) -> some View {
        let countdown = RemainingCountdown(
            expirationDate: expirationDate, now: now
        )
        return Text(countdown.localizedText)
            .font(AppFont.smallSemibold())
            .monospacedDigit()
            .foregroundStyle(color(for: countdown.urgency))
            .lineLimit(1)
    }

    private func color(for urgency: RemainingUrgency) -> Color {
        switch urgency {
        case .normal:
            return AppColors.daysBadgeGreenText
        case .warning:
            return AppColors.daysBadgeOrangeText
        case .critical:
            return AppColors.certBannerExpiredText
        }
    }
}

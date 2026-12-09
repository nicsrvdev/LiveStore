import SwiftUI

// MARK: - LiveStore UI 骨架 · 设计 token
//
// 规则：背景 / 分组 / 文字优先用系统语义色；原型色板中与系统语义色
// 冲突处以系统语义色为准。
// 深浅模式跟随系统，应用内无切换入口。

/// 本地字符串：key 与 UI/Strings/Localizable.xcstrings 中的 key 一一对应。
func LS(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

enum AppColors {
    /// 主色 #007aff（UI_SPECIFICATION §3.1 --accent）
    static let accent = Color(red: 0.0, green: 0.478, blue: 1.0)
    /// 成功绿 #34c759（UI_SPECIFICATION §3.1 --green）
    static let success = Color(red: 0.204, green: 0.780, blue: 0.349)
    /// 警告橙 #ff9500
    static let warning = Color(red: 1.0, green: 0.584, blue: 0.0)
    /// 危险红 #ff3b30
    static let danger = Color(red: 1.0, green: 0.231, blue: 0.188)
    /// 开关开态绿 #34c759（原型明确为绿，见 AppToggle 注释）
    static let toggleOn = success
    /// 开关关态 rgba(120,120,128,.32)
    static let toggleOff = Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.32)

    /// 页面背景：系统语义色（原型 #f2f2f7 / 深色 #000000）
    static let pageBackground = Color(.systemGroupedBackground)
    /// 分组 / 卡片背景：系统语义色（原型 #ffffff / 深色 #1c1c1e）
    static let groupBackground = Color(.secondarySystemGroupedBackground)
    /// 内嵌灰：搜索框 / 分段控件 / 滑杆轨道（原型 #e9e9ee / 深色 #2c2c2e）
    static let insetBackground = Color(.systemFill)
    /// 主文字（原型 #111114 / 深色 #f5f5f7）
    static let label = Color(.label)
    /// 次要文字（原型 label-2）
    static let secondaryLabel = Color(.secondaryLabel)
    /// 第三级文字 / 失效 chevron（原型 label-3）
    static let tertiaryLabel = Color(.tertiaryLabel)
    /// 分割线
    static let separator = Color(.separator)

    /// 健康横幅绿渐变 #2fb350 → #1f9d43（深浅同）
    static let healthGreenGradient = [Color(red: 0.184, green: 0.702, blue: 0.314),
                                       Color(red: 0.122, green: 0.616, blue: 0.263)]
    /// 健康横幅红渐变（原型未渲染，按脚注规则补齐；不得沿用绿色渐变只改文字）
    static let healthRedGradient = [Color(red: 1.0, green: 0.231, blue: 0.188),
                                     Color(red: 0.843, green: 0.0, blue: 0.082)]
    /// 健康横幅橙渐变（原型未渲染，按脚注规则补齐）
    static let healthOrangeGradient = [Color(red: 1.0, green: 0.584, blue: 0.0),
                                        Color(red: 0.902, green: 0.525, blue: 0.0)]

    /// 剩余天数徽章·绿底 rgba(52,199,89,.16)，字 #1d8a3e / 深色 #5fd97a
    static let daysBadgeGreenBackground = success.opacity(0.16)
    static let daysBadgeGreenText = Color(red: 0.114, green: 0.541, blue: 0.243)
    /// 剩余天数徽章·橙底 rgba(255,149,0,.18)，字 #b25f00 / 深色 #ffb340
    static let daysBadgeOrangeBackground = warning.opacity(0.18)
    static let daysBadgeOrangeText = Color(red: 0.698, green: 0.373, blue: 0.0)
    /// 证书横幅橙底 rgba(255,149,0,.16)，字 #b25f00 / 深色 #ffb340
    static let certBannerBackground = warning.opacity(0.16)
    static let certBannerText = Color(red: 0.698, green: 0.373, blue: 0.0)
    /// 证书横幅红底 rgba(255,59,48,.14)，字 #c81e1e / 深色 #ff6961
    ///（已过期变体，Phase 7 Wave 2 按危险色补齐）
    static let certBannerExpiredBackground = danger.opacity(0.14)
    static let certBannerExpiredText = Color(red: 0.784, green: 0.118, blue: 0.118)
    /// 安装说明条底 rgba(0,122,255,.09)（深浅同）
    static let installNoteBackground = accent.opacity(0.09)
    /// 添加源按钮：边框 rgba(0,122,255,.5)，底 rgba(0,122,255,.07)
    static let dashedAddBackground = accent.opacity(0.07)
    /// 行内刷新按钮底 rgba(0,122,255,.13)
    static let refreshButtonBackground = accent.opacity(0.13)
    /// 历史行成功图标底 rgba(52,199,89,.15)
    static let historySuccessBackground = success.opacity(0.15)
    /// 历史行失败图标底 rgba(255,59,48,.13)
    static let historyFailureBackground = danger.opacity(0.13)
    /// 自动续签蜂窝提醒黄 #ffcc00（系统黄，srv 2026-12-10：
    /// 药丸整丸变黄抖动；与警告橙 #ff9500 区分）。
    static let renewalReminder = Color(red: 1.0, green: 0.8, blue: 0.0)
    /// 提醒黄深色变体（浅底上图标/文字可读，#997a00）。
    static let renewalReminderText = Color(red: 0.6, green: 0.478, blue: 0.0)
}

enum AppFont {
    /// 大标题 24 / 700（关于页应用名）
    static func largeTitle() -> Font { .system(size: 24, weight: .bold) }
    /// 标题 1：22 / 700（首页「应用」）
    static func title1() -> Font { .system(size: 22, weight: .bold) }
    /// 标题 2：20 / 700（各屏导航头）
    static func title2() -> Font { .system(size: 20, weight: .bold) }
    /// 标题 3：18 / 700（设置大类头）
    static func title3() -> Font { .system(size: 18, weight: .bold) }
    /// 居中导航标题 17 / 700（我的应用）
    static func centeredNavTitle() -> Font { .system(size: 17, weight: .bold) }
    /// 正文 16（列表行主文字）
    static func body() -> Font { .system(size: 16) }
    /// 正文小 15.5 / 600（我的应用行应用名、刷新头 t1、添加源按钮）
    static func bodySmallSemibold() -> Font { .system(size: 15.5, weight: .semibold) }
    /// 值文字 15（列表行右侧值）
    static func value() -> Font { .system(size: 15) }
    /// 健康药丸 / 按钮 14 / 700 或 600
    static func pill() -> Font { .system(size: 14, weight: .semibold) }
    /// 次要文字 13（应用卡副标题、分区标题、脚注、底部计数）
    static func secondary() -> Font { .system(size: 13) }
    /// 分区标题 13 / 500
    static func sectionTitle() -> Font { .system(size: 13, weight: .medium) }
    /// 小字 12.5 / 600（剩余天数徽章、副标题、步骤说明等）
    static func smallSemibold() -> Font { .system(size: 12.5, weight: .semibold) }
    static func small() -> Font { .system(size: 12.5) }
    /// 极小 11（下载细线百分比，tabular-nums）
    static func tiny() -> Font { .system(size: 11) }
    /// 步骤标签 10.5
    static func stepLabel() -> Font { .system(size: 10.5) }
    /// 圆圈百分比 10.5 / 700（tabular-nums）
    static func circlePercent() -> Font { .system(size: 10.5, weight: .bold) }
}

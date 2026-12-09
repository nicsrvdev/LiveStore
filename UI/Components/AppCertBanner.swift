import SwiftUI

// MARK: - AppCertBanner（证书横幅）
//
// 原型：COMPONENT_GUIDELINES §2.9，类名 `.certbanner`。
// 圆角 12pt，13.5/600，警告三角图标 16pt，gap 8pt。仅首页。
// 变体：
//  - expiring(daysRemaining)：橙底 rgba(255,149,0,.16)，
//    字 #b25f00（深色 #ffb340），剩余 ≤3 天时显示（原型原样）。
//  - expired：红底 rgba(255,59,48,.14)，字 #c81e1e，证书已过期
//    时显示（原型未定义，Phase 7 Wave 2 按危险色补齐）。
// 无证书数据、或剩余 >3 天时隐藏（阈值口径与原版一致：原版
// LiveStoreHomeView 仅在 days <= 3 时显示横幅）。

/// 证书横幅状态（由到期日派生，纯逻辑供测试）。
enum CertBannerState: Equatable {
    /// 警告阈值（天）：剩余天数 ≤ 此值才显示警告横幅。
    static let warningThresholdDays = 3

    /// 无到期日数据、或剩余 >3 天：隐藏横幅。
    case hidden
    /// 未过期且剩余 ≤3 天：剩余天数（至少 1，今天内到期也算 1 天内）。
    case warning(daysRemaining: Int)
    /// 已过期（到期时刻已到或已过）。
    case expired

    /// 边界口径（与原版一致）：
    /// - 天数取 `dateComponents([.day])` 的整天数（截断），与原版
    ///   同一算法：3 天 23 小时后到期 days=3，显示警告（3 天）；
    ///   正好 4 天后到期 days=4，隐藏；正好 3 天后到期显示警告。
    /// - 24 小时内到期 days=0，显示警告且天数按 1 展示（不误报过期）。
    /// - 到期时刻正好等于现在、或刚过期：已过期（红色）。原版此时
    ///   days<=0 仍走橙色横幅，新版已补红色 expired 变体，故归 expired。
    static func make(expiryDate: Date?, now: Date = Date()) -> CertBannerState {
        guard let expiryDate else { return .hidden }
        guard expiryDate > now else { return .expired }
        let days = Calendar.current.dateComponents([.day], from: now, to: expiryDate).day ?? 0
        guard days <= warningThresholdDays else { return .hidden }
        return .warning(daysRemaining: max(1, days))
    }
}

struct AppCertBanner: View {
    enum Variant: Equatable {
        case expiring(daysRemaining: Int)
        case expired
    }

    let variant: Variant

    init(daysRemaining: Int) {
        self.variant = .expiring(daysRemaining: daysRemaining)
    }

    init(variant: Variant) {
        self.variant = variant
    }

    private var text: String {
        switch variant {
        case .expiring(let days):
            return LS("cert.banner.warning")
                .replacingOccurrences(of: "%lld", with: "\(days)")
        case .expired:
            return LS("cert.banner.expired")
        }
    }

    private var foreground: Color {
        switch variant {
        case .expiring: return AppColors.certBannerText
        case .expired: return AppColors.certBannerExpiredText
        }
    }

    private var background: Color {
        switch variant {
        case .expiring: return AppColors.certBannerBackground
        case .expired: return AppColors.certBannerExpiredBackground
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(foreground)
            Text(text)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(foreground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.init(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

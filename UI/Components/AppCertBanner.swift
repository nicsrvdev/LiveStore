import SwiftUI

// MARK: - AppCertBanner（证书横幅）
//
// 原型：COMPONENT_GUIDELINES §2.9，类名 `.certbanner`。
// 圆角 12pt，13.5/600，警告三角图标 16pt，gap 8pt。仅首页。
// 变体：
//  - expiring(daysRemaining)：橙底 rgba(255,149,0,.16)，
//    字 #b25f00（深色 #ffb340），证书将过期时显示（原型原样）。
//  - expired：红底 rgba(255,59,48,.14)，字 #c81e1e，证书已过期
//    时显示（原型未定义，Phase 7 Wave 2 按危险色补齐）。
// 无证书数据时调用方不渲染本横幅（不常驻 Pending 卡）。

/// 证书横幅状态（由到期日派生，纯逻辑供测试）。
enum CertBannerState: Equatable {
    /// 无到期日数据：隐藏横幅。
    case hidden
    /// 未过期：剩余天数（至少 1，今天内到期也算 1 天内）。
    case warning(daysRemaining: Int)
    /// 已过期。
    case expired

    static func make(expiryDate: Date?, now: Date = Date()) -> CertBannerState {
        guard let expiryDate else { return .hidden }
        guard expiryDate > now else { return .expired }
        let days = Calendar.current.dateComponents([.day], from: now, to: expiryDate).day ?? 0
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

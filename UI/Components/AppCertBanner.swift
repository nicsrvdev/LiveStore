import SwiftUI

// MARK: - AppCertBanner（证书横幅，橙色）
//
// 原型：COMPONENT_GUIDELINES §2.9，类名 `.certbanner`。
// 圆角 12pt，橙底 rgba(255,149,0,.16)，字 #b25f00（深色 #ffb340），
// 13.5/600，警告三角图标 16pt，gap 8pt。仅首页，证书将过期时显示。
// ⚠️ 已过期红色变体原型未定义：本组件只实现橙色警告变体，
// 红色变体标注 Pending 待 Phase 2+ 定义（见 docs/UI_SKELETON.md），
// 不编造红色样式。
// 接线点（Phase 2+）：Signing 证书有效期跟踪（FEATURE_INVENTORY §1 ·
// 证书有效期跟踪 / 到期警告通知 / 首页到期横幅）驱动 daysRemaining。

struct AppCertBanner: View {
    /// 剩余天数（>0 的警告态）。
    let daysRemaining: Int

    init(daysRemaining: Int) {
        self.daysRemaining = daysRemaining
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(AppColors.certBannerText)
            Text(LS("cert.banner.warning").replacingOccurrences(of: "%lld", with: "\(daysRemaining)"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(AppColors.certBannerText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.init(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(AppColors.certBannerBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

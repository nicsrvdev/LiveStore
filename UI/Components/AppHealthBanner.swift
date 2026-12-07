import SwiftUI

// MARK: - AppHealthBanner（健康横幅）
//
// 原型：COMPONENT_GUIDELINES §2.8，类名 `.healthbanner`。
// 圆角 16pt，白字；标题 20/700 含 22pt 图标；正文 13.5pt 透明度 .92，行高 1.5。
// 绿色变体已渲染：渐变 #2fb350 → #1f9d43，标题「LiveStore Ready」。
// ⚠️ 红色 / 橙色变体原型未渲染，只在脚注文字里提及
//（「任一项未通过，横幅会显示 Action Required」）。
// Phase 1 按脚注规则补齐配色与文案，不得只改文字沿用绿色渐变：
//  - ready：绿渐变（原型原样）
//  - actionRequired：红渐变 +「Action Required」+ 中文说明
//  - undetermined：橙渐变 +「结论未定」+ 中文说明
// 接线点（Phase 2+）：HealthCheck verdict（FEATURE_INVENTORY §2 ·
// 四核健康 verdict）驱动 variant；正文说明由未通过项派生。

struct AppHealthBanner: View {
    enum Variant {
        case ready
        case actionRequired
        case undetermined
    }

    let variant: Variant
    /// 未通过 / 未定项的中文说明（variant != .ready 时由调用方传入真实说明）。
    var detail: String? = nil

    init(variant: Variant, detail: String? = nil) {
        self.variant = variant
        self.detail = detail
    }

    private var gradient: [Color] {
        switch variant {
        case .ready: return AppColors.healthGreenGradient
        case .actionRequired: return AppColors.healthRedGradient
        case .undetermined: return AppColors.healthOrangeGradient
        }
    }

    private var title: String {
        switch variant {
        case .ready: return LS("health.banner.ready.title")
        case .actionRequired: return LS("health.banner.action.title")
        case .undetermined: return LS("health.banner.undetermined.title")
        }
    }

    private var icon: String {
        switch variant {
        case .ready: return "checkmark.circle.fill"
        case .actionRequired: return "exclamationmark.triangle.fill"
        case .undetermined: return "questionmark.circle.fill"
        }
    }

    private var bodyText: String {
        if let detail, !detail.isEmpty { return detail }
        switch variant {
        case .ready: return LS("health.banner.ready.body")
        case .actionRequired: return LS("health.banner.action.body")
        case .undetermined: return LS("health.banner.undetermined.body")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                Text(title)
                    .font(AppFont.title2())
                    .foregroundStyle(.white)
            }
            Text(bodyText)
                .font(.system(size: 13.5))
                .lineSpacing(13.5 * 0.5)
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

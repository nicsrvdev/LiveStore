import SwiftUI

// MARK: - AppEmptyState（统一空态）
//
// 原型：COMPONENT_GUIDELINES §7.2（`.noupdate` / `.empty-note`）。
// 原型只有两处空态：搜索无结果「没有匹配的应用」（居中 14pt 次要文字）
// 与「暂无可用更新」白底圆角卡；应用列表为空、源为空、历史为空均缺失。
// Phase 1 收敛为同一个统一空态组件（COMPONENT_GUIDELINES §9 总表：
// 空态卡只实现一次），并作为占位规则的载体：
// 每个业务数据区先以本组件呈现，标注所属 FEATURE_INVENTORY 行
//（格式“FEATURE_INVENTORY §<节> · <原功能名>”）与 Pending 状态。
// 禁止用模拟业务数据冒充功能；禁止静默显示空白。
// featureRef 为空时不显示引用行（仅用于纯 UI 空态，如搜索无结果）。

struct AppEmptyState: View {
    let title: String
    var detail: String? = nil
    /// FEATURE_INVENTORY 引用，例如 "FEATURE_INVENTORY §4 · Guest 列表"。
    var featureRef: String? = nil

    init(title: String, detail: String? = nil, featureRef: String? = nil) {
        self.title = title
        self.detail = detail
        self.featureRef = featureRef
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(AppColors.secondaryLabel)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.tertiaryLabel)
                    .multilineTextAlignment(.center)
            }
            if let featureRef {
                Text(featureRef + " · " + LS("common.pending"))
                    .font(AppFont.tiny())
                    .fontWeight(.semibold)
                    .foregroundStyle(AppColors.tertiaryLabel)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.init(top: 20, leading: 16, bottom: 20, trailing: 16))
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

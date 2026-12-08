import SwiftUI

// MARK: - AppEmptyState（统一空态）
//
// 原型：COMPONENT_GUIDELINES §7.2（`.noupdate` / `.empty-note`）。
// 原型只有两处空态：搜索无结果「没有匹配的应用」（居中 14pt 次要文字）
// 与「暂无可用更新」白底圆角卡；应用列表为空、源为空、历史为空均缺失。
// 收敛为同一个统一空态组件（COMPONENT_GUIDELINES §9 总表：
// 空态卡只实现一次）：标题 + 可选说明，只写正常用户文案。
// 禁止用模拟业务数据冒充功能；禁止静默显示空白。

struct AppEmptyState: View {
    let title: String
    var detail: String? = nil

    init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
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
        }
        .frame(maxWidth: .infinity)
        .padding(.init(top: 20, leading: 16, bottom: 20, trailing: 16))
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

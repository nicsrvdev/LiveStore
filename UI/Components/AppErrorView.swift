import SwiftUI

// MARK: - AppErrorView（统一错误态）
//
// 原型：COMPONENT_GUIDELINES §7.3。原型错误态只有步骤失败（步骤卡红态）
// 与刷新失败记录（历史行红 ✕）；网络错误页 / 重试按钮 / 表单校验错误
// 均缺失。本组件按 iOS 规范补统一错误态（非原型设计）：
// 错误图标 + 错误文案 + 重试按钮（调用方传入真实重试动作；
// 无重试动作时不显示按钮，不得放无实际作用的按钮）。
// 接线点（Phase 2+）：各业务错误（FEATURE_INVENTORY §2 · 刷新失败处理 /
// 错误映射与日志）映射为本组件的 title / detail。

struct AppErrorView: View {
    let title: String
    var detail: String? = nil
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil

    init(title: String, detail: String? = nil, retryTitle: String? = nil, onRetry: (() -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.retryTitle = retryTitle
        self.onRetry = onRetry
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(AppColors.danger)
            Text(title)
                .font(AppFont.bodySmallSemibold())
                .foregroundStyle(AppColors.label)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
            if let retryTitle, let onRetry {
                Button(retryTitle, action: onRetry)
                    .font(AppFont.pill())
                    .foregroundStyle(AppColors.accent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

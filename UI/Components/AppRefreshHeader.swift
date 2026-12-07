import SwiftUI

// MARK: - AppRefreshHeader（刷新头摘要卡）
//
// 原型：COMPONENT_GUIDELINES §2.7，类名 `.refresh-header`。
// 整块可点的分组卡（圆角 14pt）：主行 15.5/600 + 副行 12.5pt 次要文字；
// 右侧绿点 10pt + chevron。仅我的应用屏顶部，点按进刷新记录。
// 这是「摘要卡片 + 跳转」的唯一实例；其他屏的摘要入口应复用此形态。
// 接线点（Phase 2+）：title / subtitle 由真实上次刷新记录派生
//（FEATURE_INVENTORY §2 · My Apps 顶部刷新历史头）；
// status 为成功 / 失败 / 未知三态，未知时圆点为橙色。

struct AppRefreshHeader: View {
    enum Status {
        case success
        case failure
        case unknown
    }

    let title: String
    let subtitle: String
    let status: Status
    let action: () -> Void

    init(title: String, subtitle: String, status: Status = .unknown, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.action = action
    }

    private var dotColor: Color {
        switch status {
        case .success: return AppColors.success
        case .failure: return AppColors.danger
        case .unknown: return AppColors.warning
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppFont.bodySmallSemibold())
                        .foregroundStyle(AppColors.label)
                    Text(subtitle)
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                Spacer()
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
            }
            .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
            .background(AppColors.groupBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }
}

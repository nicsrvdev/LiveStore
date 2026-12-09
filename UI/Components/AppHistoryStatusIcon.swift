import SwiftUI

// MARK: - AppHistoryStatusIcon（历史状态图标）
//
// 原型：COMPONENT_GUIDELINES §6.3，类名 `.hic`。
// 34pt 圆；成功绿底 rgba(52,199,89,.15) + 绿 ✓（17pt 图标）；
// 失败红底 rgba(255,59,48,.13) + 红 ✕。仅刷新记录行首。
// 自动续签跳过行中性黄底 + ⏭（srv 2026-12-10）：跳过不是
// 失败，不用红 ✕。无「进行中」行。

struct AppHistoryStatusIcon: View {
    enum Status {
        case success
        case failure
        case skipped
    }

    let status: Status

    init(status: Status) {
        self.status = status
    }

    var body: some View {
        Group {
            switch status {
            case .success:
                Image(systemName: "checkmark")
                    .foregroundStyle(AppColors.success)
                    .background(AppColors.historySuccessBackground)
            case .failure:
                Image(systemName: "xmark")
                    .foregroundStyle(AppColors.danger)
                    .background(AppColors.historyFailureBackground)
            case .skipped:
                Image(systemName: "forward.fill")
                    .foregroundStyle(AppColors.renewalReminderText)
                    .background(AppColors.renewalReminder.opacity(0.22))
            }
        }
        .font(.system(size: 17, weight: .semibold))
        .frame(width: 34, height: 34)
        .clipShape(Circle())
    }
}

import SwiftUI

// MARK: - HistoryView（刷新记录）
//
// 原型：SCREEN_INVENTORY Screen 9（history）。
// 结构：圆形返回按钮 + 标题「记录」；分组列表（成功/失败行）。
// 导航（NAVIGATION_MAP #7/#26/#33）：我的应用刷新头、
// 高级 → 查看刷新记录均可进入；返回按真实导航栈回哪去
//（原型写死回我的应用是原型简化，Phase 1 不照搬）。
// 刷新记录为业务数据：Phase 1 以 Pending 空态呈现，
// 不填原型演示的 5 条记录（时间/方式/结果均为演示数据）。
// 只有成功/失败两种行态；无「进行中」行、无筛选、无清空入口、
// 无空态（缺失，见 docs/UI_SKELETON.md）。

struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("history.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                AppEmptyState(
                    title: LS("history.empty.title"),
                    detail: LS("history.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §2 · 刷新记录（每次刷新记方法/结果/时间，Core Data）"
                )
                .padding(.top, 8)
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

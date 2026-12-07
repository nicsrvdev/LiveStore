import SwiftUI

// MARK: - SourcesView（软件源）
//
// 原型：SCREEN_INVENTORY Screen 7（sources）。
// 结构：圆形返回按钮 + 标题「软件源」；分组列表（2 行）；
// 添加源按钮（全宽虚线按钮）。
// 导航（NAVIGATION_MAP #31–#32）：唯一入口是安装屏「从源内安装」；
// 返回按真实导航栈回哪去（原型写死回首页是原型简化，Phase 1 不照搬）。
// 源列表为业务数据：Phase 1 以 Pending 空态呈现，不填原型写死的
// 两个源（名称与 ID 为演示数据）；源行 chevron 死端已去掉，
// 不保留“有箭头、无反应”的行。
// 「+ 添加软件源」按钮在 Phase 1 为禁用态 + 门控说明
//（添加源流程待 Phase 2+ 用 AppSheet 包装实现）。

struct SourcesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("sources.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                AppEmptyState(
                    title: LS("sources.empty.title"),
                    detail: LS("sources.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §6 · 源列表 / 添加源 / 删除源"
                )
                .padding(.top, 8)
                AppDashedAddButton(
                    title: LS("sources.add.title"),
                    isEnabled: false,
                    gateNote: LS("sources.add.gate.note")
                ) {
                    // 接线点（Phase 2+）：添加源流程（sheet 输入源地址）。
                    // Phase 1 按钮为禁用态，无动作。
                }
                .padding(.top, 12)
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

import SwiftUI

// MARK: - HealthView（健康检查）
//
// 原型：SCREEN_INVENTORY Screen 6（health）。
// 结构：圆形返回按钮 + 标题「健康检查」；健康横幅；
// 「Core Requirements」分组（5 行，状态文字在右）；
// 「JIT Requirements」分组（DDI 行）；脚注结论规则。
// 导航（NAVIGATION_MAP #4/#25/#29）：首页健康药丸、设置 → 技术 →
// 健康检查均可进入；返回按真实导航栈回哪去（原型写死回首页是
// 原型简化，Phase 1 不照搬）。
//
// 存疑（SCREEN_INVENTORY §6）：脚注说「四项核心检查」，但上方列出
// 五项核心行（网络/VPN/IPSec/Ping/配对文件），数字不一致
//（可能是旧版四核 verdict 文案残留）。Phase 1 保留原型脚注原文，
// 结论规则以 FEATURE_INVENTORY §2 四核健康 verdict 为准，
// 待 Phase 2+ 定夺后修正文案（见 docs/UI_SKELETON.md）。
//
// 本地 ViewModel（仅占位 UI 态）：各项检查状态均为 unknown（待定），
// 横幅为 undetermined（橙色）；真实检查结果待 Phase 2+ 由
// HealthCheck 接线（FEATURE_INVENTORY §2 · 健康检查页）。

final class HealthViewModel: ObservableObject {
    /// 核心检查状态（Phase 1 全部 unknown；真实值待接线）。
    @Published var coreStatuses: [AppHealthStatusText.Status] = Array(repeating: .unknown, count: 5)
    /// DDI 状态（Phase 1 unknown；DDI 仅影响 JIT，不计入健康结论）。
    @Published var ddiStatus: AppHealthStatusText.Status = .unknown
}

struct HealthView: View {
    @StateObject private var viewModel = HealthViewModel()
    @Environment(\.dismiss) private var dismiss

    private var coreRows: [(title: String, statusText: String)] {
        [
            (LS("health.core.network"), LS("health.status.pending")),
            (LS("health.core.vpn"), LS("health.status.pending")),
            (LS("health.core.ipsec"), LS("health.status.pending")),
            (LS("health.core.ping"), LS("health.status.pending")),
            (LS("health.core.pairing"), LS("health.status.pending")),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("health.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 12)
                // 健康横幅：Phase 1 为 undetermined（橙色），因无真实检查结果；
                // ready（绿）/ actionRequired（红）变体已在组件内实现，待接线后切换。
                AppHealthBanner(variant: .undetermined)
                AppSectionTitle(LS("health.section.core"))
                AppGroupCard {
                    ForEach(Array(coreRows.enumerated()), id: \.offset) { index, row in
                        HStack(spacing: 10) {
                            Text(row.title)
                                .font(AppFont.body())
                                .foregroundStyle(AppColors.label)
                            Spacer()
                            AppHealthStatusText(status: viewModel.coreStatuses[index], text: row.statusText)
                        }
                        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
                        .frame(minHeight: 44)
                        if index < coreRows.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
                AppSectionTitle(LS("health.section.jit"))
                AppGroupCard {
                    HStack(spacing: 10) {
                        Text(LS("health.jit.ddi"))
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.label)
                        Spacer()
                        AppHealthStatusText(status: viewModel.ddiStatus, text: LS("health.status.pending"))
                    }
                    .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
                    .frame(minHeight: 44)
                }
                AppFootnote(LS("health.footnote"))
                AppEmptyState(
                    title: LS("health.empty.title"),
                    detail: LS("health.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §2 · 健康检查页（网络/VPN/IPSec/Ping/配对/DDI 六项状态）"
                )
                .padding(.top, 12)
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

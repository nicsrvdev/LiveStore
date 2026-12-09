import SwiftUI

// MARK: - HealthView（健康检查）
//
// 原型：SCREEN_INVENTORY Screen 6（health）。
// 结构：圆形返回按钮 + 标题「健康检查」；健康横幅；
// 「Core Requirements」分组（四核行 + ipsec 适用时条件行）；
// 「JIT Requirements」分组（DDI / JIT 展示行）；重新检查行；
// 脚注结论规则。
// 导航（NAVIGATION_MAP #4/#25/#29）：首页健康药丸、设置 → 技术 →
// 健康检查均可进入；返回按真实导航栈回哪去。
//
// Phase 7 Wave 2 接线：进页触发真实健康检查（四核 verdict，
// ipsec 仅适用时计入，DDI/JIT 只展示）；横幅按 verdict 三变体
//（绿 ready / 红 actionRequired / 橙或灰 undetermined），
// 检查中各行灰色「检查中」；结论经 ViewModel 写入 AppState，
// 首页药丸同源。首次未检查不假绿。

struct HealthView: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel
    @Environment(\.dismiss) private var dismiss

    /// 核心行顺序：四核恒显，ipsec 仅在检查结果适用时出现
    ///（远程配对 / 低版本系统不适用，不占行、不拉低结论）。
    private var coreItems: [HealthCheckItem] {
        var items: [HealthCheckItem] = [.net, .vpn]
        if let ipsec = result(for: .ipsec), ipsec.isApplicable {
            items.append(.ipsec)
        }
        items.append(contentsOf: [.ping, .pairing])
        return items
    }

    private var bannerVariant: AppHealthBanner.Variant {
        switch viewModel.healthResult?.verdict {
        case .green:
            return .ready
        case .red:
            return .actionRequired
        case .orange, .grey, .none:
            return .undetermined
        }
    }

    private var bannerDetail: String? {
        if viewModel.isCheckingHealth {
            return LS("health.banner.checking.body")
        }
        return nil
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
                    if viewModel.isCheckingHealth {
                        ProgressView()
                    }
                }
                .padding(.bottom, 12)
                AppHealthBanner(variant: bannerVariant, detail: bannerDetail)
                AppSectionTitle(LS("health.section.core"))
                AppGroupCard {
                    ForEach(Array(coreItems.enumerated()), id: \.element) { index, item in
                        healthRow(item: item)
                        if index < coreItems.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
                AppSectionTitle(LS("health.section.jit"))
                AppGroupCard {
                    healthRow(item: .ddi)
                    Divider().padding(.leading, 14)
                    healthRow(item: .jit)
                }
                AppGroupCard {
                    AppListRow(
                        title: LS("health.recheck"),
                        style: .link,
                        trailing: .none,
                        isDisabled: viewModel.isCheckingHealth
                    ) {
                        Task { await viewModel.runHealthCheck() }
                    }
                }
                .padding(.top, 12)
                if let errorMessage = viewModel.healthErrorMessage {
                    Text(errorMessage)
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.danger)
                        .padding(.top, 8)
                }
                if let checkedAt = viewModel.healthResult?.checkedAt {
                    AppFootnote(
                        LS("health.last.checked").replacingOccurrences(
                            of: "%@",
                            with: checkedAt.formatted(date: .abbreviated, time: .shortened)
                        )
                    )
                }
                AppFootnote(LS("health.footnote"))
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.runHealthCheck()
        }
    }

    // MARK: - 检查行

    private func result(for item: HealthCheckItem) -> HealthCheckItemResult? {
        viewModel.healthResult?.items.first { $0.item == item }
    }

    private func title(for item: HealthCheckItem) -> String {
        switch item {
        case .net: return LS("health.core.network")
        case .vpn: return LS("health.core.vpn")
        case .ipsec: return LS("health.core.ipsec")
        case .ping: return LS("health.core.ping")
        case .pairing: return LS("health.core.pairing")
        case .ddi: return LS("health.jit.ddi")
        case .jit: return LS("health.jit.jit")
        }
    }

    /// 行状态：尚无结果且检查中显示检查中；未检查 unknown；
    /// 有结果按通过/失败/未知。P8-017 自动重检期间保留旧
    /// 行状态（横幅副文案 + 顶栏转圈指示检查中），不整页
    /// 闪回灰色；与药丸同源同语义。
    private func status(for item: HealthCheckItem) -> (AppHealthStatusText.Status, String) {
        guard let result = result(for: item) else {
            if viewModel.isCheckingHealth {
                return (.checking, LS("health.status.checking"))
            }
            return (.unknown, LS("health.status.unknown"))
        }
        if result.isUnknown || !result.isApplicable {
            return (.unknown, result.detail ?? LS("health.status.unknown"))
        }
        if result.isPassing {
            return (.ok, result.detail ?? LS("health.status.ok"))
        }
        return (.bad, result.detail ?? LS("health.status.bad"))
    }

    private func healthRow(item: HealthCheckItem) -> some View {
        let rowStatus = status(for: item)
        return HStack(spacing: 10) {
            Text(title(for: item))
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
            Spacer()
            AppHealthStatusText(status: rowStatus.0, text: rowStatus.1)
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
    }
}

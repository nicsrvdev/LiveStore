import SwiftUI

// MARK: - MyAppsView（我的应用）
//
// 原型：SCREEN_INVENTORY Screen 2（apps）。
// 结构：顶部三段式导航（文字返回「‹ 应用」+ 居中标题「我的应用」+
// 右侧蓝色实心 pill「全部刷新」）、刷新头、步骤卡、
// 「ID 签名安装」分组、导入 pill + 门控说明、「更新」区空态。
// 导航（NAVIGATION_MAP #6–#8）：文字返回 → 首页（真实导航栈回退）；
// 刷新头整块 → 刷新记录；「全部刷新」触发刷新流程（原型无动作，
// 业务上在当前屏步骤卡内展示进度）。
//
// 本地 ViewModel（仅占位 UI 态）：进行中的步骤流程（nil = 无进行中任务）。
// 真实应用列表、刷新状态、导入上限待 Phase 2+ 接线。

final class MyAppsViewModel: ObservableObject {
    /// 进行中的步骤流程；nil = 无进行中任务（显示 Pending 空态）。
    /// 接线点（Phase 2+）：Refresh 步骤状态机
    ///（FEATURE_INVENTORY §2 · 单步进卡片 / 刷新状态机）。
    @Published var activeFlow: AppStepCard.Flow? = nil
    @Published var currentStepIndex: Int? = nil
    @Published var failedStepIndex: Int? = nil
    /// 导入是否可用（原型为 disabled 置灰态 + 门控说明）。
    /// 接线点（Phase 2+）：Container 应用数量上限
    ///（FEATURE_INVENTORY §4 · Guest 导入 IPA；§7 · 禁用应用数量限制）。
    @Published var isImportEnabled: Bool = false
    /// 刷新头点按 → 刷新记录（真实导航栈跳转）。
    @Published var showHistory: Bool = false
}

struct MyAppsView: View {
    @StateObject private var viewModel = MyAppsViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                refreshHeader
                stepCardSection
                AppSectionTitle(LS("myapps.section.signed"), isFirst: false)
                signedAppsSection
                importSection
                AppSectionTitle(LS("myapps.section.updates"))
                AppEmptyState(
                    title: LS("myapps.updates.empty.title"),
                    detail: LS("myapps.updates.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §6 · 应用更新检测 / 更新页（自动检查更新）"
                )
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                AppTextBack(parentTitle: LS("nav.parent.apps")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                Text(LS("myapps.title"))
                    .font(AppFont.centeredNavTitle())
                    .foregroundStyle(AppColors.label)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                AppPillButton(title: LS("myapps.refresh.all")) {
                    // 接线点（Phase 2+）：触发全部应用刷新
                    //（FEATURE_INVENTORY §2 · 全部应用刷新），
                    // 进度在当前屏步骤卡内展示。Phase 1 无业务动作，
                    // 不做假刷新、不写假步骤。
                }
            }
        }
    }

    // MARK: - 刷新头（整块可点 → 刷新记录）

    private var refreshHeader: some View {
        AppRefreshHeader(
            title: LS("myapps.refresh.header.title"),
            subtitle: LS("myapps.refresh.header.subtitle"),
            status: .unknown
        ) {
            viewModel.showHistory = true
        }
        .navigationDestination(isPresented: $viewModel.showHistory) {
            HistoryView()
        }
    }

    // MARK: - 步骤卡（无进行中任务时为 Pending 空态；无流程切换 chip）

    @ViewBuilder
    private var stepCardSection: some View {
        if let flow = viewModel.activeFlow {
            AppStepCard(
                flow: flow,
                currentStepIndex: viewModel.currentStepIndex,
                failedStepIndex: viewModel.failedStepIndex,
                note: LS("stepcard.note.pending")
            )
        } else {
            AppEmptyState(
                title: LS("myapps.stepcard.empty.title"),
                detail: LS("myapps.stepcard.empty.detail"),
                featureRef: "FEATURE_INVENTORY §2 · 单步进卡片（每任务一张嵌入式进度卡）"
            )
        }
    }

    // MARK: - ID 签名安装分组（业务数据区：Phase 1 为空态）

    private var signedAppsSection: some View {
        AppEmptyState(
            title: LS("myapps.signed.empty.title"),
            detail: LS("myapps.signed.empty.detail"),
            featureRef: "FEATURE_INVENTORY §4 · 已安装应用列表（活动 / 非活动 / 可更新分组）"
        )
    }

    // MARK: - 导入 pill（原型 disabled 置灰态 + 门控说明）

    private var importSection: some View {
        AppPillButton(
            title: LS("myapps.import.title"),
            systemImage: "plus",
            isEnabled: viewModel.isImportEnabled,
            gateNote: viewModel.isImportEnabled ? nil : LS("myapps.import.gate.note")
        ) {
            // 接线点（Phase 2+）：导入流程（文件选择 / TV 网页传输）。
            // Phase 1 按钮为禁用态，无动作。
        }
        .padding(.top, 4)
    }
}

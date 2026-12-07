import SwiftUI

// MARK: - HomeView（首页 / Dashboard）
//
// 原型：SCREEN_INVENTORY Screen 1（home）。
// 结构：顶部栏（＋ / 灯泡 / 健康药丸 / 布局切换 / 排序 / 齿轮）、
// 搜索框、下载细线、证书横幅、提示行、「应用」分区头 +「模块 ›」、
// 应用卡列表、底部计数、扇形 pill、下载圆圈。
// 导航（NAVIGATION_MAP #1–#5）：＋ → 安装；灯泡 → 我的应用；
// 健康药丸 → 健康；齿轮 → 设置；「模块 ›」→ 安装。
//
// 本地 ViewModel（仅占位 UI 态，不含业务数据）：
// 搜索文字、列表/网格布局、排序方向、提示行显隐、扇形 dock 开关、
// 下载进度（nil = 无进行中的下载）。
// 真实 guest 列表、剩余天数、证书到期、下载进度待 Phase 2+ 由
// Core/Container 与 Runtime 接线（接线点见下方注释）。

final class HomeViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var layout: AppCard.Layout = .list
    @Published var sortAscending: Bool = true
    @Published var isHintVisible: Bool = true
    @Published var isFanOpen: Bool = false
    /// 进行中的下载进度（0...1）；nil = 无进行中的下载。
    /// 接线点（Phase 2+）：Runtime 下载进度（FEATURE_INVENTORY §5 · 下载）。
    @Published var downloadProgress: Double? = nil
    /// 证书剩余天数；nil = 未接线（不渲染横幅，改显 Pending 空态）。
    /// 接线点（Phase 2+）：Signing 证书有效期跟踪。
    @Published var certDaysRemaining: Int? = nil

    /// 真实 guest 列表（Phase 1 为空；禁止填演示数据）。
    /// 接线点（Phase 2+）：Container Guest 列表
    ///（FEATURE_INVENTORY §4 · Guest 列表）。
    var apps: [String] { [] }

    var filteredApps: [String] {
        guard !searchText.isEmpty else { return apps }
        return apps.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }
}

struct HomeView: View {
    @StateObject private var viewModel = HomeViewModel()

    var body: some View {
        ZStack(alignment: .trailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    topBar
                    AppSearchBar(text: $viewModel.searchText, placeholder: LS("home.search.placeholder"))
                    // 下载细线：仅在有进行中的下载时出现。
                    AppDownloadLine(progress: viewModel.downloadProgress)
                    // 证书横幅区：无真实证书数据时可见地标注 Pending，
                    // 不渲染假的到期天数。
                    if let days = viewModel.certDaysRemaining {
                        AppCertBanner(daysRemaining: days)
                    } else {
                        AppEmptyState(
                            title: LS("home.cert.empty.title"),
                            detail: LS("home.cert.empty.detail"),
                            featureRef: "FEATURE_INVENTORY §1 · 证书有效期跟踪 / 到期警告通知 / 首页到期横幅"
                        )
                    }
                    if viewModel.isHintVisible {
                        AppHintRow(text: LS("home.hint.hidden.apps")) {
                            viewModel.isHintVisible = false
                        }
                    }
                    appsSectionHeader
                    appsList
                    AppBottomCount(visibleCount: viewModel.filteredApps.count)
                        .padding(.top, 8)
                }
                .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
            }
            // 扇形快切 pill（右边缘）；dock 内容为真实 guest 列表，Phase 1 为空态。
            AppFanSwitch(isDockOpen: $viewModel.isFanOpen, hasApps: false)
                .padding(.trailing, 0)
            // 下载圆圈：仅在有进行中的下载时出现（右下角）。
            if let progress = viewModel.downloadProgress {
                VStack {
                    Spacer()
                    AppDownloadCircle(progress: progress) {
                        viewModel.downloadProgress = nil
                    }
                    .padding(.init(top: 0, leading: 0, bottom: 22, trailing: 16))
                }
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - 顶部栏（原型 §1.1：自由排列圆按钮 + 居中健康药丸）

    private var topBar: some View {
        ZStack {
            HStack(spacing: 8) {
                NavigationLink(destination: InstallView()) {
                    glassIcon("plus", label: LS("home.topbar.install"))
                }
                NavigationLink(destination: MyAppsView()) {
                    // 存疑（UI_SPECIFICATION §8）：原型灯泡/问号形图标
                    // 与其“我的应用”功能不匹配，Phase 1 暂用 apps 图标，
                    // 待 srv 复核图标语义后定夺（见 docs/UI_SKELETON.md）。
                    glassIcon("square.stack", label: LS("home.topbar.myapps"))
                }
                Spacer()
                AppGlassRoundButton(systemImage: viewModel.layout == .list ? "square.grid.2x2" : "list.bullet", accessibilityLabel: LS("home.topbar.layout")) {
                    viewModel.layout = viewModel.layout == .list ? .grid : .list
                }
                AppGlassRoundButton(systemImage: "arrow.up.arrow.down", accessibilityLabel: LS("home.topbar.sort")) {
                    viewModel.sortAscending.toggle()
                }
                NavigationLink(destination: SettingsView()) {
                    glassIcon("gearshape.fill", label: LS("home.topbar.settings"))
                }
            }
            NavigationLink(destination: HealthView()) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppColors.success)
                        .frame(width: 8, height: 8)
                    Text(LS("home.health.pill"))
                        .font(AppFont.pill())
                        .foregroundStyle(AppColors.label)
                }
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func glassIcon(_ systemImage: String, label: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(AppColors.accent)
            .frame(width: 30, height: 30)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
            .accessibilityLabel(label)
    }

    // MARK: - 「应用」分区头 +「模块 ›」

    private var appsSectionHeader: some View {
        HStack {
            Text(LS("home.section.apps"))
                .font(AppFont.title1())
                .foregroundStyle(AppColors.label)
            Spacer()
            NavigationLink(destination: InstallView()) {
                HStack(spacing: 2) {
                    // 存疑（UI_SPECIFICATION §8）：原型「模块 ›」文案
                    // 与安装屏目标不匹配（可能是旧命名残留），Phase 1 保留
                    // 原型文案，待 Phase 2+ 决策是否改名。
                    Text(LS("home.section.modules"))
                        .font(AppFont.value())
                        .foregroundStyle(AppColors.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppColors.accent)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    // MARK: - 应用卡列表（业务数据区：Phase 1 为空态）

    @ViewBuilder
    private var appsList: some View {
        if !viewModel.searchText.isEmpty && viewModel.filteredApps.isEmpty {
            // 搜索无结果：原型唯一有设计的空态（纯 UI 空态，无 featureRef）。
            AppEmptyState(title: LS("home.search.no.result"))
        } else if viewModel.filteredApps.isEmpty {
            AppEmptyState(
                title: LS("home.apps.empty.title"),
                detail: LS("home.apps.empty.detail"),
                featureRef: "FEATURE_INVENTORY §4 · Guest 列表（网格 / 列表、搜索、自定义排序）"
            )
        } else {
            // 接线点（Phase 2+）：真实 guest 数据到达后，在此处按
            // viewModel.layout 渲染 AppCard（列表 / 网格变体），
            // 按 viewModel.sortAscending 排序；不得填演示数据。
            EmptyView()
        }
    }
}

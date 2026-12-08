import SwiftUI

// MARK: - SettingsView（设置）
//
// 原型：SCREEN_INVENTORY Screen 3（settings）。
// 结构：文字返回「‹ 首页」+ 大标题「设置」；
// 大类头「容器设置」（LC 图标，8 行）+ 大类头「签名设置」
//（SS 图标，7 行）；「关于 LiveStore」行 + 版本行。
// 导航（NAVIGATION_MAP #9–#24）：文字返回 → 首页（真实导航栈回退）；
// 子分类行 → 设置详情（CategoryDetailView，动态单屏）；
// 「关于 LiveStore」行 → 关于。
//
// Phase 7 Wave 2 设置壳：两大类可折叠，展开状态持久化
//（默认展开，与原型一致）；大类头换 LC/SS 真实图标；
// 单行子分类（详情只有一个设置项）在总览直接内联渲染
//（与详情共用 CategoryDetailContentView，不进详情页）——
// 当前 15 分类经核实均非单行（见 settingRowCount），
// 判定机制就绪，行数变化时自动生效。

/// 设置大类展开状态持久化（UI 状态，存标准 UserDefaults）。
enum SettingsExpansionStore {
    static let containerKey = "settings.category.container.expanded"
    static let signingKey = "settings.category.signing.expanded"

    /// 读展开状态；无记录时默认展开。
    static func isExpanded(key: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func setExpanded(_ expanded: Bool, key: String, defaults: UserDefaults = .standard) {
        defaults.set(expanded, forKey: key)
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var containerExpanded = SettingsExpansionStore.isExpanded(
        key: SettingsExpansionStore.containerKey
    )
    @State private var signingExpanded = SettingsExpansionStore.isExpanded(
        key: SettingsExpansionStore.signingKey
    )

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration

    /// 创建设置视图。证书服务为可选注入，供设置详情的证书/账户页
    /// 使用；未注入时相关页显示真实空态。账户 ViewModel 透传给
    /// 账户页登录接线（Wave 1b）；`configuration` 供签名设置
    /// D-11 开关真绑定（Wave 3，其余开关 Wave 4）。
    init(
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 原型 `.navhead`：文字返回「‹ 首页」+ 左对齐大标题「设置」20/700。
                HStack(spacing: 10) {
                    AppTextBack(parentTitle: LS("nav.parent.home")) {
                        dismiss()
                    }
                    Text(LS("settings.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                AppCategoryHeader(
                    title: LS("settings.category.container"),
                    imageName: "LCAppIcon",
                    isExpanded: containerExpanded
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        containerExpanded.toggle()
                    }
                    SettingsExpansionStore.setExpanded(
                        containerExpanded,
                        key: SettingsExpansionStore.containerKey
                    )
                }
                if containerExpanded {
                    categoryGroup(kinds: CategoryDetailKind.containerKinds)
                }
                AppCategoryHeader(
                    title: LS("settings.category.signing"),
                    imageName: "SSAppIcon",
                    isExpanded: signingExpanded
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        signingExpanded.toggle()
                    }
                    SettingsExpansionStore.setExpanded(
                        signingExpanded,
                        key: SettingsExpansionStore.signingKey
                    )
                }
                if signingExpanded {
                    categoryGroup(kinds: CategoryDetailKind.signingKinds)
                }
                AppGroupCard {
                    NavigationLink(destination: AboutView()) {
                        AppListRow(title: LS("settings.about.row"))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 20)
                // 版本行与关于页同源：Bundle 派生 Version 1.0 (N)。
                Text(AppVersionText.current)
                    .font(.system(size: 13.5))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    /// 一个大类的子分类分组：单行子分类内联渲染其详情内容，
    /// 其余行点按进详情页。
    private func categoryGroup(kinds: [CategoryDetailKind]) -> some View {
        AppGroupCard {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                if kind.isSingleRowInline {
                    inlineCategory(kind: kind, showsDivider: index < kinds.count - 1)
                } else {
                    NavigationLink(destination: CategoryDetailView(kind: kind, certificateService: certificateService, accountViewModel: accountViewModel, configuration: configuration)) {
                        categoryRow(kind: kind, showsDivider: index < kinds.count - 1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 8)
    }

    /// 单行子分类内联：行头（图标 + 标题，无 chevron）下直接渲染
    /// 与详情页共用的内容视图。
    private func inlineCategory(kind: CategoryDetailKind, showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            categoryRow(kind: kind, showsDivider: false, showsChevron: false)
            CategoryDetailContentView(
                kind: kind,
                certificateService: certificateService,
                accountViewModel: accountViewModel,
                configuration: configuration
            )
            .padding(.init(top: 0, leading: 14, bottom: 12, trailing: 14))
            if showsDivider {
                Divider()
                    .padding(.leading, 53)
            }
        }
        .background(AppColors.groupBackground)
    }

    /// 子分类行内容（NavigationLink 的 label；行本身不包 Button，
    /// 避免 NavigationLink 与 Button 嵌套抢点按）。
    private func categoryRow(
        kind: CategoryDetailKind,
        showsDivider: Bool,
        showsChevron: Bool = true
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: kind.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(kind.iconColor)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(kind.title)
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                Spacer()
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppColors.tertiaryLabel)
                }
            }
            .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
            .frame(minHeight: 44)
            if showsDivider {
                Divider()
                    .padding(.leading, 53)
            }
        }
        .background(AppColors.groupBackground)
    }
}

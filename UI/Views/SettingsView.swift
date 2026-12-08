import SwiftUI

// MARK: - SettingsView（设置）
//
// 原型：SCREEN_INVENTORY Screen 3（settings）。
// 结构：文字返回「‹ 首页」+ 大标题「设置」；
// 大类头「容器设置」（8 行）+ 大类头「签名设置」（6 行）；
// 「关于 LiveStore」行 + 版本行。
// 导航（NAVIGATION_MAP #9–#24）：文字返回 → 首页（真实导航栈回退）；
// 14 个子分类行 → 设置详情（CategoryDetailView，动态单屏）；
// 「关于 LiveStore」行 → 关于。
// 原型两大类始终展开（无折叠/展开控件），Phase 1 同样默认展开。
// 设置总览页无死端（14 行全部可进详情）；所有开关都在详情页内，
// 总览页不直接暴露开关。

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?

    /// 创建设置视图。证书服务为可选注入（Wave 7 接线真实服务），
    /// 供设置详情的证书/账户页使用；未注入时相关页显示真实空态。
    /// 账户 ViewModel 透传给账户页登录接线（Wave 1b）。
    init(
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil
    ) {
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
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
                    systemImage: "shippingbox.fill",
                    gradient: [Color(red: 0.282, green: 0.282, blue: 0.306),
                               Color(red: 0.090, green: 0.090, blue: 0.102)]
                )
                AppGroupCard {
                    ForEach(Array(CategoryDetailKind.containerKinds.enumerated()), id: \.element) { index, kind in
                        NavigationLink(destination: CategoryDetailView(kind: kind, certificateService: certificateService, accountViewModel: accountViewModel)) {
                            categoryRow(kind: kind, showsDivider: index < CategoryDetailKind.containerKinds.count - 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
                AppCategoryHeader(
                    title: LS("settings.category.signing"),
                    systemImage: "balloon.fill",
                    gradient: [Color(red: 0.039, green: 0.518, blue: 1.0),
                               Color(red: 0.0, green: 0.333, blue: 0.702)]
                )
                AppGroupCard {
                    ForEach(Array(CategoryDetailKind.signingKinds.enumerated()), id: \.element) { index, kind in
                        NavigationLink(destination: CategoryDetailView(kind: kind, certificateService: certificateService, accountViewModel: accountViewModel)) {
                            categoryRow(kind: kind, showsDivider: index < CategoryDetailKind.signingKinds.count - 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
                AppGroupCard {
                    NavigationLink(destination: AboutView()) {
                        AppListRow(title: LS("settings.about.row"))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 20)
                Text(LS("settings.version.line"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(AppColors.secondaryLabel)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                AppFootnote(LS("settings.version.pending.note"))
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    /// 子分类行内容（NavigationLink 的 label；行本身不包 Button，
    /// 避免 NavigationLink 与 Button 嵌套抢点按）。
    private func categoryRow(kind: CategoryDetailKind, showsDivider: Bool) -> some View {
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
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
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

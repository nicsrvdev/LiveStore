import SwiftUI

// MARK: - AboutView（关于）
//
// 原型：SCREEN_INVENTORY Screen 5（about）。
// 结构：圆形返回按钮（回设置）+ 标题「关于」；居中头（92pt 真实
// App 图标 + 应用名「LiveStore」+ Bundle 派生版本）；
// 「致谢」分组（LiveContainer 及其作者 / SideStore 团队 /
// 资源设计器 Chris (LitRitt) / 许可证，许可证行点按打开全文）；
// 致谢下方个人自用声明脚注（与原项目及原作者无关，勿去原作者处
// 提 Issue，与 README 口径一致）；「项目」分组（Bundle ID 行 +
// GitHub 蓝色链接行，外链）。
// 导航（NAVIGATION_MAP #24/#28）：设置 → 关于；返回 → 设置
//（真实导航栈回退，不写死目标）。
// 许可证全文为仓内 LICENSE（AGPL-3.0，源自 base LiveStore-rename），
// 打包副本在 Resources/LICENSE.txt，sheet 直接读 Bundle 内文本；
// 读不到时如实提示并给出 GNU 官网链接，不编造文本。

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showLicense = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("about.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                AppAboutHeader(appName: "LiveStore", versionText: AppVersionText.current)
                AppSectionTitle(LS("about.section.credits"))
                AppGroupCard {
                    AppListRow(
                        title: LS("about.credits.livecontainer"),
                        subtitle: LS("about.credits.livecontainer.detail"),
                        style: .textOnly,
                        trailing: .none,
                        showsDivider: true
                    )
                    AppListRow(
                        title: LS("about.credits.sidestore"),
                        subtitle: LS("about.credits.sidestore.detail"),
                        style: .textOnly,
                        trailing: .none,
                        showsDivider: true
                    )
                    AppListRow(
                        title: "Chris (LitRitt)",
                        subtitle: LS("about.credits.designer"),
                        style: .textOnly,
                        trailing: .none,
                        showsDivider: true
                    )
                    AppListRow(
                        title: LS("about.credits.license"),
                        subtitle: "AGPL-3.0",
                        style: .plain,
                        trailing: .chevron
                    ) {
                        showLicense = true
                    }
                }
                AppFootnote(LS("about.disclaimer"))
                AppSectionTitle(LS("about.section.project"))
                AppGroupCard {
                    AppListRow(
                        title: LS("about.bundle.id"),
                        style: .keyValue,
                        trailing: .value(AppVersionText.bundleIdentifier),
                        showsDivider: true
                    )
                    Link(destination: URL(string: "https://github.com/nicsrvdev/LiveStore")!) {
                        AppListRow(title: "GitHub", style: .link, trailing: .chevron)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showLicense) {
            LicenseTextView()
        }
    }
}

/// 许可证全文（读 Bundle 内 LICENSE.txt；缺失时如实提示 + 官网链接）。
struct LicenseTextView: View {
    @Environment(\.dismiss) private var dismiss

    /// Bundle 内许可证文本；读不到为 nil。
    private var licenseText: String? {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let licenseText {
                        Text(licenseText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(AppColors.label)
                            .textSelection(.enabled)
                    } else {
                        Text(LS("about.license.unavailable"))
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.secondaryLabel)
                        Link(
                            "GNU Affero General Public License v3",
                            destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!
                        )
                        .font(AppFont.body())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(AppColors.pageBackground)
            .navigationTitle(LS("about.credits.license"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LS("common.done")) { dismiss() }
                }
            }
        }
    }
}

import SwiftUI

// MARK: - AboutView（关于）
//
// 原型：SCREEN_INVENTORY Screen 5（about）。
// 结构：圆形返回按钮（回设置）+ 标题「关于」；居中头（92pt 图标 +
// 应用名「LiveStore」+ 版本）；「致谢」分组（键值行）；
// 「项目」分组（GitHub 蓝色链接行 + chevron，外链）。
// 导航（NAVIGATION_MAP #24/#28）：设置 → 关于；返回 → 设置
//（真实导航栈回退，不写死目标）。
// 致谢信息为业务/项目数据：Phase 1 以 Pending 空态呈现，
// 不填演示的致谢名单；GitHub 链接为原型写明的真实项目地址，予以保留。

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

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
                AppAboutHeader(appName: "LiveStore", versionText: LS("about.version.line"))
                AppFootnote(LS("settings.version.pending.note"))
                AppSectionTitle(LS("about.section.credits"))
                AppEmptyState(
                    title: LS("about.credits.empty.title"),
                    detail: LS("about.credits.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §7 · 关于页 / 赞助头（Patreon）"
                )
                AppSectionTitle(LS("about.section.project"))
                AppGroupCard {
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
    }
}

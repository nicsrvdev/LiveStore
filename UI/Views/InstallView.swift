import SwiftUI

// MARK: - InstallView（安装）
//
// 原型：SCREEN_INVENTORY Screen 8（install）。
// 结构：圆形返回按钮 + 标题「安装」；分组列表（5 个安装入口行）；
// 说明条（点按对应行后 inline 展开）。
// 导航（NAVIGATION_MAP #1–#2/#30–#31）：首页 ＋ 按钮与「模块 ›」进入；
// 「从源内安装」→ 源屏；返回按真实导航栈回哪去。
// 说明条文案取自原型 §8（安装方式说明，非业务数据）；
// 说明条是原型演示用的 inline 展开，不是真实文件选择器 / 输入框 /
// 登录页——真实流程待 Phase 2+ 按 iOS 规范以 sheet / 导航页实现。
// 「模块」管理页在原型中不存在（缺失，见 docs/UI_SKELETON.md）。
//
// 本地 ViewModel（仅占位 UI 态）：当前展开的说明条（nil = 全部收起）。

final class InstallViewModel: ObservableObject {
    /// 当前展开说明条的入口下标；nil = 全部收起。
    @Published var expandedNoteIndex: Int? = nil
}

struct InstallView: View {
    @StateObject private var viewModel = InstallViewModel()
    @Environment(\.dismiss) private var dismiss

    /// 5 个安装入口（图标色按 UI_SPECIFICATION §3.5 行顺序）。
    private var entries: [(icon: String, color: Color, titleKey: String, noteTitleKey: String, noteBodyKey: String)] {
        [
            ("doc.badge.plus", Color(red: 0.039, green: 0.518, blue: 1.0), "install.entry.file", "install.note.file.title", "install.note.file.body"),
            ("globe", Color(red: 0.188, green: 0.690, blue: 0.776), "install.entry.source", "install.note.source.title", "install.note.source.body"),
            ("link", Color(red: 0.369, green: 0.361, blue: 0.902), "install.entry.url", "install.note.url.title", "install.note.url.body"),
            ("person.crop.circle.badge.checkmark", Color(red: 1.0, green: 0.584, blue: 0.0), "install.entry.idsign", "install.note.idsign.title", "install.note.idsign.body"),
            ("puzzlepiece.extension", Color(red: 0.749, green: 0.353, blue: 0.949), "install.entry.module", "install.note.module.title", "install.note.module.body"),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("install.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                AppGroupCard {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        entryRow(index: index, entry: entry)
                        if index < entries.count - 1 {
                            Divider().padding(.leading, 53)
                        }
                    }
                }
                if let expanded = viewModel.expandedNoteIndex {
                    AppInstallNote(
                        title: LS(entries[expanded].noteTitleKey),
                        body: LS(entries[expanded].noteBodyKey)
                    )
                    .padding(.top, 12)
                }
                // 脚注含可见的 Pending 标注：真实安装流程（文件选择、链接输入、
                // 登录）待 Phase 2+ 接线，见 install.footnote 文案。
                AppFootnote(LS("install.footnote"))
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    @ViewBuilder
    private func entryRow(
        index: Int,
        entry: (icon: String, color: Color, titleKey: String, noteTitleKey: String, noteBodyKey: String)
    ) -> some View {
        if index == 1 {
            // 「从源内安装」是唯一跳转行 → 源屏。
            NavigationLink(destination: SourcesView()) {
                installRowContent(entry: entry, showsChevron: true)
            }
            .buttonStyle(.plain)
        } else {
            // 其余 4 行：点按展开/收起说明条（原型演示行为，真实 UI 态）。
            Button(action: {
                viewModel.expandedNoteIndex = viewModel.expandedNoteIndex == index ? nil : index
            }) {
                installRowContent(entry: entry, showsChevron: false)
            }
            .buttonStyle(.plain)
        }
    }

    private func installRowContent(
        entry: (icon: String, color: Color, titleKey: String, noteTitleKey: String, noteBodyKey: String),
        showsChevron: Bool
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(entry.color)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(LS(entry.titleKey))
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
    }
}

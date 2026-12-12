import SwiftUI

// MARK: - SourcesView（软件源）
//
// 原型：SCREEN_INVENTORY Screen 7（sources）。
// Phase 7 Wave 4b（P1）：真实源列表（官方源种子行在首位、
// 不可删；其余源可删）、添加源 sheet（URL 输入 → fetch/parse/
// 去重）、刷新全部、行进源详情。数据经 environmentObject 的
// SourceManagerViewModel（协调者在 ContentRootView 注入）。
// 失败诚实展示：单源刷新失败记在行副标题，动作失败弹窗。
// P8-066 入口分流：首页 + 进来 installTarget = .guest，获取装
// 容器、不判健康；侧载页「源」按钮进来 = .sideloaded，获取装
// 侧载、受侧载门控（健康红 / 满 3 锁获取，按钮侧已先变灰）。
// 更新两种入口都直达原安装目标覆盖，不受入口影响。

struct SourcesView: View {
    /// 首次安装目标（入口决定，P8-066）。
    let installTarget: InstallationTarget
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: SourceManagerViewModel

    @State private var showingAddSource = false
    @State private var newSourceInput = ""
    @State private var sourcePendingRemoval: SourceRow?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if viewModel.sources.isEmpty {
                    AppEmptyState(
                        title: LS("sources.empty.title"),
                        detail: LS("sources.empty.detail")
                    )
                    .padding(.top, 8)
                } else {
                    AppGroupCard {
                        ForEach(Array(viewModel.sources.enumerated()), id: \.element.id) { index, row in
                            sourceRow(row, showsDivider: index < viewModel.sources.count - 1)
                        }
                    }
                    .padding(.top, 8)
                }
                AppDashedAddButton(title: LS("sources.add.title")) {
                    newSourceInput = ""
                    showingAddSource = true
                }
                .padding(.top, 12)
                if !viewModel.sideloadedUpdates.isEmpty {
                    updatesSection
                }
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { viewModel.onAppear() }
        .sheet(isPresented: $showingAddSource) {
            addSourceSheet
        }
        // 安装目标选择 sheet 由根视图单点呈现（首页 /
        // 源页 / MyApps 共用同一共享状态）。
        .alert(
            LS("sources.remove.confirm.title"),
            isPresented: removalBinding,
            presenting: sourcePendingRemoval
        ) { row in
            Button(LS("sources.remove.confirm.action"), role: .destructive) {
                viewModel.removeSource(sourceID: row.id)
                sourcePendingRemoval = nil
            }
            Button(LS("common.cancel"), role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: { row in
            Text(String(format: LS("sources.remove.confirm.message"), row.name))
        }
        .alert(
            LS("sources.error.title"),
            isPresented: errorBinding
        ) {
            Button(LS("common.done"), role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    /// 可用更新列表（srv 2026-12-10：底部不再只报个数，
    /// 列具体可更新应用，名称 + 当前→新版本，点按走
    /// 现有安装/更新管线；srv 2026-12-11：更新区只列
    /// 侧载安装应用的更新，容器应用更新只在首页图标
    /// 箭头 / 源详情显示，不进更新区。侧载记录 ID 带
    /// 团队后缀与源内原始 ID 的匹配在检测器内处理
    /// （`SourceBundleIDMatcher` 剥后缀）。更新进行中
    /// 的行显示「更新中…」，重复点按由 ViewModel
    /// 安装守卫拦下。
    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppSectionTitle(LS("sources.updates.title"))
            AppGroupCard {
                ForEach(
                    Array(viewModel.sideloadedUpdates.enumerated()),
                    id: \.element.id
                ) { index, update in
                    AppListRow(
                        title: update.appName,
                        subtitle: String(
                            format: LS("sources.detail.version.update"),
                            update.installedVersion,
                            update.latestVersion
                        ),
                        trailing: .value(
                            viewModel.isInstalling(
                                bundleIdentifier: update.bundleIdentifier
                            )
                                ? LS("sources.updates.updating")
                                : LS("sources.detail.update.action")
                        ),
                        isBusy: viewModel.isInstalling(
                            bundleIdentifier: update.bundleIdentifier
                        ),
                        showsDivider: index < viewModel.sideloadedUpdates.count - 1
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.installUpdate(update)
                    }
                    .accessibilityLabel(String(
                        format: LS("home.update.accessibility"),
                        update.appName,
                        update.latestVersion
                    ))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                dismiss()
            }
            Text(LS("sources.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
            Spacer()
            AppPillButton(
                title: LS("sources.refresh.all"),
                systemImage: "arrow.clockwise",
                isEnabled: !viewModel.isBusy,
                gateNote: viewModel.isBusy ? LS("sources.busy.note") : nil
            ) {
                viewModel.refreshAll()
            }
        }
        .padding(.bottom, 4)
    }

    private func sourceRow(_ row: SourceRow, showsDivider: Bool) -> some View {
        HStack(spacing: 10) {
            NavigationLink(destination: SourceDetailView(
                sourceID: row.id, installTarget: installTarget
            )) {
                HStack(spacing: 10) {
                    sourceIcon(row)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(row.isOfficial ? LS("sources.official.name") : row.name)
                                .font(AppFont.body())
                                .foregroundStyle(AppColors.label)
                                .lineLimit(1)
                            if row.isOfficial {
                                Text(LS("sources.official.badge"))
                                    .font(AppFont.tiny())
                                    .foregroundStyle(AppColors.accent)
                                    .padding(.init(top: 1, leading: 6, bottom: 1, trailing: 6))
                                    .background(AppColors.accent.opacity(0.13))
                                    .clipShape(Capsule())
                            }
                        }
                        Text(rowSubtitle(row))
                            .font(AppFont.small())
                            .foregroundStyle(
                                row.lastRefreshError == nil
                                    ? AppColors.secondaryLabel
                                    : AppColors.danger
                            )
                            .lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppColors.tertiaryLabel)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !row.isOfficial {
                Button {
                    sourcePendingRemoval = row
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15))
                        .foregroundStyle(AppColors.danger)
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LS("sources.remove.action"))
            }
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().padding(.leading, 67)
            }
        }
    }

    private func rowSubtitle(_ row: SourceRow) -> String {
        if let error = row.lastRefreshError {
            return error
        }
        let count = String(format: LS("sources.app.count"), row.appCount)
        if let subtitle = row.subtitle, !subtitle.isEmpty {
            return "\(subtitle) · \(count)"
        }
        return count
    }

    @ViewBuilder
    private func sourceIcon(_ row: SourceRow) -> some View {
        if let iconURL = row.iconURL {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                iconPlaceholder
            }
            .frame(width: 43, height: 43)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            iconPlaceholder
        }
    }

    private var iconPlaceholder: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 20))
            .foregroundStyle(.white)
            .frame(width: 43, height: 43)
            .background(AppColors.accent)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var addSourceSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LS("sources.add.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
            Text(LS("sources.add.detail"))
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
            TextField(LS("sources.add.placeholder"), text: $newSourceInput)
                .font(AppFont.body())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .padding(12)
                .background(AppColors.insetBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            AppPillButton(
                title: LS("sources.add.confirm"),
                isEnabled: !viewModel.isBusy
                    && !newSourceInput.trimmingCharacters(in: .whitespaces).isEmpty,
                gateNote: viewModel.isBusy ? LS("sources.busy.note") : nil
            ) {
                Task {
                    if await viewModel.addSource(input: newSourceInput) {
                        showingAddSource = false
                    }
                }
            }
            Button(LS("common.cancel")) {
                showingAddSource = false
            }
            .font(AppFont.body())
            .foregroundStyle(AppColors.accent)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            Spacer()
        }
        .padding(.init(top: 20, leading: 16, bottom: 16, trailing: 16))
        .background(AppColors.pageBackground)
        .presentationDetents([.medium])
    }

    private var removalBinding: Binding<Bool> {
        Binding(
            get: { sourcePendingRemoval != nil },
            set: { if !$0 { sourcePendingRemoval = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}

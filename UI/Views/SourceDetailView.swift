import SwiftUI

// MARK: - SourceDetailView（源详情）
//
// Phase 7 Wave 4b（P1）新增：源信息头（名称/副标题/地址/
// 上次刷新/失败诚实展示）、应用列表（版本、更新徽章、
// 源内安装按钮）、新闻条目。首次安装恒直达侧载（P8-050
// 固定分流），健康红或免费帐户满 3 个时获取按钮变灰锁住
// （侧载门控）；已有更新时走 installUpdate 直达原安装
// 目标覆盖，不弹选择安装位置（与应用详情页同口径）。
// 批次 3 P10：应用行主体点按进 SourceAppDetailView。

struct SourceDetailView: View {
    let sourceID: String

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: SourceManagerViewModel
    @EnvironmentObject private var appState: AppState

    @State private var searchText = ""
    /// 侧载门控（健康 + 免费帐户 3 上限）；nil = 尚未加载完成。
    @State private var sideloadGate: SideloadGate? = nil

    private var record: SourceRecord? {
        viewModel.record(sourceID: sourceID)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let record {
                    sourceInfo(record)
                    appList(record)
                    newsList(record)
                } else {
                    AppEmptyState(
                        title: LS("sources.detail.missing.title"),
                        detail: LS("sources.detail.missing.detail")
                    )
                    .padding(.top, 8)
                }
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        // 侧载门控随健康结论与安装进行态刷新（安装完成计数
        // 变化时重算；门控未加载完成时放行，管线诚实报错兜底）。
        .task(id: appState.healthVerdict) {
            sideloadGate = await viewModel.sideloadGate(
                healthVerdict: appState.healthVerdict
            )
        }
        .task(id: viewModel.installingBundleIdentifiers) {
            sideloadGate = await viewModel.sideloadGate(
                healthVerdict: appState.healthVerdict
            )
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

    private var header: some View {
        HStack(spacing: 10) {
            AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                dismiss()
            }
            Text(record.map { $0.isOfficial ? LS("sources.official.name") : $0.name }
                ?? LS("sources.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
                .lineLimit(1)
            Spacer()
            AppPillButton(
                title: LS("sources.detail.refresh"),
                systemImage: "arrow.clockwise",
                isEnabled: !viewModel.isBusy,
                gateNote: viewModel.isBusy ? LS("sources.busy.note") : nil
            ) {
                viewModel.refresh(sourceID: sourceID)
            }
        }
        .padding(.bottom, 4)
    }

    private func sourceInfo(_ record: SourceRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let subtitle = record.subtitle {
                Text(subtitle)
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
            Text(record.sourceURL.absoluteString)
                .font(AppFont.small())
                .foregroundStyle(AppColors.tertiaryLabel)
                .lineLimit(2)
            if let error = record.lastRefreshError {
                Text(error)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.danger)
            } else if let refreshed = record.lastRefreshedAt {
                Text(String(
                    format: LS("sources.detail.lastRefreshed"),
                    refreshed.formatted(date: .abbreviated, time: .shortened)
                ))
                .font(AppFont.small())
                .foregroundStyle(AppColors.secondaryLabel)
            } else {
                Text(LS("sources.detail.neverRefreshed"))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
        }
        .padding(.top, 4)
    }

    private func filteredApps(_ record: SourceRecord) -> [SourceApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return record.apps }
        return record.apps.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder
    private func appList(_ record: SourceRecord) -> some View {
        AppSectionTitle(String(
            format: LS("sources.detail.apps.count"),
            record.apps.count
        ))
        if record.apps.isEmpty {
            AppEmptyState(
                title: LS("sources.detail.apps.empty.title"),
                detail: LS("sources.detail.apps.empty.detail")
            )
        } else {
            TextField(LS("sources.detail.search.placeholder"), text: $searchText)
                .font(AppFont.body())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(AppColors.insetBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.bottom, 8)
            AppGroupCard {
                let apps = filteredApps(record)
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    appRow(app, sourceID: record.id, showsDivider: index < apps.count - 1)
                }
            }
        }
    }

    private func appRow(_ app: SourceApp, sourceID: String, showsDivider: Bool) -> some View {
        let update = viewModel.update(forBundleIdentifier: app.bundleIdentifier)
        let latest = app.versions.first
        let installing = viewModel.installingBundleIdentifiers.contains(app.bundleIdentifier)
        return HStack(spacing: 10) {
            // 行主体点按进应用详情；安装按钮独立于链接之外，
            // 避免嵌套按钮与导航手势互相吞没。
            NavigationLink(destination: SourceAppDetailView(
                sourceID: sourceID,
                bundleIdentifier: app.bundleIdentifier
            )) {
                HStack(spacing: 10) {
                    appIcon(app)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(app.name)
                                .font(AppFont.body())
                                .foregroundStyle(AppColors.label)
                                .lineLimit(1)
                            if update != nil {
                                Text(LS("sources.detail.update.badge"))
                                    .font(AppFont.tiny())
                                    .foregroundStyle(.white)
                                    .padding(.init(top: 1, leading: 6, bottom: 1, trailing: 6))
                                    .background(AppColors.danger)
                                    .clipShape(Capsule())
                            }
                        }
                        Text(appSubtitle(app, latest: latest, update: update))
                            .font(AppFont.small())
                            .foregroundStyle(AppColors.secondaryLabel)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppColors.tertiaryLabel)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if latest == nil {
                Text(LS("sources.detail.noVersion"))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.tertiaryLabel)
            } else {
                // 首次安装才受侧载门控（健康红 / 免费帐户满 3 个
                // 时变灰 + 说明）；更新直达原目标覆盖，不受限。
                // 排队中（等装机槽）的行显示「排队中」，不冒充安装中。
                let gateLocked = update == nil && sideloadGate?.allowed == false
                let queued = viewModel.queuedBundleIdentifiers.contains(app.bundleIdentifier)
                AppPillButton(
                    title: queued ? LS("sources.detail.queued")
                        : installing ? LS("sources.detail.installing")
                        : (update != nil
                            ? LS("sources.detail.update.action")
                            : LS("sources.detail.install.action")),
                    isEnabled: !installing && !gateLocked,
                    gateNote: queued ? LS("sources.detail.queued.note")
                        : installing ? LS("sources.detail.installing.note")
                        : gateLocked ? (sideloadGate?.reason == .healthRed
                            ? LS("sources.detail.get.gate.health.note")
                            : LS("sources.detail.get.gate.limit.note"))
                        : nil
                ) {
                    // 更新直达原目标覆盖（客人→容器、
                    // 侧载→侧载），不弹选择位置；首次
                    // 安装恒直达侧载。
                    if let update {
                        viewModel.installUpdate(update)
                    } else {
                        viewModel.install(app: app, sourceID: sourceID)
                    }
                }
            }
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().padding(.leading, 67)
            }
        }
    }

    private func appSubtitle(
        _ app: SourceApp,
        latest: SourceAppVersion?,
        update: SourceAppUpdate?
    ) -> String {
        var parts: [String] = []
        if let developer = app.developerName {
            parts.append(developer)
        }
        if let update {
            parts.append(String(
                format: LS("sources.detail.version.update"),
                update.installedVersion,
                update.latestVersion
            ))
        } else if let latest {
            parts.append(String(
                format: LS("sources.detail.version"),
                latest.version
            ))
        }
        if let subtitle = app.subtitle {
            parts.append(subtitle)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func appIcon(_ app: SourceApp) -> some View {
        if let iconURL = app.iconURL {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                appIconPlaceholder
            }
            .frame(width: 43, height: 43)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            appIconPlaceholder
        }
    }

    private var appIconPlaceholder: some View {
        Image(systemName: "app.fill")
            .font(.system(size: 20))
            .foregroundStyle(.white)
            .frame(width: 43, height: 43)
            .background(AppColors.secondaryLabel)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func newsList(_ record: SourceRecord) -> some View {
        if !record.news.isEmpty {
            AppSectionTitle(LS("sources.detail.news.title"))
            AppGroupCard {
                ForEach(Array(record.news.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.label)
                        if let caption = item.caption {
                            Text(caption)
                                .font(AppFont.small())
                                .foregroundStyle(AppColors.secondaryLabel)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
                    .overlay(alignment: .bottom) {
                        if index < record.news.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}

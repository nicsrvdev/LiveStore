import SwiftUI

// MARK: - SourceDetailView（源详情）
//
// Phase 7 Wave 4b（P1）新增：源信息头（名称/副标题/地址/
// 上次刷新/失败诚实展示）、应用列表（版本、更新徽章、
// 源内安装按钮）、新闻条目。首次安装目标由入口决定
//（P8-066）：首页 + 进来装容器、不判健康；侧载页进来装侧载，
// 健康红或免费帐户满 3 个时获取按钮变灰锁住（侧载门控）。
// 已有更新时走 installUpdate 直达原安装目标覆盖，不弹选择
// 安装位置（与应用详情页同口径）。
// 批次 3 P10：应用行主体点按进 SourceAppDetailView。
// P8-061：行按钮与详情页大按钮共用 SourceAppActionButton
// 五态（排队中 / 正在安装… / 更新 / 打开 / 获取）；已装无
// 更新时显示「打开」走 openInstalledApp，不再显示「获取」重装。

struct SourceDetailView: View {
    let sourceID: String
    /// 首次安装目标（入口决定，P8-066）。
    let installTarget: InstallationTarget

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: SourceManagerViewModel
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var autoLoopback: AutoLoopbackCoordinator

    @State private var searchText = ""
    /// 侧载门控（健康 + 免费帐户 3 上限）；nil = 尚未加载完成。
    @State private var sideloadGate: SideloadGate? = nil

    /// 自动回环判定输入与放宽结论（与侧载页同口径）：
    /// 开关开且 Wi-Fi 下配对已加载+网络可达时获取不锁
    /// 健康红，蜂窝仍锁（判定函数保证）。
    private var autoLoopbackConfiguration: Configuration { Configuration() }
    private var autoLoopbackInputs: AutoLoopbackInputs {
        AutoLoopbackInputs(
            verdict: appState.healthVerdict,
            pairingFileLoaded: appState.pairingFileLoaded,
            networkReachable: appState.networkReachable,
            networkKind: appState.networkKind
        )
    }
    private var autoLoopbackRelaxed: Bool {
        AutoLoopbackDecision.importSourceRelaxed(
            enabled: autoLoopbackConfiguration.isAutoLoopbackEnabled,
            inputs: autoLoopbackInputs
        )
    }

    /// 侧载入口安装/更新包裹：黄色时先确认，确认后推迟
    /// 开回环到安装管线设备请求前（先下载）；容器入口不经
    /// 回环，直接执行。
    private func performWithLoopback(_ action: @escaping () async -> Void) {
        guard installTarget == .sideloaded else {
            Task { await action() }
            return
        }
        let configuration = autoLoopbackConfiguration
        let inputs = autoLoopbackInputs
        Task {
            await autoLoopback.performWithLoopbackIfNeeded(
                enabled: configuration.isAutoLoopbackEnabled,
                inputs: inputs,
                configuration: configuration,
                deferOpenUntilDeviceInstall: true,
                action: action
            )
        }
    }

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
        // 容器入口不判健康，不查门控（P8-066）。
        .task(id: appState.healthVerdict) {
            guard installTarget == .sideloaded else { return }
            sideloadGate = await viewModel.sideloadGate(
                healthVerdict: appState.healthVerdict,
                autoLoopbackRelaxed: autoLoopbackRelaxed
            )
        }
        .task(id: viewModel.installingBundleIdentifiers) {
            guard installTarget == .sideloaded else { return }
            sideloadGate = await viewModel.sideloadGate(
                healthVerdict: appState.healthVerdict,
                autoLoopbackRelaxed: autoLoopbackRelaxed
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
        return HStack(spacing: 10) {
            // 行主体点按进应用详情；安装按钮独立于链接之外，
            // 避免嵌套按钮与导航手势互相吞没。
            NavigationLink(destination: SourceAppDetailView(
                sourceID: sourceID,
                bundleIdentifier: app.bundleIdentifier,
                installTarget: installTarget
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
                // 五态按钮（P8-061）：标题 / 禁用 / 门控说明
                // 全部由共用组件按 SourceRowState 决出；本处
                // 只 resolve 状态与传回调。首次安装目标由入口
                // 决定（P8-066：容器入口装容器，侧载入口装侧载），
                // 更新直达原目标覆盖，已装无更新时打开应用。
                SourceAppActionButton(
                    state: viewModel.rowState(forBundleIdentifier: app.bundleIdentifier),
                    sideloadGate: sideloadGate,
                    onOpen: { viewModel.openInstalledApp(bundleIdentifier: app.bundleIdentifier) },
                    onInstall: {
                        performWithLoopback {
                            viewModel.install(
                                app: app, sourceID: sourceID,
                                forcedTarget: installTarget == .guest ? .guest : nil
                            )
                        }
                    },
                    onUpdate: { update in
                        performWithLoopback { viewModel.installUpdate(update) }
                    }
                )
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

// MARK: - SourceAppActionButton（源行 + 应用详情共用的五态操作按钮）
//
// P8-061：源详情行与应用详情大按钮此前是同一套四态逻辑
// （排队中 / 正在安装… / 更新 / 获取），已装无更新的应用
// 仍显示「获取」，点按会重装；现按 SourceRowState 分五态，
// 已装无更新时显示「打开」。两处视图只负责 resolve 状态与
// 传回调，标题、禁用与门控说明全部收敛在这里，一次改动两边
// 生效。官方源与第三方源不做区分：两处视图本来就是同一套
// 代码渲染所有源。
//
// 五态：
// - .queued → 「排队中」，禁用，说明 sources.detail.queued.note
// - .installing → 「正在安装…」，禁用，说明 sources.detail.installing.note
// - .updateAvailable → 「更新」，可点，走 onUpdate（直达原目标
//   覆盖，不受侧载门控限制）
// - .installed → 「打开」，可点，走 onOpen（不受侧载门控限制）
// - .notInstalled → 「获取」，走 onInstall；只有这一态受侧载
//   门控（健康红 / 免费帐户满 3 个时变灰 + 门控说明）
struct SourceAppActionButton: View {
    let state: SourceRowState
    let sideloadGate: SideloadGate?
    let onOpen: () -> Void
    let onInstall: () -> Void
    let onUpdate: (SourceAppUpdate) -> Void

    /// 侧载门控只在首次安装态生效。
    private var gateLocked: Bool {
        if case .notInstalled = state {
            return sideloadGate?.allowed == false
        }
        return false
    }

    private var title: String {
        switch state {
        case .queued:
            return LS("sources.detail.queued")
        case .installing:
            return LS("sources.detail.installing")
        case .updateAvailable:
            return LS("sources.detail.update.action")
        case .installed:
            return LS("sources.detail.open.action")
        case .notInstalled:
            return LS("sources.detail.install.action")
        }
    }

    private var isEnabled: Bool {
        switch state {
        case .queued, .installing:
            return false
        case .updateAvailable, .installed:
            return true
        case .notInstalled:
            return !gateLocked
        }
    }

    private var gateNote: String? {
        switch state {
        case .queued:
            return LS("sources.detail.queued.note")
        case .installing:
            return LS("sources.detail.installing.note")
        case .notInstalled:
            if gateLocked {
                return sideloadGate?.reason == .healthRed
                    ? LS("sources.detail.get.gate.health.note")
                    : LS("sources.detail.get.gate.limit.note")
            }
            return nil
        case .updateAvailable, .installed:
            return nil
        }
    }

    var body: some View {
        AppPillButton(
            title: title,
            isEnabled: isEnabled,
            gateNote: gateNote
        ) {
            switch state {
            case .queued, .installing:
                break
            case .updateAvailable(let update):
                onUpdate(update)
            case .installed:
                onOpen()
            case .notInstalled:
                onInstall()
            }
        }
    }
}

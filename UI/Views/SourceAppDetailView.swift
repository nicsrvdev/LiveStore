import SwiftUI

// MARK: - SourceAppDetailView（源内应用详情）
//
// 批次 3 P10 新增：由 SourceDetailView 应用行点按进入。
// 数据全部来自源解析结果（SourceApp：screenshotURLs /
// localizedDescription / versions 等已解析字段），经
// ViewModel 按 sourceID + bundleIdentifier 实时取行，源刷新
// 后本页随之更新；应用已不在源内时诚实空态，不展示过期快照。
// 安装/更新与源行同一管线：有更新走 installUpdate，无更新走
// install（目标由入口决定，P8-066：容器入口装容器不判健康，
// 侧载入口装侧载且健康红或免费帐户满 3 个时获取按钮变灰
// 锁住）。P8-061：大按钮与源行共用 SourceAppActionButton
// 五态，已装无更新时显示「打开」走 openInstalledApp，不再
// 显示「获取」重装。
//
// 权限/隐私：AltSource 的 appPermissions / privacy 字段当前
// 模型与解析器均未保留（SourceApp 无对应字段），本页只做
// 诚实空态，不伪造权限清单；待解析层补字段后再接真实数据。

struct SourceAppDetailView: View {
    let sourceID: String
    let bundleIdentifier: String
    /// 首次安装目标（入口决定，P8-066）。
    let installTarget: InstallationTarget

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: SourceManagerViewModel
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var autoLoopback: AutoLoopbackCoordinator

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

    private var app: SourceApp? {
        viewModel.app(sourceID: sourceID, bundleIdentifier: bundleIdentifier)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let app {
                    hero(app)
                    screenshots(app)
                    description(app)
                    versions(app)
                    info(app)
                    privacy
                } else {
                    AppEmptyState(
                        title: LS("sources.appDetail.missing.title"),
                        detail: LS("sources.appDetail.missing.detail")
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
            Text(app?.name ?? LS("sources.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
                .lineLimit(1)
            Spacer()
        }
        .padding(.bottom, 4)
    }

    // MARK: - 头部（图标 / 名称 / 安装·更新）

    private func hero(_ app: SourceApp) -> some View {
        let update = viewModel.update(forBundleIdentifier: app.bundleIdentifier)
        let latest = app.versions.first
        return HStack(spacing: 14) {
            appIcon(app, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(AppFont.title3())
                        .foregroundStyle(AppColors.label)
                        .lineLimit(2)
                    if update != nil {
                        Text(LS("sources.detail.update.badge"))
                            .font(AppFont.tiny())
                            .foregroundStyle(.white)
                            .padding(.init(top: 1, leading: 6, bottom: 1, trailing: 6))
                            .background(AppColors.danger)
                            .clipShape(Capsule())
                    }
                }
                if let subtitle = heroSubtitle(app, latest: latest, update: update) {
                    Text(subtitle)
                        .font(AppFont.secondary())
                        .foregroundStyle(AppColors.secondaryLabel)
                        .lineLimit(3)
                }
                if latest == nil {
                    Text(LS("sources.detail.noVersion"))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.tertiaryLabel)
                        .padding(.top, 4)
                } else {
                    // 五态按钮（P8-061）：与源详情行共用
                    // SourceAppActionButton，本处只 resolve
                    // 状态与传回调。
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
                    .padding(.top, 4)
                }
            }
            Spacer()
        }
        .padding(.top, 8)
    }

    private func heroSubtitle(
        _ app: SourceApp,
        latest: SourceAppVersion?,
        update: SourceAppUpdate?
    ) -> String? {
        var parts: [String] = []
        if let developer = app.developerName {
            parts.append(developer)
        }
        if let subtitle = app.subtitle {
            parts.append(subtitle)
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
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func appIcon(_ app: SourceApp, size: CGFloat) -> some View {
        if let iconURL = app.iconURL {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                appIconPlaceholder(size: size)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        } else {
            appIconPlaceholder(size: size)
        }
    }

    private func appIconPlaceholder(size: CGFloat) -> some View {
        Image(systemName: "app.fill")
            .font(.system(size: size * 0.47))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(AppColors.secondaryLabel)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
    }

    // MARK: - 截图（横滑）

    @ViewBuilder
    private func screenshots(_ app: SourceApp) -> some View {
        AppSectionTitle(LS("sources.appDetail.screenshots.title"))
        if app.screenshotURLs.isEmpty {
            AppEmptyState(
                title: LS("sources.appDetail.screenshots.empty.title"),
                detail: LS("sources.appDetail.screenshots.empty.detail")
            )
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(app.screenshotURLs.enumerated()), id: \.offset) { index, url in
                        screenshot(url, index: index)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
        }
    }

    private func screenshot(_ url: URL, index: Int) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(height: 320)
            case .failure:
                screenshotPlaceholder
            case .empty:
                screenshotPlaceholder
                    .overlay { ProgressView() }
            @unknown default:
                screenshotPlaceholder
            }
        }
        .background(AppColors.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel(String(
            format: LS("sources.appDetail.screenshot.accessibility"),
            index + 1
        ))
    }

    private var screenshotPlaceholder: some View {
        Image(systemName: "photo")
            .font(.system(size: 28))
            .foregroundStyle(AppColors.tertiaryLabel)
            .frame(width: 148, height: 320)
    }

    // MARK: - 描述

    @ViewBuilder
    private func description(_ app: SourceApp) -> some View {
        AppSectionTitle(LS("sources.appDetail.description.title"))
        if let text = app.localizedDescription?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        {
            AppGroupCard {
                Text(text)
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
            }
        } else {
            AppEmptyState(
                title: LS("sources.appDetail.description.empty.title"),
                detail: LS("sources.appDetail.description.empty.detail")
            )
        }
    }

    // MARK: - 版本列表

    @ViewBuilder
    private func versions(_ app: SourceApp) -> some View {
        AppSectionTitle(String(
            format: LS("sources.appDetail.versions.title"),
            app.versions.count
        ))
        if app.versions.isEmpty {
            AppEmptyState(
                title: LS("sources.appDetail.versions.empty.title"),
                detail: LS("sources.appDetail.versions.empty.detail")
            )
        } else {
            AppGroupCard {
                ForEach(Array(app.versions.enumerated()), id: \.offset) { index, version in
                    versionRow(
                        version,
                        isLatestInSource: index == 0,
                        showsDivider: index < app.versions.count - 1
                    )
                }
            }
        }
    }

    private func versionRow(
        _ version: SourceAppVersion,
        isLatestInSource: Bool,
        showsDivider: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(String(format: LS("sources.detail.version"), version.version))
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                if isLatestInSource {
                    Text(LS("sources.appDetail.version.latest"))
                        .font(AppFont.tiny())
                        .foregroundStyle(.white)
                        .padding(.init(top: 1, leading: 6, bottom: 1, trailing: 6))
                        .background(AppColors.accent)
                        .clipShape(Capsule())
                }
                Spacer()
                if let date = version.date {
                    Text(date.formatted(date: .abbreviated, time: .omitted))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.tertiaryLabel)
                }
            }
            if let meta = versionMeta(version) {
                Text(meta)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
            if let notes = version.localizedDescription?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !notes.isEmpty
            {
                Text(notes)
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.secondaryLabel)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.init(top: 10, leading: 14, bottom: 10, trailing: 14))
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().padding(.leading, 14)
            }
        }
    }

    private func versionMeta(_ version: SourceAppVersion) -> String? {
        var parts: [String] = []
        if let build = version.buildVersion {
            parts.append(String(format: LS("sources.appDetail.version.build"), build))
        }
        if let size = version.size {
            parts.append(String(
                format: LS("sources.appDetail.version.size"),
                ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            ))
        }
        if let minOS = version.minOSVersion {
            parts.append(String(format: LS("sources.appDetail.version.minOS"), minOS))
        }
        if let maxOS = version.maxOSVersion {
            parts.append(String(format: LS("sources.appDetail.version.maxOS"), maxOS))
        }
        if let channel = version.channel {
            parts.append(String(format: LS("sources.appDetail.version.channel"), channel))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - 信息

    private func info(_ app: SourceApp) -> some View {
        var rows: [(label: String, value: String)] = [
            (LS("sources.appDetail.info.bundleID"), app.bundleIdentifier)
        ]
        if let developer = app.developerName {
            rows.append((LS("sources.appDetail.info.developer"), developer))
        }
        if let category = app.category {
            rows.append((LS("sources.appDetail.info.category"), category))
        }
        if let record {
            rows.append((
                LS("sources.appDetail.info.source"),
                record.isOfficial ? LS("sources.official.name") : record.name
            ))
        }
        return Group {
            AppSectionTitle(LS("sources.appDetail.info.title"))
            AppGroupCard {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .top, spacing: 12) {
                        Text(row.label)
                            .font(AppFont.body())
                            .foregroundStyle(AppColors.label)
                        Spacer()
                        Text(row.value)
                            .font(AppFont.value())
                            .foregroundStyle(AppColors.secondaryLabel)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    .padding(.init(top: 10, leading: 14, bottom: 10, trailing: 14))
                    .overlay(alignment: .bottom) {
                        if index < rows.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 权限与隐私（源未提供，诚实空态）

    private var privacy: some View {
        Group {
            AppSectionTitle(LS("sources.appDetail.privacy.title"))
            AppEmptyState(
                title: LS("sources.appDetail.privacy.empty.title"),
                detail: LS("sources.appDetail.privacy.empty.detail")
            )
        }
    }

    // MARK: - 错误（与 SourceDetailView 同一状态）

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}

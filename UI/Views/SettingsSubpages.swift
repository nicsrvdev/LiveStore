import SwiftUI
import UniformTypeIdentifiers

// MARK: - SettingsSubpages（设置子页，Phase 7 Wave 4a）
//
// 高级 / 技术 / 存储 / 多任务 / 证书的死端行逐行接真页：
// 配对文件管理、Anisette 服务器、描述文件管理、开发者门户、
// 备份与恢复、网络发现、SideJITServer、用户自定义、存储与
// 数据管理、错误日志、存储浏览器、多实例、教程、呼吸灯颜色、
// 免 JIT 诊断、诊断（开发者选项 / 实验性功能）。
// 数据与动作经 SettingsDetailViewModel；开关直绑 Configuration。

/// 子页脚手架：固定居中标题头（圆形返回在左）+ 滚动内容（与分类详情同款）。
struct SettingsSubpageScaffold<Content: View>: View {
    let title: String
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            // 固定居中标题头（不随滚动，防上划叠字越界）。
            AppSettingsHeader(title: title) {
                AppGlassRoundButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: LS("common.back")
                ) {
                    dismiss()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// 字节数格式化（存储页共用）。
func settingsByteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// 错误行（VM errorMessage 非空时显示）。
struct SettingsErrorRow: View {
    let message: String?
    var body: some View {
        if let message {
            Text(message)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        }
    }
}

/// 卡片旁就近反馈行（P8-013）：只显示属于本卡片动作的
/// 进行中 / 完成 / 失败，状态不再只沉在页底脚注。
struct SettingsFeedbackRow: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    let actions: [SettingsActionID]

    private var feedback: SettingsActionFeedback? {
        viewModel.actionFeedback.flatMap {
            actions.contains($0.id) ? $0 : nil
        }
    }

    var body: some View {
        SettingsActionStatusRow(
            isBusy: viewModel.busyActionID.map { actions.contains($0) }
                ?? false,
            message: feedback?.message,
            isError: feedback?.isError ?? false
        )
    }
}

/// 可编辑字段行（标签 + 右对齐输入框）。
struct SettingsFieldRow: View {
    let label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
            Spacer()
            TextField(label, text: $text)
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .autocapitalization(.none)
                .disableAutocorrection(true)
        }
        .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
    }
}

// MARK: - 配对文件管理

struct PairingFileManagementView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    @State private var showImporter = false
    @State private var showDeleteConfirm = false

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.pairing")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.pairing.status"),
                    style: .keyValue,
                    trailing: .value(
                        !viewModel.hasPairingFile
                            ? LS("loopback.pairing.notImported")
                            : viewModel.isPairingFileApplied
                                ? LS("loopback.pairing.applied")
                                : LS("loopback.pairing.importedNotApplied")
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.pairing.import"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .pairingImport,
                    showsDivider: viewModel.hasPairingFile
                ) {
                    showImporter = true
                }
                if viewModel.hasPairingFile {
                    if let url = viewModel.pairingFileURL {
                        ShareLink(item: url) {
                            AppListRow(
                                title: LS("settings.pairing.export"),
                                style: .link,
                                trailing: .none,
                                showsDivider: true
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    AppListRow(
                        title: LS("settings.pairing.delete"),
                        style: .danger,
                        trailing: .none,
                        isDisabled: viewModel.isBusy,
                        isBusy: viewModel.busyActionID == .pairingDelete
                    ) {
                        showDeleteConfirm = true
                    }
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel, actions: [.pairingImport, .pairingDelete]
            )
            AppFootnote(LS("settings.pairing.footnote"))
        }
        .task { viewModel.refreshPairingState() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.propertyList, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await viewModel.importPairingFile(from: url) }
                }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    viewModel.reportActionFailure(
                        .pairingImport, message: error.localizedDescription
                    )
                }
            }
        }
        .appConfirmationDialog(
            title: LS("settings.pairing.delete.confirm.title"),
            isPresented: $showDeleteConfirm,
            message: LS("settings.pairing.delete.confirm.message"),
            actions: [
                AppAlertAction(title: LS("settings.common.delete"), role: .destructive) {
                    Task { await viewModel.deletePairingFile() }
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {},
            ]
        )
    }
}

// MARK: - Anisette 服务器

struct AnisetteServerView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    private let configuration: Configuration
    @State private var offline: Bool
    @State private var onDevice: Bool
    @State private var showResetAdiConfirm = false
    /// 服务器列表：已有选中默认收起显示当前选中，点开才
    /// 展开；无选中默认展开。点标题行手动收起 / 展开。
    @State private var isServerListExpanded: Bool
    /// 页面生命周期内只自动加载 + 测延迟一次（不频繁 ping）；
    /// 从子页返回时 .task 重跑也靠此标记跳过。
    @State private var didPrepareServers = false

    init(viewModel: SettingsDetailViewModel, configuration: Configuration) {
        self.viewModel = viewModel
        self.configuration = configuration
        _offline = State(initialValue: configuration.isAnisetteOfflineMode)
        _onDevice = State(initialValue: configuration.useOnDeviceAnisette)
        _isServerListExpanded = State(
            initialValue: configuration.customAnisetteURL == nil
        )
    }

    private var modeText: String {
        switch viewModel.anisetteEffectiveMode {
        case .offline: return LS("settings.anisette.mode.offline")
        case .custom(let url): return url.absoluteString
        case .onDevice: return LS("settings.anisette.mode.ondevice")
        case .defaultRemote: return LS("settings.anisette.mode.default")
        }
    }

    /// 当前选中服务器在列表中的序号与名称（收起时显示）。
    private var selectedServerLabel: String? {
        guard let index = viewModel.anisetteServers.firstIndex(
            where: { $0.address == configuration.customAnisetteURL }
        ) else { return nil }
        let server = viewModel.anisetteServers[index]
        let name = server.name.isEmpty ? server.address : server.name
        return "\(index + 1). \(name)"
    }

    private func latencyText(forAddress address: String) -> String {
        switch viewModel.anisetteLatencies[address] {
        case .milliseconds(let value): return "\(value) ms"
        case .timeout: return LS("settings.anisette.latency.timeout")
        case .unreachable:
            return LS("settings.anisette.latency.unreachable")
        case .measuring: return "\u{2026}"
        case nil: return "\u{2014}"
        }
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.anisette")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.anisette.mode"),
                    style: .keyValue,
                    trailing: .value(modeText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.anisette.offline"),
                    trailing: .toggle(Binding(
                        get: { offline },
                        set: {
                            offline = $0
                            configuration.isAnisetteOfflineMode = $0
                        }
                    )),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.anisette.ondevice"),
                    trailing: .toggle(Binding(
                        get: { onDevice },
                        set: {
                            onDevice = $0
                            configuration.useOnDeviceAnisette = $0
                        }
                    ))
                )
            }
            AppGroupCard {
                SettingsFieldRow(
                    label: LS("settings.anisette.custom.url"),
                    text: $viewModel.customAnisetteURLText,
                    keyboard: .URL
                )
                Divider().padding(.leading, 14)
                AppListRow(
                    title: LS("settings.anisette.save.custom"),
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    viewModel.saveCustomAnisetteURL()
                    offline = configuration.isAnisetteOfflineMode
                }
                AppListRow(
                    title: LS("settings.anisette.restore.default"),
                    style: .link,
                    trailing: .none
                ) {
                    viewModel.restoreDefaultAnisette()
                    offline = configuration.isAnisetteOfflineMode
                    onDevice = configuration.useOnDeviceAnisette
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [.anisetteSaveCustom, .anisetteRestoreDefault]
            )
            AppSectionTitle(LS("settings.anisette.servers"), centered: true)
            AppGroupCard {
                // 标题行：有列表时点按收起 / 展开（收起显示当前
                // 选中）；无列表（首次加载失败）时点按重试加载。
                AppListRow(
                    title: isServerListExpanded
                        || viewModel.anisetteServers.isEmpty
                        ? LS("settings.anisette.load.servers")
                        : selectedServerLabel.map {
                            LS(
                                "settings.anisette.servers.current.selected"
                            ).replacingOccurrences(of: "%@", with: $0)
                        } ?? LS("settings.anisette.servers.current.none"),
                    subtitle: viewModel.anisetteServers.isEmpty
                        ? nil
                        : LS(isServerListExpanded
                            ? "settings.anisette.servers.tap.to.collapse"
                            : "settings.anisette.servers.tap.to.expand"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy
                        && viewModel.anisetteServers.isEmpty,
                    isBusy: viewModel.busyActionID == .anisetteLoadServers,
                    showsDivider: isServerListExpanded
                        && !viewModel.anisetteServers.isEmpty
                ) {
                    if viewModel.anisetteServers.isEmpty {
                        Task {
                            await viewModel.loadAnisetteServers()
                            await viewModel.measureAnisetteLatencies()
                        }
                    } else {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isServerListExpanded.toggle()
                        }
                    }
                }
                if isServerListExpanded {
                    ForEach(
                        Array(viewModel.anisetteServers.enumerated()),
                        id: \.element.id
                    ) { index, server in
                        AppListRow(
                            title: "\(index + 1). "
                                + (server.name.isEmpty
                                    ? server.address : server.name)
                                + "  \(latencyText(forAddress: server.address))",
                            subtitle: server.name.isEmpty
                                ? nil : server.address,
                            trailing: .check(
                                configuration.customAnisetteURL
                                    == server.address
                            ),
                            showsDivider: index
                                < viewModel.anisetteServers.count - 1
                        ) {
                            viewModel.selectAnisetteServer(server)
                            offline = configuration.isAnisetteOfflineMode
                        }
                    }
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [.anisetteLoadServers, .anisetteSelectServer]
            )
            if viewModel.anisetteServers.isEmpty && !viewModel.isBusy {
                AppFootnote(LS("settings.anisette.servers.empty"))
            }
            AppSectionTitle(LS("settings.anisette.clientconfig.title"), centered: true)
            AppGroupCard {
                AppListRow(
                    title: LS("settings.anisette.clientconfig.status"),
                    style: .keyValue,
                    trailing: .value(
                        viewModel.anisetteClientConfiguration.hasOverrides
                            ? LS("settings.anisette.clientconfig.overridden")
                            : LS("settings.anisette.clientconfig.default")
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.anisette.clientconfig.xcode"),
                    style: .keyValue,
                    trailing: .value(
                        viewModel.anisetteClientConfiguration.resolvedXcodeVersion
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.anisette.clientconfig.fetch"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .anisetteFetch,
                    showsDivider: true
                ) {
                    Task { await viewModel.fetchAnisetteClientConfiguration() }
                }
                AppListRow(
                    title: LS("settings.anisette.clientconfig.save"),
                    subtitle: viewModel.fetchedAnisetteHeaders.isEmpty
                        ? nil
                        : LS("settings.anisette.clientconfig.save.ready"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.fetchedAnisetteHeaders.isEmpty,
                    showsDivider: true
                ) {
                    viewModel.saveFetchedAnisetteOverrides()
                }
                AppListRow(
                    title: LS("settings.anisette.clientconfig.reset"),
                    style: .link,
                    trailing: .none
                ) {
                    viewModel.resetAnisetteClientConfiguration()
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [
                    .anisetteFetch, .anisetteSaveOverrides,
                    .anisetteResetOverrides,
                ]
            )
            AppFootnote(LS("settings.anisette.clientconfig.footnote"))
            AppGroupCard {
                AppListRow(
                    title: LS("settings.anisette.reset.adi"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .anisetteResetAdi
                ) {
                    showResetAdiConfirm = true
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(
                viewModel: viewModel, actions: [.anisetteResetAdi]
            )
            AppFootnote(LS("settings.anisette.footnote"))
        }
        .task {
            // 首次打开：缓存直接显示 + 后台静默更新（或无缓存
            // 自动加载一次），并测一次延迟；本页生命周期内不重复。
            guard !didPrepareServers else { return }
            didPrepareServers = true
            await viewModel.prepareAnisetteServers()
        }
        .appConfirmationDialog(
            title: LS("settings.anisette.reset.adi"),
            isPresented: $showResetAdiConfirm,
            message: LS("settings.anisette.reset.adi.confirm"),
            actions: [
                AppAlertAction(
                    title: LS("settings.anisette.reset.adi"),
                    role: .destructive
                ) {
                    Task { await viewModel.resetAdiPb() }
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel),
            ]
        )
    }
}

// MARK: - 描述文件管理

struct ProfilesManagementView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    @State private var profileToDelete: ProvisioningProfileInfo?

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.profiles")) {
            AppSectionTitle(LS("settings.profiles.installed"), centered: true)
            if viewModel.isBusy && !viewModel.profilesLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if viewModel.profiles.isEmpty {
                AppEmptyState(
                    title: LS("settings.profiles.empty.title"),
                    detail: LS("settings.profiles.empty.detail")
                )
            } else {
                AppGroupCard {
                    ForEach(
                        Array(viewModel.profiles.enumerated()), id: \.element.id
                    ) { index, profile in
                        AppListRow(
                            title: profile.name,
                            subtitle: profileSubtitle(profile),
                            trailing: .none,
                            isDisabled: viewModel.isBusy,
                            showsDivider: index < viewModel.profiles.count - 1
                        ) {
                            profileToDelete = profile
                        }
                    }
                }
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.common.refresh"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .profilesRefresh
                        || viewModel.busyActionID == .profileDelete
                ) {
                    Task { await viewModel.loadProfiles() }
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [.profilesRefresh, .profileDelete]
            )
            AppSectionTitle(LS("settings.profiles.apps"), centered: true)
            if viewModel.installedApps.isEmpty {
                AppFootnote(LS("settings.profiles.apps.empty"))
            } else {
                AppGroupCard {
                    ForEach(
                        Array(viewModel.installedApps.enumerated()),
                        id: \.element.id
                    ) { index, app in
                        AppListRow(
                            title: app.name,
                            subtitle: appSubtitle(app),
                            trailing: .none,
                            showsDivider: index < viewModel.installedApps.count - 1
                        )
                    }
                }
            }
            AppFootnote(LS("settings.profiles.footnote"))
        }
        .task { await viewModel.loadProfiles() }
        .appConfirmationDialog(
            title: LS("settings.profiles.delete.confirm.title"),
            isPresented: Binding(
                get: { profileToDelete != nil },
                set: { if !$0 { profileToDelete = nil } }
            ),
            message: LS("settings.profiles.delete.confirm.message"),
            actions: [
                AppAlertAction(title: LS("settings.common.delete"), role: .destructive) {
                    if let profileToDelete {
                        Task { await viewModel.removeProfile(id: profileToDelete.uuid) }
                    }
                    profileToDelete = nil
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    profileToDelete = nil
                },
            ]
        )
    }

    private func profileSubtitle(_ profile: ProvisioningProfileInfo) -> String {
        var parts: [String] = []
        if let appID = profile.applicationIdentifier { parts.append(appID) }
        if profile.isExpired {
            parts.append(LS("settings.common.expired"))
        } else if let expiry = profile.expirationDate {
            parts.append(
                LS("settings.profiles.expiry").replacingOccurrences(
                    of: "%@",
                    with: expiry.formatted(date: .abbreviated, time: .omitted)
                )
            )
        }
        return parts.joined(separator: " · ")
    }

    private func appSubtitle(_ app: InstalledAppRecord) -> String {
        var parts = [app.bundleIdentifier]
        if let expiry = app.expirationDate {
            parts.append(
                LS("settings.profiles.expiry").replacingOccurrences(
                    of: "%@",
                    with: expiry.formatted(date: .abbreviated, time: .omitted)
                )
            )
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 开发者门户（只读）

struct DeveloperPortalView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    let accountViewModel: AccountViewModel?

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.devportal")) {
            if let snapshot = accountViewModel?.snapshot, snapshot.isSignedIn {
                AppGroupCard {
                    AppListRow(
                        title: LS("settings.portal.account"),
                        style: .keyValue,
                        trailing: .value(
                            snapshot.accountEmail ?? snapshot.accountName ?? "—"
                        ),
                        showsDivider: true
                    )
                    AppListRow(
                        title: LS("settings.portal.team"),
                        style: .keyValue,
                        trailing: .value(
                            [snapshot.teamName, snapshot.teamIdentifier]
                                .compactMap { $0 }
                                .joined(separator: " · ")
                        )
                    )
                }
            } else {
                AppEmptyState(
                    title: LS("cat.account.empty.title"),
                    detail: LS("cat.account.empty.detail")
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.portal.load"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .portalLoad
                ) {
                    Task { await viewModel.loadPortalOverview() }
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(viewModel: viewModel, actions: [.portalLoad])
            if let overview = viewModel.portalOverview {
                AppSectionTitle(LS("settings.portal.appids"), centered: true)
                if overview.appIDs.isEmpty {
                    AppFootnote(LS("settings.portal.empty"))
                } else {
                    AppGroupCard {
                        ForEach(
                            Array(overview.appIDs.enumerated()), id: \.element.id
                        ) { index, appID in
                            AppListRow(
                                title: appID.bundleIdentifier,
                                subtitle: appIDSubtitle(appID),
                                trailing: .none,
                                showsDivider: index < overview.appIDs.count - 1
                            )
                        }
                    }
                }
                AppSectionTitle(LS("settings.portal.devices"), centered: true)
                if overview.devices.isEmpty {
                    AppFootnote(LS("settings.portal.empty"))
                } else {
                    AppGroupCard {
                        ForEach(
                            Array(overview.devices.enumerated()), id: \.element.id
                        ) { index, device in
                            AppListRow(
                                title: device.name,
                                subtitle: [device.identifier, device.status]
                                    .compactMap { $0 }
                                    .joined(separator: " · "),
                                trailing: .none,
                                showsDivider: index < overview.devices.count - 1
                            )
                        }
                    }
                }
            }
            AppFootnote(LS("settings.portal.footnote"))
        }
        .task {
            await accountViewModel?.refresh()
            await viewModel.loadPortalOverview()
        }
    }

    private func appIDSubtitle(_ appID: PortalAppIDInfo) -> String {
        var parts = [appID.name, appID.identifier]
        if let expiry = appID.expirationDate {
            parts.append(
                LS("settings.profiles.expiry").replacingOccurrences(
                    of: "%@",
                    with: expiry.formatted(date: .abbreviated, time: .omitted)
                )
            )
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - 备份与恢复

struct BackupRestoreView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    @State private var backupURL: URL?
    @State private var certURL: URL?
    @State private var showImporter = false

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.backup")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.backup.export"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .backupExport,
                    showsDivider: true
                ) {
                    Task { backupURL = await viewModel.exportBackupFile() }
                }
                if let backupURL {
                    ShareLink(item: backupURL) {
                        AppListRow(
                            title: LS("settings.common.share"),
                            style: .link,
                            trailing: .none,
                            showsDivider: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                AppListRow(
                    title: LS("settings.backup.import"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .backupImport,
                    showsDivider: true
                ) {
                    showImporter = true
                }
                AppListRow(
                    title: LS("settings.backup.export.cert"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .backupExportCert,
                    showsDivider: certURL != nil
                ) {
                    Task { certURL = await viewModel.exportActiveCertificateFile() }
                }
                if let certURL {
                    ShareLink(item: certURL) {
                        AppListRow(
                            title: LS("settings.common.share"),
                            style: .link,
                            trailing: .none
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [.backupExport, .backupImport, .backupExportCert]
            )
            AppFootnote(LS("settings.backup.footnote"))
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await viewModel.importBackup(from: url) }
                }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    viewModel.reportActionFailure(
                        .backupImport, message: error.localizedDescription
                    )
                }
            }
        }
    }
}

// MARK: - 网络发现（mDNS）

struct MDNSDiscoveryView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.mdns")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.mdns.search"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .mdnsSearch
                ) {
                    Task { await viewModel.searchMDNS() }
                }
            }
            if viewModel.isBusy {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if !viewModel.mdnsServices.isEmpty {
                AppGroupCard {
                    ForEach(
                        Array(viewModel.mdnsServices.enumerated()),
                        id: \.element.id
                    ) { index, service in
                        AppListRow(
                            title: service.name,
                            subtitle: "\(service.type) · \(service.domain)",
                            trailing: .none,
                            showsDivider: index < viewModel.mdnsServices.count - 1
                        )
                    }
                }
                .padding(.top, 12)
            } else if viewModel.mdnsSearched {
                AppEmptyState(
                    title: LS("settings.mdns.empty.title"),
                    detail: LS("settings.mdns.empty.detail")
                )
            } else {
                AppFootnote(LS("settings.mdns.not.searched"))
            }
            SettingsFeedbackRow(viewModel: viewModel, actions: [.mdnsSearch])
            AppFootnote(LS("settings.mdns.footnote"))
        }
    }
}

// MARK: - SideJITServer

struct SideJITServerView: View {
    private let configuration: Configuration
    @State private var address: String
    @State private var udid: String
    @State private var saved = false

    init(configuration: Configuration) {
        self.configuration = configuration
        _address = State(initialValue: configuration.lcSideJITServerAddress)
        _udid = State(initialValue: configuration.lcDeviceUDID)
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.sidejitserver")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.sidejit.status"),
                    style: .keyValue,
                    trailing: .value(
                        configuration.lcSideJITServerAddress.isEmpty
                            ? LS("settings.common.not.configured")
                            : LS("settings.common.configured")
                    ),
                    showsDivider: true
                )
                SettingsFieldRow(
                    label: LS("settings.sidejit.address"),
                    text: Binding(
                        get: { address },
                        set: { address = $0; saved = false }
                    ),
                    keyboard: .URL
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.sidejit.udid"),
                    text: Binding(
                        get: { udid },
                        set: { udid = $0; saved = false }
                    )
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.sidejit.save"),
                    style: .link,
                    trailing: .none
                ) {
                    configuration.lcSideJITServerAddress = address
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    configuration.lcDeviceUDID = udid
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    saved = true
                }
            }
            .padding(.top, 12)
            SettingsActionStatusRow(
                message: saved ? LS("settings.sidejit.saved") : nil
            )
            AppFootnote(LS("settings.sidejit.footnote"))
        }
    }
}

// MARK: - 用户自定义

struct UserCustomizationsView: View {
    @Environment(\.permissionCenter) private var permissionCenter
    private let configuration: Configuration
    @State private var backgroundService: Bool
    @State private var localVPN: Bool
    @State private var keepAnisetteData: Bool
    @State private var keepAnisetteHeaders: Bool
    @State private var notificationEnabled: Bool
    @State private var notificationMode: Int
    @State private var pairingProtocol: Int
    @State private var backend: Int
    @State private var turnOffName: String
    @State private var turnOnName: String

    init(configuration: Configuration) {
        self.configuration = configuration
        _backgroundService = State(initialValue: configuration.isBackgroundServiceEnabled)
        _localVPN = State(initialValue: configuration.useLocalVPN)
        _keepAnisetteData = State(initialValue: configuration.keepAnisetteDataAfterLogout)
        _keepAnisetteHeaders = State(
            initialValue: configuration.keepAnisetteHeadersAfterLogout
        )
        _notificationEnabled = State(
            initialValue: configuration.isRenewalNotificationEnabled
        )
        _notificationMode = State(
            initialValue: configuration.renewalNotificationMode == "failuresOnly" ? 1 : 0
        )
        switch configuration.preferredPairingProtocol {
        case "rppairing": _pairingProtocol = State(initialValue: 1)
        case "lockdown": _pairingProtocol = State(initialValue: 2)
        default: _pairingProtocol = State(initialValue: 0)
        }
        _backend = State(
            initialValue: configuration.minimuxerGatewayBackend == "libimobiledevice" ? 1 : 0
        )
        _turnOffName = State(initialValue: configuration.turnOffDataShortcutName)
        _turnOnName = State(initialValue: configuration.turnOnDataShortcutName)
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.advanced.custom")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.custom.background.service"),
                    trailing: .toggle(Binding(
                        get: { backgroundService },
                        set: {
                            backgroundService = $0
                            configuration.isBackgroundServiceEnabled = $0
                        }
                    )),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.background.mode"),
                    style: .keyValue,
                    trailing: .value(LS("settings.custom.background.mode.audio")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.local.vpn"),
                    trailing: .toggle(Binding(
                        get: { localVPN },
                        set: {
                            localVPN = $0
                            configuration.useLocalVPN = $0
                        }
                    )),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.pairing.protocol"),
                    trailing: .segmented(
                        [LS("settings.custom.pairing.auto"), "rppairing", "lockdown"],
                        Binding(
                            get: { pairingProtocol },
                            set: {
                                pairingProtocol = $0
                                switch $0 {
                                case 1:
                                    configuration.preferredPairingProtocol = "rppairing"
                                case 2:
                                    configuration.preferredPairingProtocol = "lockdown"
                                default:
                                    configuration.preferredPairingProtocol = nil
                                }
                            }
                        )
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.backend"),
                    trailing: .segmented(
                        ["idevice", "libimobiledevice"],
                        Binding(
                            get: { backend },
                            set: {
                                backend = $0
                                configuration.minimuxerGatewayBackend =
                                    $0 == 1 ? "libimobiledevice" : "idevice"
                            }
                        )
                    )
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("cat.renew.notification.enabled"),
                    trailing: .toggle(Binding(
                        get: { notificationEnabled },
                        set: {
                            notificationEnabled = $0
                            configuration.isRenewalNotificationEnabled = $0
                            // 打开时经统一权限服务请求系统权限
                            //（未决定才弹窗，已拒绝不反复弹；
                            // 与首启引导 / 设置「权限」区同一
                            // 服务）。未注入时回落临时实例。
                            if $0 {
                                let configuration = configuration
                                let permissionCenter = permissionCenter
                                Task { @MainActor in
                                    if let permissionCenter {
                                        await permissionCenter
                                            .request(.notifications)
                                    } else {
                                        await RenewalNotificationService(
                                            configuration: configuration
                                        ).requestAuthorizationIfNeeded()
                                    }
                                }
                            }
                        }
                    )),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.renew.notification.mode"),
                    trailing: .segmented(
                        [
                            LS("cat.renew.notification.mode.all"),
                            LS("cat.renew.notification.mode.failures"),
                        ],
                        Binding(
                            get: { notificationMode },
                            set: {
                                notificationMode = $0
                                configuration.renewalNotificationMode =
                                    $0 == 1 ? "failuresOnly" : "all"
                            }
                        )
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.keep.anisette.data"),
                    trailing: .toggle(Binding(
                        get: { keepAnisetteData },
                        set: {
                            keepAnisetteData = $0
                            configuration.keepAnisetteDataAfterLogout = $0
                        }
                    )),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.keep.anisette.headers"),
                    trailing: .toggle(Binding(
                        get: { keepAnisetteHeaders },
                        set: {
                            keepAnisetteHeaders = $0
                            configuration.keepAnisetteHeadersAfterLogout = $0
                        }
                    ))
                )
            }
            .padding(.top, 12)
            AppGroupCard {
                SettingsFieldRow(
                    label: LS("settings.custom.turnoff.name"),
                    text: Binding(
                        get: { turnOffName },
                        set: {
                            turnOffName = $0
                            configuration.turnOffDataShortcutName = $0
                        }
                    )
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.custom.turnon.name"),
                    text: Binding(
                        get: { turnOnName },
                        set: {
                            turnOnName = $0
                            configuration.turnOnDataShortcutName = $0
                        }
                    )
                )
            }
            .padding(.top, 12)
            // 统一续签快捷指令搭建说明：一个动作自动分流
            // Wi-Fi / 蜂窝，搭建步骤与动作标题一致。
            AppSectionTitle(
                LS("settings.custom.shortcut.guide.title"),
                centered: true
            )
            AppFootnote(LS("settings.custom.shortcut.guide"))
            AppFootnote(LS("settings.custom.autosaved"))
            AppFootnote(LS("settings.custom.footnote"))
        }
    }
}

// MARK: - 存储管理 / 数据管理

struct StorageManagementView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.storage.manage")) {
            AppSectionTitle(LS("settings.storage.usage"), centered: true)
            AppGroupCard {
                ForEach(
                    Array(viewModel.storageUsage.enumerated()), id: \.element.id
                ) { index, entry in
                    AppListRow(
                        title: entry.name,
                        style: .keyValue,
                        trailing: .value(settingsByteText(entry.bytes)),
                        showsDivider: index < viewModel.storageUsage.count - 1
                    )
                }
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.storage.clear.cache"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .clearCache
                ) {
                    Task { await viewModel.clearCache() }
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(viewModel: viewModel, actions: [.clearCache])
            AppFootnote(LS("cat.storage.footnote"))
        }
        .task { await viewModel.loadStorageUsage() }
    }
}

struct DataManagementView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    @State private var entryToDelete: GuestStorageEntry?

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.storage.data.manage")) {
            AppSectionTitle(LS("settings.storage.guest.apps"), centered: true)
            if viewModel.guestStorage.isEmpty {
                AppFootnote(LS("settings.storage.guest.empty"))
            } else {
                AppGroupCard {
                    ForEach(
                        Array(viewModel.guestStorage.enumerated()),
                        id: \.element.id
                    ) { index, entry in
                        AppListRow(
                            title: entry.name,
                            subtitle: subtitle(entry),
                            trailing: .none,
                            isDisabled: viewModel.isBusy,
                            showsDivider: index < viewModel.guestStorage.count - 1
                        ) {
                            entryToDelete = entry
                        }
                    }
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel, actions: [.guestDataDelete]
            )
            AppFootnote(LS("cat.storage.footnote"))
        }
        .task { await viewModel.loadStorageUsage() }
        .appConfirmationDialog(
            title: LS("settings.storage.delete.container.confirm.title"),
            isPresented: Binding(
                get: { entryToDelete != nil },
                set: { if !$0 { entryToDelete = nil } }
            ),
            message: LS("settings.storage.delete.container.confirm.message"),
            actions: [
                AppAlertAction(
                    title: LS("settings.storage.delete.container"),
                    role: .destructive
                ) {
                    if let entryToDelete {
                        Task { await viewModel.deleteGuestContainerData(entryToDelete) }
                    }
                    entryToDelete = nil
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    entryToDelete = nil
                },
            ]
        )
    }

    private func subtitle(_ entry: GuestStorageEntry) -> String {
        let bundle = LS("settings.storage.bundle").replacingOccurrences(
            of: "%@", with: settingsByteText(entry.bundleBytes)
        )
        let container = LS("settings.storage.container").replacingOccurrences(
            of: "%@", with: settingsByteText(entry.containerBytes)
        )
        return "\(entry.bundleID) · \(bundle) · \(container)"
    }
}

/// 默认 32 位模拟器选择（客人 bundle 中带 LC32BitTranslationLayer
/// 的应用；无候选时如实空态，只保留自动）。
struct EmulatorSelectionView: View {
    private let configuration: Configuration
    @State private var selected: String
    private let candidates: [String]

    init(configuration: Configuration, paths: RuntimePaths = .standard) {
        self.configuration = configuration
        _selected = State(initialValue: configuration.lcSelected32BitEmulator)
        candidates = GuestAppRecord.scanAll(paths: paths)
            .filter { record in
                let plist = record.bundlePath
                    .appendingPathComponent("Info.plist")
                let info = NSDictionary(contentsOf: plist) as? [String: Any]
                return info?["LC32BitTranslationLayer"] as? Bool == true
            }
            .map(\.relativeBundlePath)
            .sorted()
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.storage.emulator")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.storage.emulator.none"),
                    trailing: .check(selected.isEmpty),
                    showsDivider: !candidates.isEmpty
                ) {
                    selected = ""
                    configuration.lcSelected32BitEmulator = ""
                }
                ForEach(
                    Array(candidates.enumerated()), id: \.offset
                ) { index, candidate in
                    AppListRow(
                        title: candidate,
                        trailing: .check(selected == candidate),
                        showsDivider: index < candidates.count - 1
                    ) {
                        selected = candidate
                        configuration.lcSelected32BitEmulator = candidate
                    }
                }
            }
            AppFootnote(LS("settings.storage.emulator.footnote"))
        }
    }
}

// MARK: - 错误日志 / 存储浏览器

/// 日志级别显示名（P8-023；rawValue 仍用于导出文本）。
func logLevelDisplayName(_ level: LogLevel) -> String {
    switch level {
    case .debug: return LS("settings.tech.log.level.debug")
    case .info: return LS("settings.tech.log.level.info")
    case .notice: return LS("settings.tech.log.level.notice")
    case .warning: return LS("settings.tech.log.level.warning")
    case .error: return LS("settings.tech.log.level.error")
    case .fault: return LS("settings.tech.log.level.fault")
    }
}

struct ErrorLogView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    @State private var logURL: URL?
    /// 清除全部二次确认是否呈现（srv 2026-12-10）。
    @State private var showClearAllConfirmation = false
    /// 当前左划展开删除按钮的日志组 id（同时只展开一组）。
    @State private var revealedLogGroupID: String?

    private var groups: [ErrorLogGroup] {
        viewModel.displayedErrorLogGroups
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.tech.error.log")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.common.refresh"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isBusy,
                    isBusy: viewModel.busyActionID == .errorLogRefresh,
                    showsDivider: true
                ) {
                    Task { await viewModel.loadErrorLog() }
                }
                // 整份导出为默认主入口（全部原始条目不去重
                // 不筛选）；筛选后导出保留页面所见口径。
                AppListRow(
                    title: LS("settings.tech.log.share.full"),
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    logURL = viewModel.exportErrorLogFile(scope: .full)
                }
                AppListRow(
                    title: LS("settings.tech.log.share.filtered"),
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    logURL = viewModel.exportErrorLogFile(scope: .filtered)
                }
                if let logURL {
                    ShareLink(item: logURL) {
                        AppListRow(
                            title: LS("settings.common.share"),
                            style: .link,
                            trailing: .none,
                            showsDivider: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                // 清除全部（srv 2026-12-10）：与当前级别筛选
                // 无关，筛选下未显示的条目一并清除，二次确认
                // 文案明示口径；无日志时禁用。
                AppListRow(
                    title: LS("settings.tech.log.clearAll"),
                    style: .danger,
                    trailing: .none,
                    isDisabled: viewModel.errorLogEntries.isEmpty
                ) {
                    showClearAllConfirmation = true
                }
            }
            SettingsFeedbackRow(
                viewModel: viewModel,
                actions: [
                    .errorLogRefresh, .errorLogExport, .errorLogDelete,
                ]
            )
            AppFootnote(LS("settings.tech.log.share.footnote"))

            // 最低日志级别设置（P8-023）：四档单选，点选即
            // 持久化并就近反馈（P8-013）。
            AppGroupCard {
                AppListRow(
                    title: LS("settings.tech.log.minimum.title"),
                    style: .keyValue,
                    trailing: .value(
                        logLevelDisplayName(viewModel.logMinimumLevel)
                    ),
                    showsDivider: true
                )
                ForEach(
                    Array(
                        SettingsDetailViewModel.logMinimumLevelOptions
                            .enumerated()
                    ),
                    id: \.offset
                ) { index, level in
                    AppListRow(
                        title: logLevelDisplayName(level),
                        trailing: .check(
                            viewModel.logMinimumLevel == level
                        ),
                        showsDivider: index
                            < SettingsDetailViewModel
                                .logMinimumLevelOptions.count - 1
                    ) {
                        viewModel.setLogMinimumLevel(level)
                    }
                }
            }
            .padding(.top, 16)
            SettingsFeedbackRow(
                viewModel: viewModel, actions: [.logMinimumLevel]
            )
            AppFootnote(LS("settings.tech.log.minimum.footnote"))

            // 级别筛选（P8-023）：全部 / 各级别精确匹配，
            // 与下方去重折叠列表联动；整份导出不受筛选
            // 影响，「筛选后」导出才用当前筛选。
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(
                        ErrorLogLevelFilter.allCases, id: \.rawValue
                    ) { filter in
                        filterChip(filter)
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.top, 16)
            if viewModel.errorLogLoaded {
                AppFootnote(String(
                    format: LS("settings.tech.log.summary"),
                    groups.count, viewModel.errorLogEntries.count
                ))
            }
            if viewModel.errorLogLoaded
                && viewModel.errorLogEntries.isEmpty {
                AppFootnote(LS("settings.tech.log.empty"))
            } else if viewModel.errorLogLoaded && groups.isEmpty {
                AppFootnote(LS("settings.tech.log.filter.empty"))
            } else if !groups.isEmpty {
                // 左划删一组（srv 2026-12-10）：本页在
                // ScrollView 内、非 List，swipeActions 不可用，
                // 由 ErrorLogSwipeRow 自绘左划删除（全划直接
                // 删、半划露出删除按钮），口径为该组全部条目。
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groups) { group in
                        ErrorLogSwipeRow(
                            isRevealed: revealedLogGroupID == group.id,
                            onRevealChange: { revealed in
                                revealedLogGroupID = revealed
                                    ? group.id : nil
                            },
                            onDelete: { deleteGroup(group) }
                        ) {
                            logGroupRow(group)
                        }
                    }
                }
                .padding(.top, 12)
            }
            AppFootnote(LS("settings.tech.log.footnote"))
        }
        .task { await viewModel.loadErrorLog() }
        .appConfirmationDialog(
            title: LS("settings.tech.log.clearAll.confirm.title"),
            isPresented: $showClearAllConfirmation,
            message: LS("settings.tech.log.clearAll.confirm.message"),
            actions: [
                AppAlertAction(
                    title: LS("Clear All"), role: .destructive
                ) {
                    clearAllLogs()
                },
                AppAlertAction(
                    title: LS("common.cancel"), role: .cancel
                ),
            ]
        )
    }

    /// 删除一组日志：成功后作废此前生成的导出文件
    /// （文件里含已删条目，不得再经分享入口流出），
    /// 重新导出自然不含已删。
    private func deleteGroup(_ group: ErrorLogGroup) {
        revealedLogGroupID = nil
        withAnimation(.easeInOut(duration: 0.25)) {
            if viewModel.deleteErrorLogGroup(group) {
                discardExportedLogFile()
            }
        }
    }

    /// 清除全部日志（二次确认后）：同上作废旧导出文件。
    private func clearAllLogs() {
        revealedLogGroupID = nil
        withAnimation(.easeInOut(duration: 0.25)) {
            if viewModel.clearAllErrorLogs() {
                discardExportedLogFile()
            }
        }
    }

    private func discardExportedLogFile() {
        if let logURL {
            try? FileManager.default.removeItem(at: logURL)
        }
        logURL = nil
    }

    private func filterChip(_ filter: ErrorLogLevelFilter) -> some View {
        let selected = viewModel.errorLogLevelFilter == filter
        let title = filter.level.map(logLevelDisplayName)
            ?? LS("settings.tech.log.filter.all")
        return Button {
            viewModel.errorLogLevelFilter = filter
        } label: {
            Text(title)
                .font(AppFont.secondary())
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(
                    selected ? Color.white : AppColors.secondaryLabel
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    selected
                        ? AppColors.accent : AppColors.insetBackground
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// 折叠行：最近时间 + 分类 / 级别 + 消息，重复次数
    /// 以「×N」徽标显示（P8-023），不再逐行刷屏。
    private func logGroupRow(_ group: ErrorLogGroup) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(group.latestDate, format: .iso8601)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppColors.tertiaryLabel)
                Text("[\(group.category)]")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppColors.tertiaryLabel)
                if let level = group.level {
                    Text("[\(level.rawValue)]")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(levelColor(level))
                }
                if group.count > 1 {
                    Text("×\(group.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(AppColors.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                Spacer()
            }
            Text(group.message)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppColors.secondaryLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .debug, .info, .notice:
            return AppColors.tertiaryLabel
        case .warning:
            return AppColors.warning
        case .error, .fault:
            return AppColors.danger
        }
    }
}

/// 日志组左划删除行（srv 2026-12-10）：日志页内容在
/// ScrollView 内，List 的 swipeActions 用不了，故自绘——
/// 左划半程露出红色删除按钮点按删除，左划过全划阈值
/// 松手直接删除；展开状态下右划或点按行内容收起。
/// 手势用 simultaneousGesture 并做方向判定：纵向滑动
/// 交还页面滚动，只有横向占优时行才跟随偏移。
/// VoiceOver 经 accessibilityAction 删除，不依赖手势。
private struct ErrorLogSwipeRow<Content: View>: View {
    let isRevealed: Bool
    let onRevealChange: (Bool) -> Void
    let onDelete: () -> Void
    @ViewBuilder var content: () -> Content

    /// 拖动中的横向增量（松手归零，展开量由 isRevealed 定）。
    @State private var dragOffset: CGFloat = 0

    private static var revealWidth: CGFloat { 88 }
    private static var fullSwipeThreshold: CGFloat { 160 }

    private var offset: CGFloat {
        let base = isRevealed ? -Self.revealWidth : 0
        return min(0, max(-220, base + dragOffset))
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < 0 {
                Button(role: .destructive, action: onDelete) {
                    VStack(spacing: 2) {
                        Image(systemName: "trash")
                        Text(LS("home.menu.delete"))
                            .font(AppFont.secondary())
                    }
                    .foregroundStyle(Color.white)
                    .frame(width: max(Self.revealWidth, -offset))
                    .frame(maxHeight: .infinity)
                    .background(AppColors.danger)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
            content()
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppColors.pageBackground)
                .offset(x: offset)
                .onTapGesture {
                    if isRevealed {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            onRevealChange(false)
                        }
                    }
                }
        }
        .clipped()
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .onChanged { value in
                    // 纵向占优交还页面滚动，行不跟随。
                    guard abs(value.translation.width)
                        > abs(value.translation.height)
                    else {
                        dragOffset = 0
                        return
                    }
                    dragOffset = value.translation.width
                }
                .onEnded { value in
                    // 纵向滚动松手不改变展开状态。
                    guard abs(value.translation.width)
                        > abs(value.translation.height)
                    else {
                        dragOffset = 0
                        return
                    }
                    let total = (isRevealed ? -Self.revealWidth : 0)
                        + value.translation.width
                    dragOffset = 0
                    if total < -Self.fullSwipeThreshold {
                        onDelete()
                    } else {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            onRevealChange(
                                total < -Self.revealWidth / 2)
                        }
                    }
                }
        )
        .accessibilityAction(named: Text(LS("home.menu.delete"))) {
            onDelete()
        }
    }
}

struct StorageBrowserView: View {
    let root: URL
    var title: String? = nil
    @State private var entries: [StorageBrowserEntry] = []
    @State private var loaded = false

    var body: some View {
        SettingsSubpageScaffold(title: title ?? LS("cat.tech.storage.browser")) {
            if !loaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if entries.isEmpty {
                AppFootnote(LS("settings.storage.browser.empty"))
            } else {
                AppGroupCard {
                    ForEach(
                        Array(entries.enumerated()), id: \.element.id
                    ) { index, entry in
                        if entry.isDirectory {
                            NavigationLink(
                                destination: StorageBrowserView(
                                    root: entry.url, title: entry.name
                                )
                            ) {
                                AppListRow(
                                    title: entry.name,
                                    trailing: .value(settingsByteText(entry.bytes)),
                                    showsDivider: index < entries.count - 1
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            AppListRow(
                                title: entry.name,
                                trailing: .value(settingsByteText(entry.bytes)),
                                showsDivider: index < entries.count - 1
                            )
                        }
                    }
                }
            }
        }
        .task {
            let root = self.root
            entries = await Task.detached(priority: .utility) {
                SettingsDetailViewModel.listDirectory(at: root)
            }.value
            loaded = true
        }
    }
}

// MARK: - 多实例 / 教程 / 呼吸灯

struct MultipleInstancesView: View {
    private let configuration: Configuration
    @State private var priority: [String]
    @State private var detected: [String: Bool] = [:]
    @State private var statusMessage: String?

    init(configuration: Configuration) {
        self.configuration = configuration
        _priority = State(initialValue: configuration.lcMultiLaunchPriority)
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.multi.multiple")) {
            AppGroupCard {
                ForEach(
                    Array(priority.enumerated()), id: \.offset
                ) { index, scheme in
                    AppListRow(
                        title: scheme,
                        subtitle: index == 0
                            ? LS("settings.multi.multiple.status") : nil,
                        trailing: .value(
                            detected[scheme] == true
                                ? LS("settings.multi.multiple.detected")
                                : LS("settings.multi.multiple.not.detected")
                        ),
                        showsDivider: index < priority.count - 1
                    ) {
                        moveUp(index)
                    }
                }
            }
            SettingsActionStatusRow(message: statusMessage)
            AppFootnote(LS("settings.multi.multiple.priority"))
            AppFootnote(LS("settings.multi.multiple.footnote"))
        }
        .task {
            for scheme in priority {
                if let url = URL(string: "\(scheme)://") {
                    detected[scheme] = UIApplication.shared.canOpenURL(url)
                }
            }
        }
    }

    private func moveUp(_ index: Int) {
        guard index > 0 else {
            statusMessage = LS("settings.multi.multiple.already.top")
            return
        }
        priority.swapAt(index, index - 1)
        configuration.lcMultiLaunchPriority = priority
        statusMessage = LS("settings.multi.multiple.priority.saved")
    }
}

struct MultitaskTutorialView: View {
    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.multi.tutorial")) {
            Text(LS("settings.multi.tutorial.body"))
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        }
    }
}

/// 呼吸灯颜色预设（rawValue 与 MultitaskDockView
/// LCBreathingLightColor 一致；色点为近似展示色）。
struct BreathingLightColorView: View {
    private let configuration: Configuration
    @State private var selected: String

    static let presets: [(raw: String, color: Color)] = [
        ("standard", Color(.systemGray)),
        ("red", .red),
        ("orange", .orange),
        ("matcha", Color(red: 0.663, green: 0.741, blue: 0.478)),
        ("lime", Color(red: 0.659, green: 0.851, blue: 0.118)),
        ("green", .green),
        ("cyan", Color(red: 0.196, green: 0.678, blue: 0.902)),
        ("blue", .blue),
        ("indigo", .indigo),
        ("purple", .purple),
        ("lavender", Color(red: 0.718, green: 0.651, blue: 0.949)),
        ("pink", Color(red: 1.0, green: 0.412, blue: 0.706)),
        ("lightPink", Color(red: 1.0, green: 0.561, blue: 0.671)),
        ("brown", Color(red: 0.651, green: 0.557, blue: 0.353)),
        ("gold", Color(red: 0.890, green: 0.702, blue: 0.255)),
    ]

    init(configuration: Configuration) {
        self.configuration = configuration
        _selected = State(initialValue: configuration.lcBreathingLightColor)
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("settings.multi.breathing.title")) {
            AppGroupCard {
                ForEach(
                    Array(Self.presets.enumerated()), id: \.offset
                ) { index, preset in
                    AppListRow(
                        title: preset.raw,
                        trailing: .check(selected == preset.raw),
                        icon: ("circle.fill", preset.color),
                        showsDivider: index < Self.presets.count - 1
                    ) {
                        selected = preset.raw
                        configuration.lcBreathingLightColor = preset.raw
                    }
                }
            }
        }
    }
}

// MARK: - 免 JIT 诊断

struct JITLessDiagnoseView: View {
    let certificateService: (any CertificateService)?
    private let configuration: Configuration
    @State private var certCount: Int?
    @State private var activeExpiry: Date?
    // P8-022 客人签名自检：只展示团队 ID / application-identifier
    // 等可截图定位的标识，不展示证书字节 / 密码等敏感值。
    @State private var hasActiveCertificate: Bool?
    @State private var activeTeamId: String?
    @State private var hostProfileLoaded = false
    @State private var hostProfilePresent = false
    @State private var hostTeamId: String?
    @State private var hostApplicationIdentifier: String?
    @State private var isRefreshing = false
    @State private var lastRefreshedAt: Date?
    // 最近一次客人签名后落盘的结构自检（适配器签名完成时写入）。
    @State private var signatureStructure: [String: Any]?

    init(
        certificateService: (any CertificateService)?,
        configuration: Configuration
    ) {
        self.certificateService = certificateService
        self.configuration = configuration
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.cert.jitless.diagnose")) {
            AppGroupCard {
                AppListRow(
                    title: LS("settings.jitless.bundle"),
                    style: .keyValue,
                    trailing: .value(Bundle.main.bundleIdentifier ?? "—"),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.team"),
                    style: .keyValue,
                    // 活动证书本体 OU 的真实值，不显示已存团队 ID。
                    trailing: .value(activeTeamText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.certs"),
                    style: .keyValue,
                    trailing: .value(certCount.map(String.init) ?? "—"),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.active.cert"),
                    style: .keyValue,
                    trailing: .value(activeCertText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.appgroup"),
                    style: .keyValue,
                    trailing: .value(
                        configuration.isAppGroupSuiteAvailable
                            ? LS("settings.jitless.available")
                            : LS("settings.jitless.unavailable")
                    ),
                    showsDivider: true
                )
                // 宿主实际签名 entitlements 的 application-groups
                // 列表（只读判别行）：缺失时明确显示「无」，与
                // 上行容器可用性分开看——容器可用不等于签名带
                // group。来源与启动日志同一诊断串。
                AppListRow(
                    title: LS("settings.jitless.appgroup.entitled"),
                    style: .keyValue,
                    trailing: .value(
                        AppGroupEntitlementDiagnostic.displayText(
                            fromDiagnostic: Configuration.appGroupDiagnostic,
                            noneText: LS(
                                "settings.jitless.appgroup.entitled.none"
                            )
                        )
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.password.item"),
                    style: .keyValue,
                    trailing: .value(
                        LCSharedUtils.certificatePasswordItemReadable()
                            ? LS("settings.jitless.available")
                            : LS("settings.jitless.unavailable")
                    )
                )
            }
            AppFootnote(LS("settings.jitless.footnote"))

            AppSectionTitle(LS("settings.jitless.guest.check.title"), centered: true)
            AppGroupCard {
                AppListRow(
                    title: LS("settings.jitless.guest.active.team"),
                    style: .keyValue,
                    trailing: .value(activeTeamText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.host.team"),
                    style: .keyValue,
                    trailing: .value(hostTeamText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.host.appid"),
                    style: .keyValue,
                    trailing: .value(hostApplicationIdentifierText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.team.match"),
                    style: .keyValue,
                    trailing: .value(teamMatchText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.last.verify"),
                    style: .keyValue,
                    trailing: .value(lastVerifyText)
                )
            }
            AppSectionTitle(LS("settings.jitless.guest.structure.title"), centered: true)
            AppGroupCard {
                AppListRow(
                    title: LS("settings.jitless.guest.structure.identifier"),
                    style: .keyValue,
                    trailing: .value(structureText("identifier")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.team"),
                    style: .keyValue,
                    trailing: .value(structureText("team")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.entitlements.appid"),
                    style: .keyValue,
                    trailing: .value(entitlementsApplicationIdentifierText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.flags"),
                    style: .keyValue,
                    trailing: .value(structureText("flags")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.execseg.flags"),
                    style: .keyValue,
                    trailing: .value(structureText("execSegFlags")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.special.slots"),
                    style: .keyValue,
                    trailing: .value(structureText("specialSlots")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.superblob.types"),
                    style: .keyValue,
                    trailing: .value(structureText("superBlobTypes")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.cms"),
                    style: .keyValue,
                    trailing: .value(cmsText),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.cd.version"),
                    style: .keyValue,
                    trailing: .value(structureText("codeDirectoryVersion")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.hash.type"),
                    style: .keyValue,
                    trailing: .value(structureNumberText("hashType")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.page.size"),
                    style: .keyValue,
                    trailing: .value(structureNumberText("pageSizeShift")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.cert.cn"),
                    style: .keyValue,
                    trailing: .value(structureText("certificateCommonName")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.issuer"),
                    style: .keyValue,
                    trailing: .value(structureText("issuerCommonName")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.cms.chain"),
                    style: .keyValue,
                    trailing: .value(structureText("cmsChain")),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.jitless.guest.structure.requirements"),
                    style: .keyValue,
                    trailing: .value(structureText("requirementsText"))
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.common.refresh"),
                    style: .link,
                    trailing: .none,
                    isDisabled: isRefreshing,
                    isBusy: isRefreshing
                ) {
                    Task { await refresh() }
                }
            }
            .padding(.top, 12)
            SettingsActionStatusRow(
                isBusy: isRefreshing,
                message: refreshedText
            )
            AppFootnote(LS("settings.jitless.guest.footnote"))
        }
        .task {
            await load()
        }
    }

    private var activeCertText: String {
        guard let activeExpiry else {
            return certCount == nil ? "—" : LS("settings.common.not.configured")
        }
        if activeExpiry <= Date() { return LS("settings.common.expired") }
        return LS("settings.profiles.expiry").replacingOccurrences(
            of: "%@",
            with: activeExpiry.formatted(date: .abbreviated, time: .omitted)
        )
    }

    // MARK: - 客人签名自检取值

    private var lastVerifyText: String {
        guard let record = UserDefaults.standard.dictionary(
            forKey: "LiveStoreLastGuestSignatureCheck"
        ) else {
            return LS("settings.jitless.guest.last.verify.none")
        }
        let valid = (record["valid"] as? NSNumber)?.boolValue ?? false
        let bundleID = record["bundleID"] as? String ?? ""
        let reason = record["reason"] as? String ?? ""
        if valid {
            return String(format: LS("settings.jitless.guest.last.verify.ok"), bundleID)
        }
        return String(format: LS("settings.jitless.guest.last.verify.failed"), bundleID, reason)
    }

    private var activeTeamText: String {
        guard let hasActiveCertificate else { return "—" }
        guard hasActiveCertificate else {
            return LS("settings.common.not.configured")
        }
        return activeTeamId ?? LS("settings.common.unknown")
    }

    private var hostTeamText: String {
        guard hostProfileLoaded else { return "—" }
        guard hostProfilePresent else {
            return LS("settings.jitless.guest.host.profile.missing")
        }
        return hostTeamId ?? LS("settings.common.unknown")
    }

    private var hostApplicationIdentifierText: String {
        guard hostProfileLoaded else { return "—" }
        guard hostProfilePresent else {
            return LS("settings.jitless.guest.host.profile.missing")
        }
        return hostApplicationIdentifier ?? LS("settings.common.unknown")
    }

    /// 活动证书团队与宿主描述文件团队是否一致；任一未知时
    /// 如实显示未知，不把缺数据判成不一致。
    private var teamMatchText: String {
        guard let activeTeamId, let hostTeamId else {
            return LS("settings.common.unknown")
        }
        return activeTeamId == hostTeamId
            ? LS("settings.jitless.guest.team.match.yes")
            : LS("settings.jitless.guest.team.match.no")
    }

    private var refreshedText: String? {
        guard let lastRefreshedAt else { return nil }
        // 文案是位置占位符 %1$@，必须走 String(format:)；
        // replacingOccurrences(of: "%@") 匹配不到它（P8-022）。
        return String(
            format: LS("settings.jitless.guest.refreshed"),
            lastRefreshedAt.formatted(date: .omitted, time: .standard)
        )
    }

    // MARK: - 签名结构自检取值

    private func structureText(_ key: String) -> String {
        guard let signatureStructure else {
            return LS("settings.jitless.guest.last.verify.none")
        }
        let value = signatureStructure[key] as? String ?? ""
        return value.isEmpty ? LS("settings.common.unknown") : value
    }

    /// 数值型结构字段（hashType / pageSizeShift 以 Int 存）。
    private func structureNumberText(_ key: String) -> String {
        guard let signatureStructure else {
            return LS("settings.jitless.guest.last.verify.none")
        }
        guard let value = (signatureStructure[key] as? NSNumber)?.intValue
        else {
            return LS("settings.common.unknown")
        }
        return String(value)
    }

    /// 裸签无 entitlements 时如实显示「无」，不留空让人猜。
    private var entitlementsApplicationIdentifierText: String {
        guard let signatureStructure else {
            return LS("settings.jitless.guest.last.verify.none")
        }
        let value = signatureStructure["entitlementsApplicationIdentifier"]
            as? String ?? ""
        return value.isEmpty
            ? LS("settings.jitless.guest.structure.none") : value
    }

    private var cmsText: String {
        guard let signatureStructure else {
            return LS("settings.jitless.guest.last.verify.none")
        }
        let present = (signatureStructure["hasCMS"] as? NSNumber)?.boolValue ?? false
        return present
            ? LS("settings.jitless.available")
            : LS("settings.jitless.guest.structure.none")
    }

    // MARK: - 数据加载

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        await load()
        isRefreshing = false
        lastRefreshedAt = Date()
    }

    private func load() async {
        loadHostProfile()
        signatureStructure = UserDefaults.standard.dictionary(
            forKey: "LiveStoreLastGuestSignatureStructure"
        )
        guard let certificateService else { return }
        let certificates = (try? await certificateService.listCertificates()) ?? []
        certCount = certificates.count
        let active = certificates.first(where: \.isActive)
        activeExpiry = active?.expiryDate
        hasActiveCertificate = active != nil
        // CertificateRecord.teamIdentifier 由服务层回填证书本体
        // subject OU 的真实值（P8-022），与宿主描述文件团队的
        // 对比以此为准，不再用已存团队 ID。
        let teamId = active?.teamIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        activeTeamId = (teamId?.isEmpty == false) ? teamId : nil
    }

    /// 宿主描述文件与客人签名实际使用的同一份：
    /// 主 bundle 内 `embedded.mobileprovision`（签名层
    /// `resolveHostProvisioningProfile` 现读同一位置）。
    /// 只取 TeamIdentifier 与 Entitlements 的
    /// application-identifier 两个标识展示。
    private func loadHostProfile() {
        hostProfileLoaded = true
        hostTeamId = nil
        hostApplicationIdentifier = nil
        guard let url = Bundle.main.url(
            forResource: "embedded", withExtension: "mobileprovision"
        ), let data = try? Data(contentsOf: url) else {
            hostProfilePresent = false
            return
        }
        hostProfilePresent = true
        guard let plistData = ProvisioningProfileInfo.extractPlistData(
            from: data
        ),
            let object = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil
            ),
            let dict = object as? [String: Any]
        else {
            return
        }
        let entitlements = dict["Entitlements"] as? [String: Any]
        hostApplicationIdentifier =
            entitlements?["application-identifier"] as? String
        if let teams = dict["TeamIdentifier"] as? [String],
           let team = teams.first, !team.isEmpty {
            hostTeamId = team
        } else if let appId = hostApplicationIdentifier,
                  let prefix = appId.split(separator: ".").first,
                  !prefix.isEmpty {
            // 描述文件缺 TeamIdentifier 时退回
            // application-identifier 的团队前缀段。
            hostTeamId = String(prefix)
        }
    }
}

// MARK: - 诊断（开发者选项 / 实验性功能）

struct DeveloperOptionsView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel
    private let configuration: Configuration
    @State private var debugMode: Bool
    @State private var logURL: URL?

    init(viewModel: SettingsDetailViewModel, configuration: Configuration) {
        self.viewModel = viewModel
        self.configuration = configuration
        _debugMode = State(initialValue: configuration.isDebugModeEnabled)
    }

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.diag.dev.options")) {
            AppFootnote(LS("settings.diag.dev.options.body"))
            AppGroupCard {
                AppListRow(
                    title: LS("settings.diag.debug.mode"),
                    trailing: .toggle(Binding(
                        get: { debugMode },
                        set: {
                            debugMode = $0
                            configuration.isDebugModeEnabled = $0
                        }
                    )),
                    showsDivider: true
                )
                NavigationLink(destination: ErrorLogView(viewModel: viewModel)) {
                    AppListRow(title: LS("cat.tech.error.log"), showsDivider: true)
                }
                .buttonStyle(.plain)
                NavigationLink(
                    destination: StorageBrowserView(root: viewModel.storageBrowserRoot)
                ) {
                    AppListRow(title: LS("cat.tech.storage.browser"))
                }
                .buttonStyle(.plain)
            }
            AppFootnote(LS("settings.diag.debug.footnote"))
        }
    }
}

struct ExperimentalFeaturesView: View {
    @ObservedObject var viewModel: SettingsDetailViewModel

    var body: some View {
        SettingsSubpageScaffold(title: LS("cat.diag.experimental")) {
            AppFootnote(LS("settings.diag.experimental.body"))
            AppGroupCard {
                NavigationLink(destination: StorageManagementView(viewModel: viewModel)) {
                    AppListRow(
                        title: LS("settings.diag.experimental.cache"),
                        showsDivider: true
                    )
                }
                .buttonStyle(.plain)
                NavigationLink(destination: MDNSDiscoveryView(viewModel: viewModel)) {
                    AppListRow(title: LS("settings.diag.experimental.mdns"))
                }
                .buttonStyle(.plain)
            }
            AppFootnote(LS("settings.diag.experimental.footnote"))
        }
    }
}

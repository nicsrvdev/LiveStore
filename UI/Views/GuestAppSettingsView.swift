import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - GuestAppSettingsView（客人应用设置页）
//
// 对齐原版 LC App Settings 全部功能：数据区（包文件名 /
// 备注 / 模块文件夹 / 转换共享私有）、容器区（列表进子页 /
// 新建 / 外部 / 未使用）、辅助进程、带 JIT 启动 + JIT 脚本、
// 32 位模拟器、锁定 / 隐藏、多任务三态、语言选择、修复项、
// 旋转锁定、隐藏宿主 dyld、不注入 / 不加载 TweakLoader、
// 兼容模式、伪造 SDK、旧修复文件导入、状态栏修复、强制
// 重新签名、统计。容器子页含改名 / 文件夹名 / 独立
// AppGroup / 客人偏好 Settings.bundle / 设默认 / 伪造
// IDFV / 打开数据文件夹 / 解绑 / 删数据 / 清钥匙串 /
// 删容器。后端可达性与诚实禁用口径见
// GuestAppSettingsViewModel 文件头。
//
// 契约：自带 NavigationStack，标题为应用名；子页在自带
// 栈内 push，边缘右划返回可用；保存 / 操作均有就近反馈，
// 错误弹窗并入日志。新字符串用 String(localized:) 英文键。

public struct GuestAppSettingsView: View {
    @StateObject private var viewModel: GuestAppSettingsViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showNewContainer = false
    @State private var newContainerName = ""
    @State private var choosingExternalStorage = false
    @State private var choosingJITScript = false
    @State private var showUnusedContainers = false
    @State private var confirmForceResignUnsigned = false

    public init(
        app: GuestAppRecord,
        containerService: (any ContainerService)?,
        runtimeService: (any RuntimeService)?,
        database: DatabaseStack? = nil
    ) {
        _viewModel = StateObject(wrappedValue: GuestAppSettingsViewModel(
            app: app,
            containerService: containerService,
            runtimeService: runtimeService,
            database: database
        ))
    }

    public var body: some View {
        NavigationStack {
            Form {
                feedbackSection
                dataSection
                containersSection
                launchSection
                lockSection
                multitaskSection
                languageSection
                fixesSection
                orientationSection
                tweakLoaderSection
                classicSection
                spoofSDKSection
                legacyFixSection
                statusBarSection
                forceResignSection
                statisticsSection
            }
            .navigationTitle(viewModel.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
            .interactivePopGestureInstalled()
            .onAppear { viewModel.reloadContainers() }
            .alert(
                String(localized: "New Container"),
                isPresented: $showNewContainer
            ) {
                TextField(
                    String(localized: "Container Name"),
                    text: $newContainerName
                )
                Button(String(localized: "Create")) {
                    viewModel.createContainer(name: newContainerName)
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }
            .confirmationDialog(
                String(localized: "Add External Storage"),
                isPresented: Binding(
                    get: { viewModel.pendingExternalURL != nil },
                    set: { if !$0 { viewModel.pendingExternalURL = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(String(localized: "Continue")) {
                    viewModel.confirmPendingExternal()
                }
                Button(String(localized: "Cancel"), role: .cancel) {
                    viewModel.pendingExternalURL = nil
                }
            } message: {
                Text(String(
                    localized: "This folder is not on local internal storage. Using it as a container may be slow or unavailable when the storage is disconnected."
                ))
            }
            .confirmationDialog(
                String(localized: "Force Re-sign"),
                isPresented: $confirmForceResignUnsigned,
                titleVisibility: .visible
            ) {
                Button(String(localized: "OK")) {
                    viewModel.setDontSign(false)
                    Task { await viewModel.forceResign() }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: {
                Text(String(
                    localized: "\"Don't Sign\" is on for this app. Force re-signing will turn it off and sign the app now."
                ))
            }
            .fileImporter(
                isPresented: $choosingExternalStorage,
                allowedContentTypes: [.folder]
            ) { result in
                handleFileImport(result) { url in
                    viewModel.handleExternalSelection(url)
                }
            }
            .fileImporter(
                isPresented: $choosingJITScript,
                allowedContentTypes: [.javaScript]
            ) { result in
                handleFileImport(result) { url in
                    viewModel.importJITScript(from: url)
                }
            }
            .sheet(isPresented: $showUnusedContainers) {
                GuestUnusedContainersView(viewModel: viewModel)
            }
            .appAlert(
                title: String(localized: "Error"),
                isPresented: Binding(
                    get: { viewModel.actionError != nil },
                    set: { if !$0 { viewModel.actionError = nil } }
                ),
                message: viewModel.actionError,
                actions: [AppAlertAction(title: String(localized: "OK"))]
            )
        }
    }

    private func handleFileImport(
        _ result: Result<URL, Error>, action: (URL) -> Void
    ) {
        switch result {
        case .success(let url):
            action(url)
        case .failure(let error):
            // 用户取消选择不算失败；其余错误入日志并弹窗。
            if (error as? CocoaError)?.code == .userCancelled { return }
            UnifiedLogger.shared.error(
                error, context: "guest settings file pick failed", category: .runtime
            )
            viewModel.actionError = error.localizedDescription
        }
    }

    // MARK: - 反馈

    @ViewBuilder
    private var feedbackSection: some View {
        if let feedback = viewModel.feedback {
            Section {
                Label(feedback, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(AppColors.success)
            }
        }
        if let warning = viewModel.loadWarning {
            Section {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppColors.warning)
            }
        }
    }

    // MARK: - 数据区

    private var dataSection: some View {
        Section {
            LabeledContent(String(localized: "Bundle File Name")) {
                Text(viewModel.app.relativeBundlePath)
                    .textSelection(.enabled)
            }
            LabeledContent(String(localized: "Bundle ID")) {
                Text(viewModel.app.id)
                    .textSelection(.enabled)
            }
            HStack {
                Text(String(localized: "Remark"))
                Spacer()
                TextField(
                    String(localized: "Remark"),
                    text: $viewModel.remark
                )
                .multilineTextAlignment(.trailing)
                .onSubmit { viewModel.saveRemark() }
            }
            if viewModel.remark != viewModel.savedRemark {
                Button(String(localized: "Save Remark")) {
                    viewModel.saveRemark()
                }
            }
            Picker(
                String(localized: "Tweak Folder"),
                selection: Binding(
                    get: { viewModel.tweakFolder },
                    set: { viewModel.setTweakFolder($0) }
                )
            ) {
                Text(String(localized: "None"))
                    .tag(Optional<String>(nil))
                ForEach(tweakFolderOptions, id: \.self) { folder in
                    Text(folder).tag(Optional(folder))
                }
            }
            // 转换共享 / 私有：无后端移动 API，诚实禁用。
            Button(
                viewModel.isShared
                    ? String(localized: "Convert to Private App")
                    : String(localized: "Convert to Shared App")
            ) {}
            .disabled(true)
        } header: {
            Text(String(localized: "Data"))
        } footer: {
            Text(String(
                localized: "Converting between shared and private storage is not available yet: there is no backend move operation, so this action is disabled instead of moving files unsafely."
            ))
        }
    }

    /// 模块文件夹选项：现存文件夹 + 当前值（文件夹已被
    /// 删除时仍显示当前值，不静默改掉）。
    private var tweakFolderOptions: [String] {
        var options = viewModel.tweakFolderNames
        if let current = viewModel.tweakFolder,
           !options.contains(current) {
            options.append(current)
        }
        return options
    }

    // MARK: - 容器区

    private var containersSection: some View {
        Section {
            if viewModel.containers.isEmpty {
                Text(String(localized: "No containers yet."))
                    .foregroundStyle(AppColors.secondaryLabel)
            }
            ForEach(viewModel.containers, id: \.folderName) { container in
                NavigationLink {
                    GuestContainerSettingsView(
                        viewModel: viewModel,
                        folderName: container.folderName
                    )
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(container.name)
                            Text(containerSubtitle(container))
                                .font(AppFont.small())
                                .foregroundStyle(AppColors.secondaryLabel)
                        }
                        Spacer()
                        if viewModel.isDefault(container) {
                            Text(String(localized: "Default"))
                                .font(AppFont.small())
                                .foregroundStyle(AppColors.accent)
                        }
                    }
                }
            }
            Button(String(localized: "New Container")) {
                newContainerName = viewModel.displayName
                showNewContainer = true
            }
            .disabled(!viewModel.canAddContainer)
            Button(String(localized: "Select External Storage")) {
                choosingExternalStorage = true
            }
            .disabled(!viewModel.canAddContainer)
            if !viewModel.isShared {
                Button(String(localized: "Select Unused Containers")) {
                    viewModel.loadUnusedContainers()
                    showUnusedContainers = true
                }
                .disabled(!viewModel.canAddContainer)
            }
        } header: {
            Text(String(localized: "Containers"))
        } footer: {
            if !viewModel.canAddContainer {
                Text(String(localized: "Too many containers."))
            }
        }
    }

    private func containerSubtitle(
        _ container: GuestContainerRecord
    ) -> String {
        if viewModel.unresolvedFolders.contains(container.folderName) {
            return String(localized: "External storage unavailable")
        }
        if container.bookmarkData != nil {
            return String(localized: "External")
        }
        return container.isShared
            ? String(localized: "Shared")
            : String(localized: "Private")
    }

    // MARK: - 启动区（辅助进程 / JIT / 32 位模拟器）

    private var launchSection: some View {
        Section {
            Toggle(
                String(localized: "Helper Processes Support"),
                isOn: Binding(
                    get: { viewModel.helperProcessesSupport },
                    set: { viewModel.setHelperProcessesSupport($0) }
                )
            )
            .disabled(viewModel.is32bit)
            Toggle(
                String(localized: "Launch with JIT"),
                isOn: Binding(
                    get: { viewModel.isJITNeeded },
                    set: { viewModel.setJITNeeded($0) }
                )
            )
            .disabled(viewModel.is32bit)
            if viewModel.isJITNeeded, !viewModel.is32bit {
                HStack {
                    Text(String(localized: "JIT Launch Script"))
                    Spacer()
                    Text(viewModel.jitScriptLoaded
                        ? String(localized: "Script Loaded")
                        : String(localized: "No File Selected"))
                        .foregroundStyle(AppColors.secondaryLabel)
                    if viewModel.jitScriptLoaded {
                        Button {
                            viewModel.clearJITScript()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(AppColors.secondaryLabel)
                        }
                        .buttonStyle(.borderless)
                    }
                    Button(String(localized: "Select")) {
                        choosingJITScript = true
                    }
                    .buttonStyle(.borderless)
                }
            }
            if viewModel.is32bit {
                Picker(
                    String(localized: "32-Bit Emulator"),
                    selection: Binding(
                        get: { viewModel.selected32BitEmulator },
                        set: { viewModel.setSelected32BitEmulator($0) }
                    )
                ) {
                    Text(String(localized: "Default")).tag("")
                    ForEach(
                        viewModel.emulatorCandidates, id: \.bundlePath
                    ) { candidate in
                        Text(candidate.name).tag(candidate.bundlePath)
                    }
                }
            }
        } footer: {
            Text(String(
                localized: "Launch with JIT enables JIT for this app before it starts. The JIT launch script is a JavaScript file run after JIT is enabled."
            ))
        }
    }

    // MARK: - 锁定 / 隐藏

    private var lockSection: some View {
        Section {
            Toggle(
                String(localized: "Lock App"),
                isOn: Binding(
                    get: { viewModel.isLocked },
                    set: { value in
                        Task { await viewModel.setLocked(value) }
                    }
                )
            )
            Toggle(
                String(localized: "Hide App"),
                isOn: Binding(
                    get: { viewModel.isHidden },
                    set: { viewModel.setHidden($0) }
                )
            )
        } footer: {
            Text(String(
                localized: "Locked apps require authentication to launch. Hidden apps do not appear in the app list until hidden apps are revealed."
            ))
        }
    }

    // MARK: - 多任务三态

    private var multitaskSection: some View {
        Section {
            Picker(
                String(localized: "Multitask"),
                selection: Binding(
                    get: { viewModel.multitask },
                    set: { viewModel.setMultitask($0) }
                )
            ) {
                Text(String(localized: "Default"))
                    .tag(AppMultitaskPreference.default)
                Text(String(localized: "No"))
                    .tag(AppMultitaskPreference.no)
                Text(String(localized: "Yes"))
                    .tag(AppMultitaskPreference.yes)
            }
        }
    }

    // MARK: - 语言选择

    private var languageSection: some View {
        Section {
            NavigationLink {
                Form {
                    Picker(
                        String(localized: "Language"),
                        selection: Binding(
                            get: { viewModel.selectedLanguage },
                            set: { viewModel.setSelectedLanguage($0) }
                        )
                    ) {
                        Text(String(localized: "Auto")).tag("")
                        ForEach(
                            viewModel.supportedLanguages, id: \.self
                        ) { language in
                            VStack(alignment: .leading) {
                                Text(Locale(identifier: language)
                                    .localizedString(
                                        forIdentifier: language
                                    ) ?? language)
                                Text("\(Locale.current.localizedString(forIdentifier: language) ?? "") - \(language)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(language)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .navigationTitle(String(localized: "Language"))
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    Text(String(localized: "Language"))
                    Spacer()
                    Text(viewModel.selectedLanguage.isEmpty
                        ? String(localized: "Auto")
                        : Locale.current.localizedString(
                            forIdentifier: viewModel.selectedLanguage
                        ) ?? viewModel.selectedLanguage)
                        .foregroundStyle(AppColors.secondaryLabel)
                }
            }
        }
    }

    // MARK: - 修复项

    private var fixesSection: some View {
        Section {
            Toggle(
                String(localized: "Fix File Import (New)"),
                isOn: Binding(
                    get: { viewModel.fixFilePickerNew },
                    set: { viewModel.setFixFilePickerNew($0) }
                )
            )
            Toggle(
                String(localized: "Fix Local Notifications"),
                isOn: Binding(
                    get: { viewModel.fixLocalNotification },
                    set: { viewModel.setFixLocalNotification($0) }
                )
            )
            Toggle(
                String(localized: "Fix Background Task Identifiers"),
                isOn: Binding(
                    get: { viewModel.fixBackgroundTaskIdentifiers },
                    set: { viewModel.setFixBackgroundTaskIdentifiers($0) }
                )
            )
            Toggle(
                String(localized: "Use Host Bundle ID"),
                isOn: Binding(
                    get: { viewModel.doUseLCBundleId },
                    set: { viewModel.setDoUseLCBundleId($0) }
                )
            )
        } header: {
            Text(String(localized: "Fixes"))
        } footer: {
            Text(String(
                localized: "Use Host Bundle ID makes the guest app report the host app's bundle identifier instead of its own."
            ))
        }
    }

    // MARK: - 旋转锁定（仅 iPhone，原版同款）

    @ViewBuilder
    private var orientationSection: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            Section {
                Picker(
                    String(localized: "Orientation Lock"),
                    selection: Binding(
                        get: { viewModel.orientationLock },
                        set: { viewModel.setOrientationLock($0) }
                    )
                ) {
                    Text(String(localized: "Disabled")).tag(0)
                    Text(String(localized: "Landscape")).tag(1)
                    Text(String(localized: "Portrait")).tag(2)
                }
            }
        }
    }

    // MARK: - 隐藏宿主 / TweakLoader

    private var tweakLoaderSection: some View {
        Section {
            Toggle(
                String(localized: "Hide LiveStore from dyld"),
                isOn: Binding(
                    get: { viewModel.hideLiveStore },
                    set: { viewModel.setHideLiveStore($0) }
                )
            )
            Toggle(
                String(localized: "Don't Inject TweakLoader"),
                isOn: Binding(
                    get: { viewModel.dontInjectTweakLoader },
                    set: { viewModel.setDontInjectTweakLoader($0) }
                )
            )
            .disabled(viewModel.tweakLoaderInjectFailed)
            if viewModel.dontInjectTweakLoader {
                Toggle(
                    String(localized: "Don't Load TweakLoader"),
                    isOn: Binding(
                        get: { viewModel.dontLoadTweakLoader },
                        set: { viewModel.setDontLoadTweakLoader($0) }
                    )
                )
            }
        } footer: {
            Text(viewModel.tweakLoaderInjectFailed
                ? String(
                    localized: "TweakLoader could not be injected into this app, so injection is already off."
                )
                : String(
                    localized: "Hide LiveStore from dyld hides the host app's libraries from the guest app."
                ))
        }
    }

    // MARK: - 兼容模式 / 伪造 SDK / 旧修复 / 状态栏

    private var classicSection: some View {
        Section {
            Toggle(
                String(localized: "Compatibility Mode"),
                isOn: Binding(
                    get: { viewModel.classicMode },
                    set: { viewModel.setClassicMode($0) }
                )
            )
        } footer: {
            Text(String(
                localized: "Compatibility Mode launches the app in classic single-task mode instead of multitask mode."
            ))
        }
    }

    private var spoofSDKSection: some View {
        Section {
            Toggle(
                String(localized: "Spoof SDK Version"),
                isOn: Binding(
                    get: { viewModel.spoofSDKVersion },
                    set: { viewModel.setSpoofSDKVersion($0) }
                )
            )
        } footer: {
            Text(String(
                localized: "Spoofs the SDK version the app was built with, which can fix compatibility issues in older apps."
            ))
        }
    }

    private var legacyFixSection: some View {
        Section {
            Toggle(
                String(localized: "Fix File Import (Legacy)"),
                isOn: Binding(
                    get: { viewModel.doSymlinkInbox },
                    set: { viewModel.setDoSymlinkInbox($0) }
                )
            )
        } footer: {
            Text(String(
                localized: "Symlinks the app's Inbox folder so legacy file import keeps working."
            ))
        }
    }

    private var statusBarSection: some View {
        Section {
            Toggle(
                String(localized: "Status Bar Fix"),
                isOn: Binding(
                    get: { viewModel.statusBarFix },
                    set: { viewModel.setStatusBarFix($0) }
                )
            )
        }
    }

    // MARK: - 强制重新签名

    private var forceResignSection: some View {
        Section {
            Button {
                if viewModel.dontSign {
                    confirmForceResignUnsigned = true
                } else {
                    Task { await viewModel.forceResign() }
                }
            } label: {
                if viewModel.isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(String(localized: "Force Re-sign"))
                    }
                } else {
                    Text(String(localized: "Force Re-sign"))
                }
            }
            .disabled(viewModel.isWorking)
        } footer: {
            Text(String(
                localized: "Re-signs the guest app with the current certificate, even if its signature still looks valid."
            ))
        }
    }

    // MARK: - 统计

    private var statisticsSection: some View {
        Section {
            LabeledContent(String(localized: "Last Launched")) {
                Text(formatDate(viewModel.lastLaunched))
            }
            LabeledContent(String(localized: "Installation Date")) {
                Text(formatDate(viewModel.installationDate))
            }
        } header: {
            Text(String(localized: "Statistics"))
        }
    }

    private func formatDate(_ date: Date?) -> String {
        guard let date else { return String(localized: "Unknown") }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }
}

// MARK: - 容器子页

/// 容器详情：改名 / 文件夹名 / 独立 AppGroup / 客人偏好 /
/// 设默认 / 伪造 IDFV / 打开数据文件夹 / 解绑 / 删数据 /
/// 清钥匙串 / 删容器。状态以 viewModel.containers 现值为
/// 准（每次写入后 reload），本地输入框单独持有。
struct GuestContainerSettingsView: View {
    @ObservedObject var viewModel: GuestAppSettingsViewModel
    let folderName: String
    @Environment(\.dismiss) private var dismiss

    @State private var typingName = ""
    @State private var typingIDFV = ""
    @State private var confirmAction: ContainerConfirmAction?

    private enum ContainerConfirmAction: String, Identifiable {
        case unbind, deleteData, clearKeychain, deleteContainer
        var id: String { rawValue }
    }

    private var container: GuestContainerRecord? {
        viewModel.container(folderName: folderName)
    }

    var body: some View {
        Form {
            if let feedback = viewModel.feedback {
                Section {
                    Label(feedback, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(AppColors.success)
                }
            }
            if let container {
                if viewModel.unresolvedFolders.contains(folderName) {
                    unavailableSection(container)
                } else {
                    mainSections(container)
                }
            } else {
                Section {
                    Text(String(localized: "This container is no longer bound to this app."))
                        .foregroundStyle(AppColors.secondaryLabel)
                }
            }
        }
        .navigationTitle(container?.name ?? folderName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.reloadContainers()
            if let container {
                typingName = container.name
                typingIDFV = container.spoofedIdentifier ?? ""
            }
        }
        .confirmationDialog(
            confirmTitle,
            isPresented: Binding(
                get: { confirmAction != nil },
                set: { if !$0 { confirmAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let confirmAction, let container {
                Button(confirmButtonTitle(confirmAction), role: .destructive) {
                    perform(confirmAction, container: container)
                    self.confirmAction = nil
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                confirmAction = nil
            }
        } message: {
            Text(confirmMessage)
        }
        .appAlert(
            title: String(localized: "Error"),
            isPresented: Binding(
                get: { viewModel.actionError != nil },
                set: { if !$0 { viewModel.actionError = nil } }
            ),
            message: viewModel.actionError,
            actions: [AppAlertAction(title: String(localized: "OK"))]
        )
    }

    @ViewBuilder
    private func mainSections(_ container: GuestContainerRecord) -> some View {
        Section {
            HStack {
                Text(String(localized: "Container Name"))
                Spacer()
                TextField(
                    String(localized: "Container Name"),
                    text: $typingName
                )
                .multilineTextAlignment(.trailing)
                .onSubmit {
                    viewModel.renameContainer(container, name: typingName)
                }
            }
            if typingName != container.name {
                Button(String(localized: "Save Name")) {
                    viewModel.renameContainer(container, name: typingName)
                }
            }
            LabeledContent(String(localized: "Folder Name")) {
                Text(container.folderName)
                    .textSelection(.enabled)
            }
            Toggle(
                String(localized: "Isolate App Group"),
                isOn: Binding(
                    get: { container.isolateAppGroup },
                    set: {
                        viewModel.setContainerIsolateAppGroup(
                            container, value: $0
                        )
                    }
                )
            )
            if let settingsBundleURL = viewModel.settingsBundleURL {
                NavigationLink {
                    GuestPreferencesView(
                        settingsBundleURL: settingsBundleURL,
                        containerURL: container.containerURL,
                        bundleID: viewModel.app.id
                    )
                } label: {
                    Text(String(localized: "Preferences"))
                }
            }
            if viewModel.isDefault(container) {
                Text(String(localized: "Already the Default Container"))
                    .foregroundStyle(AppColors.secondaryLabel)
            } else {
                Button(String(localized: "Set as Default Container")) {
                    viewModel.setDefaultContainer(container)
                }
            }
        } footer: {
            Text(String(
                localized: "The default container is the one used when the app launches."
            ))
        }

        Section {
            Toggle(
                String(localized: "Spoof Identifier for Vendor"),
                isOn: Binding(
                    get: { container.spoofIdentifierForVendor },
                    set: { value in
                        viewModel.setContainerSpoofIDFV(
                            container, value: value
                        )
                        if let updated = viewModel.container(
                            folderName: folderName
                        ) {
                            typingIDFV = updated.spoofedIdentifier ?? ""
                        }
                    }
                )
            )
            if container.spoofIdentifierForVendor {
                HStack {
                    Text("UUID")
                    TextField(
                        String(localized: "Auto"),
                        text: $typingIDFV
                    )
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.characters)
                    .disableAutocorrection(true)
                    .onSubmit {
                        viewModel.saveContainerIDFV(
                            container, text: typingIDFV
                        )
                    }
                }
                HStack {
                    Button(String(localized: "Generate")) {
                        typingIDFV = UUID().uuidString
                    }
                    Spacer()
                    Button(String(localized: "Save UUID")) {
                        viewModel.saveContainerIDFV(
                            container, text: typingIDFV
                        )
                    }
                    .disabled(
                        typingIDFV == (container.spoofedIdentifier ?? "")
                    )
                }
            }
        }

        Section {
            if !container.isShared || container.bookmarkData != nil {
                Button(String(localized: "Open Data Folder")) {
                    viewModel.openDataFolder(container)
                }
                Button(String(localized: "Unbind Container")) {
                    confirmAction = .unbind
                }
            }
            Button(String(localized: "Delete Data"), role: .destructive) {
                confirmAction = .deleteData
            }
            Button(
                String(localized: "Clear Keychain"), role: .destructive
            ) {
                confirmAction = .clearKeychain
            }
            if container.bookmarkData == nil {
                Button(
                    String(localized: "Delete Container"),
                    role: .destructive
                ) {
                    confirmAction = .deleteContainer
                }
            }
        }
    }

    @ViewBuilder
    private func unavailableSection(
        _ container: GuestContainerRecord
    ) -> some View {
        Section {
            Text(String(localized: "External storage is unavailable. The folder may have been moved or the storage disconnected."))
                .foregroundStyle(AppColors.secondaryLabel)
            LabeledContent(String(localized: "Folder Name")) {
                Text(container.folderName)
                    .textSelection(.enabled)
            }
        }
        Section {
            Button(String(localized: "Unbind Container")) {
                confirmAction = .unbind
            }
            Button(
                String(localized: "Delete Container"),
                role: .destructive
            ) {
                confirmAction = .deleteContainer
            }
        }
    }

    // MARK: - 确认框文案与执行

    private var confirmTitle: String {
        switch confirmAction {
        case .unbind: return String(localized: "Unbind Container")
        case .deleteData: return String(localized: "Delete Data")
        case .clearKeychain: return String(localized: "Clear Keychain")
        case .deleteContainer: return String(localized: "Delete Container")
        case nil: return ""
        }
    }

    private func confirmButtonTitle(
        _ action: ContainerConfirmAction
    ) -> String {
        switch action {
        case .unbind: return String(localized: "Unbind")
        case .deleteData, .clearKeychain, .deleteContainer:
            return String(localized: "Delete")
        }
    }

    private var confirmMessage: String {
        switch confirmAction {
        case .unbind:
            return String(
                localized: "The container will be unbound from this app. Its data stays where it is and can be bound again later."
            )
        case .deleteData:
            return String(
                localized: "All data in this container will be deleted. The container itself is kept."
            )
        case .clearKeychain:
            return String(
                localized: "Keychain items belonging to this container will be deleted."
            )
        case .deleteContainer:
            return String(
                localized: "This container and all of its data will be deleted. External storage data is not deleted; the container is only unbound."
            )
        case nil:
            return ""
        }
    }

    private func perform(
        _ action: ContainerConfirmAction,
        container: GuestContainerRecord
    ) {
        switch action {
        case .unbind:
            if viewModel.unbindContainer(container) { dismiss() }
        case .deleteData:
            viewModel.deleteContainerData(container)
        case .clearKeychain:
            viewModel.clearContainerKeychain(container)
        case .deleteContainer:
            if viewModel.deleteContainer(container) { dismiss() }
        }
    }
}

// MARK: - 未使用容器选择

struct GuestUnusedContainersView: View {
    @ObservedObject var viewModel: GuestAppSettingsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if viewModel.unusedContainers.isEmpty {
                    Text(String(localized: "No unused containers."))
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                ForEach(
                    viewModel.unusedContainers, id: \.folderName
                ) { container in
                    Button {
                        if selection.contains(container.folderName) {
                            selection.remove(container.folderName)
                        } else {
                            selection.insert(container.folderName)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(container.name)
                                    .foregroundStyle(AppColors.label)
                                Text("\(container.folderName) - \(container.appIdentifierHint ?? String(localized: "Unknown App"))")
                                    .font(AppFont.small())
                                    .foregroundStyle(AppColors.secondaryLabel)
                            }
                            Spacer()
                            if selection.contains(container.folderName) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(AppColors.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(String(localized: "Select Unused Containers"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) {
                        viewModel.addUnusedContainers(
                            folderNames: selection
                        )
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                }
            }
        }
    }
}

// MARK: - 客人偏好（Settings.bundle）

/// Settings.bundle Root.plist 入口页；子页经 PSChildPane
/// 递归。specifier 类型对齐原版 LCAppPreferenceView：
/// PSTitleValue / PSTextField / PSMultiValue /
/// PSRadioGroup / PSToggleSwitch / PSSlider / PSChildPane /
/// PSGroup。未知类型跳过并在页脚如实注明数量。
struct GuestPreferencesView: View {
    @StateObject private var store: GuestPreferencesStore
    private let settingsBundleURL: URL
    private let containerURL: URL
    private let bundleID: String

    init(settingsBundleURL: URL, containerURL: URL, bundleID: String) {
        self.settingsBundleURL = settingsBundleURL
        self.containerURL = containerURL
        self.bundleID = bundleID
        _store = StateObject(wrappedValue: GuestPreferencesStore(
            settingsBundleURL: settingsBundleURL,
            containerURL: containerURL,
            bundleID: bundleID
        ))
    }

    var body: some View {
        GuestPreferencePageView(
            plistURL: settingsBundleURL.appendingPathComponent("Root.plist"),
            store: store
        )
        .navigationTitle(String(localized: "Preferences"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GuestPreferencePageView: View {
    let plistURL: URL
    @ObservedObject var store: GuestPreferencesStore

    private var specifiers: [[String: Any]] {
        let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
        return dict?["PreferenceSpecifiers"] as? [[String: Any]] ?? []
    }

    private var stringsTable: String? {
        let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
        return dict?["StringsTable"] as? String
    }

    private var suiteName: String? {
        let dict = NSDictionary(contentsOf: plistURL) as? [String: Any]
        return dict?["ApplicationGroupContainerIdentifier"] as? String
    }

    /// 按 PSGroupSpecifier 分组；组外条目自成一组。
    private var groups: [(title: String?, footer: String?, items: [[String: Any]])] {
        var result: [(String?, String?, [[String: Any]])] = []
        var currentTitle: String?
        var currentFooter: String?
        var currentItems: [[String: Any]] = []
        var inGroup = false
        for item in specifiers {
            if item["Type"] as? String == "PSGroupSpecifier" {
                if inGroup || !currentItems.isEmpty {
                    result.append((currentTitle, currentFooter, currentItems))
                }
                currentTitle = item["Title"] as? String
                currentFooter = item["FooterText"] as? String
                currentItems = []
                inGroup = true
            } else {
                currentItems.append(item)
            }
        }
        if inGroup || !currentItems.isEmpty {
            result.append((currentTitle, currentFooter, currentItems))
        }
        return result
    }

    private var unsupportedCount: Int {
        let supported: Set<String> = [
            "PSGroupSpecifier", "PSTitleValueSpecifier",
            "PSTextFieldSpecifier", "PSMultiValueSpecifier",
            "PSRadioGroupSpecifier", "PSToggleSwitchSpecifier",
            "PSSliderSpecifier", "PSChildPaneSpecifier",
        ]
        return specifiers.filter {
            !supported.contains($0["Type"] as? String ?? "")
        }.count
    }

    var body: some View {
        Form {
            if let feedback = store.feedback {
                Section {
                    Label(feedback, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(AppColors.success)
                }
            }
            if specifiers.isEmpty {
                Section {
                    Text(String(localized: "Failed to load preferences."))
                        .foregroundStyle(AppColors.secondaryLabel)
                }
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(
                        Array(group.items.enumerated()), id: \.offset
                    ) { _, item in
                        specifierView(item)
                    }
                } header: {
                    if let title = group.title {
                        Text(store.localize(title, table: stringsTable))
                    }
                } footer: {
                    if let footer = group.footer {
                        Text(store.localize(footer, table: stringsTable))
                    }
                }
            }
            if unsupportedCount > 0 {
                Section {
                    Text(String(
                        format: String(
                            localized: "%lld preference item(s) use unsupported types and are not shown."
                        ),
                        unsupportedCount
                    ))
                    .foregroundStyle(AppColors.secondaryLabel)
                }
            }
        }
        .onAppear { store.load(suite: suiteName) }
        .appAlert(
            title: String(localized: "Error"),
            isPresented: Binding(
                get: { store.actionError != nil },
                set: { if !$0 { store.actionError = nil } }
            ),
            message: store.actionError,
            actions: [AppAlertAction(title: String(localized: "OK"))]
        )
    }

    @ViewBuilder
    private func specifierView(_ item: [String: Any]) -> some View {
        switch item["Type"] as? String {
        case "PSTitleValueSpecifier":
            GuestPreferenceTitleValue(item: item, store: store,
                                      table: stringsTable)
        case "PSTextFieldSpecifier":
            GuestPreferenceTextField(item: item, store: store,
                                     table: stringsTable)
        case "PSMultiValueSpecifier", "PSRadioGroupSpecifier":
            GuestPreferenceMultiValue(item: item, store: store,
                                      table: stringsTable)
        case "PSToggleSwitchSpecifier":
            GuestPreferenceToggle(item: item, store: store,
                                  table: stringsTable)
        case "PSSliderSpecifier":
            GuestPreferenceSlider(item: item, store: store)
        case "PSChildPaneSpecifier":
            if let title = item["Title"] as? String,
               let file = item["File"] as? String {
                NavigationLink {
                    GuestPreferencePageView(
                        plistURL: plistURL.deletingLastPathComponent()
                            .appendingPathComponent(file)
                            .appendingPathExtension("plist"),
                        store: store
                    )
                    .navigationTitle(
                        store.localize(title, table: stringsTable)
                    )
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Text(store.localize(title, table: stringsTable))
                }
            }
        default:
            EmptyView()
        }
    }
}

private struct GuestPreferenceTitleValue: View {
    let item: [String: Any]
    @ObservedObject var store: GuestPreferencesStore
    let table: String?

    var body: some View {
        let title = item["Title"] as? String ?? ""
        let key = item["Key"] as? String ?? ""
        let current = store.value(forKey: key) ?? item["DefaultValue"]
        let values = item["Values"] as? [Any] ?? []
        let titles = item["Titles"] as? [String] ?? []
        var display = current.map { String(describing: $0) } ?? ""
        if values.count == titles.count,
           let index = values.firstIndex(where: {
               guestPlistValuesEqual($0, current)
           }) {
            display = titles[index]
        }
        return HStack {
            Text(store.localize(title, table: table))
            Spacer()
            Text(store.localize(display, table: table))
                .foregroundStyle(.secondary)
        }
    }
}

private struct GuestPreferenceTextField: View {
    let item: [String: Any]
    @ObservedObject var store: GuestPreferencesStore
    let table: String?
    @State private var text: String = ""
    @State private var loaded = false

    var body: some View {
        let title = item["Title"] as? String ?? ""
        let key = item["Key"] as? String ?? ""
        return HStack {
            Text(store.localize(title, table: table))
            Spacer()
            TextField("", text: $text)
                .multilineTextAlignment(.trailing)
                .onSubmit { store.setValue(text, forKey: key) }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            text = store.value(forKey: key) as? String
                ?? item["DefaultValue"] as? String ?? ""
        }
    }
}

private struct GuestPreferenceMultiValue: View {
    let item: [String: Any]
    @ObservedObject var store: GuestPreferencesStore
    let table: String?

    var body: some View {
        let title = item["Title"] as? String ?? ""
        let key = item["Key"] as? String ?? ""
        let values = item["Values"] as? [Any] ?? []
        let titles = item["Titles"] as? [String] ?? []
        let current = store.value(forKey: key) ?? item["DefaultValue"]
        let selectedIndex = values.firstIndex {
            guestPlistValuesEqual($0, current)
        } ?? -1
        return Picker(
            store.localize(title, table: table),
            selection: Binding(
                get: { selectedIndex },
                set: { index in
                    guard values.indices.contains(index) else { return }
                    store.setValue(values[index], forKey: key)
                }
            )
        ) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, _ in
                Text(store.localize(
                    titles.indices.contains(index)
                        ? titles[index]
                        : String(describing: values[index]),
                    table: table
                ))
                .tag(index)
            }
        }
    }
}

private struct GuestPreferenceToggle: View {
    let item: [String: Any]
    @ObservedObject var store: GuestPreferencesStore
    let table: String?

    var body: some View {
        let title = item["Title"] as? String ?? ""
        let key = item["Key"] as? String ?? ""
        let trueValue: Any = item["TrueValue"] ?? true
        let falseValue: Any = item["FalseValue"] ?? false
        let current = store.value(forKey: key) ?? item["DefaultValue"]
        return Toggle(
            store.localize(title, table: table),
            isOn: Binding(
                get: { guestPlistValuesEqual(current, trueValue) },
                set: {
                    store.setValue($0 ? trueValue : falseValue, forKey: key)
                }
            )
        )
    }
}

private struct GuestPreferenceSlider: View {
    let item: [String: Any]
    @ObservedObject var store: GuestPreferencesStore
    @State private var value: Double = 0
    @State private var loaded = false

    var body: some View {
        let key = item["Key"] as? String ?? ""
        let minimum = (item["MinimumValue"] as? NSNumber)?.doubleValue ?? 0
        let maximum = (item["MaximumValue"] as? NSNumber)?.doubleValue ?? 1
        return Slider(
            value: $value, in: minimum...max(maximum, minimum + 0.001)
        ) { editing in
            if !editing {
                store.setValue(Float(value), forKey: key)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            value = (store.value(forKey: key) as? NSNumber)?.doubleValue
                ?? (item["DefaultValue"] as? NSNumber)?.doubleValue
                ?? minimum
        }
    }
}

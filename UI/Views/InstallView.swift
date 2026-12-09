import SwiftUI
import UniformTypeIdentifiers

// MARK: - InstallView（安装）
//
// 原型：SCREEN_INVENTORY Screen 8（install）。
// 结构：圆形返回按钮 + 标题「安装」；分组列表（5 个安装入口行）；
// 说明条（点按对应行后 inline 展开）；安装结果区。
// 导航（NAVIGATION_MAP #1–#2/#30–#31）：首页 ＋ 按钮与「模块 ›」进入；
// 「从源内安装」→ 源屏；返回按真实导航栈回哪去。
//
// 真实接线（Wave 6 + Phase 7 Wave 3 D-11）：
// - 导入安装文件 / 从网络链接安装：先经 D-11 判定
//   （`InstallTargetResolver`）——询问关或活动侧载 ≥3 直达
//   容器，开且 <3 弹目标选择 sheet，再经安装管线安装；
// - ID 签名安装：展开说明条，内含导入证书入口（选 .p12 + 密码提示，
//   密码只在本次导入调用期间持有，不做任何持久化）；
// - 从源内安装：跳转源屏（源内安装本身待源服务接线）；
// - 导入模块：模块导入服务尚未落地，只展开说明条，不做假导入。
// 安装进行中显示真实进度态，成功显示真实安装记录，失败显示真实
// 错误说明。服务经 init 注入（可选，默认为 nil）；Wave 7 在
// ContentRootView 接线依赖注入容器的真实服务。
// 「模块」管理页在原型中不存在。

/// 安装流程状态（真实管线结果）。
enum InstallPhase: Equatable {
    /// 未开始。
    case idle
    /// 进行中（单次安装调用，无分步进度——分步进度待任务管理器接线）。
    case running
    /// 成功（真实安装记录）。
    case succeeded(InstallationRecord)
    /// 失败（真实错误说明）。
    case failed(String)
}

/// 安装屏弹窗（同一时间只展示一个，见 `.alert(item:)`）。
enum InstallAlert: Identifiable {
    /// 输入下载链接。
    case urlInput
    /// 输入 .p12 密码（关联值为待导入的证书文件）。
    case passwordImport(URL)
    /// 结果提示（标题 + 说明）。
    case result(title: String, message: String)

    var id: String {
        switch self {
        case .urlInput: return "urlInput"
        case .passwordImport(let url): return "passwordImport-\(url.absoluteString)"
        case .result(let title, _): return "result-\(title)"
        }
    }
}

final class InstallViewModel: ObservableObject {
    /// 当前展开说明条的入口下标；nil = 全部收起。
    @Published var expandedNoteIndex: Int? = nil
    /// 安装流程状态。
    @Published var phase: InstallPhase = .idle
    /// 当前弹窗；nil = 无弹窗。
    @Published var alertItem: InstallAlert? = nil
    /// 用户输入的下载链接。
    @Published var urlInput: String = ""
    /// 用户输入的 .p12 密码（仅本次导入调用期间持有，不持久化）。
    @Published var certPassword: String = ""
    /// 是否展示文件选择器（导入 .ipa）。
    @Published var showFileImporter: Bool = false
    /// 是否展示文件选择器（导入 .p12）。
    @Published var showCertImporter: Bool = false
    /// 待用户选择安装目标的来源（D-11）；nil 表示无选择 sheet。
    @Published var pendingChoice: PendingTargetChoice? = nil

    /// 文件 / 链接入口汇合点：D-11 判定后直达安装或弹选择。
    @MainActor
    func requestInstall(
        from sourceURL: URL,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel,
        resolver: InstallTargetResolver
    ) async {
        switch await resolver.decision() {
        case .direct(let target):
            await install(
                from: sourceURL, target: target,
                installationService: installationService,
                refreshCenter: refreshCenter
            )
        case .needsChoice:
            pendingChoice = PendingTargetChoice(sourceURL: sourceURL)
        }
    }

    /// 当前弹窗的标题（由弹窗类型派生）。
    var alertTitle: String {
        switch alertItem {
        case .urlInput: return LS("install.url.alert.title")
        case .passwordImport: return LS("cert.import.password.title")
        case .result(let title, _): return title
        case .none: return ""
        }
    }

    /// 经安装管线按选定目标安装一个 IPA。进行中出下载
    /// 步进卡（管线阶段推进），结束清卡；用户经下载圆圈
    /// 取消时回到空闲态，不显示失败。
    @MainActor
    func install(
        from sourceURL: URL,
        target: InstallationTarget,
        installationService: (any InstallationService)?,
        refreshCenter: RefreshCenterViewModel
    ) async {
        guard let installationService, phase != .running else { return }
        phase = .running
        refreshCenter.beginDownloadCard()
        let didStartAccessing = sourceURL.isFileURL ? sourceURL.startAccessingSecurityScopedResource() : false
        defer {
            if didStartAccessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let record = try await installationService.install(
                InstallationRequest(sourceURL: sourceURL, target: target)
            )
            refreshCenter.finishDownloadCard(success: true)
            // P8-015：广播安装完成，首页 / 我的应用列表
            // 立即重载（文件与链接入口共用此汇合点）。
            InstalledAppsReload.notifyChanged()
            phase = .succeeded(record)
        } catch is CancellationError {
            refreshCenter.finishDownloadCard(success: false)
            phase = .idle
        } catch {
            // 安装管线失败已在 InstallationServiceImpl 记
            // error 日志，此处只呈现失败态（P8-023）。
            refreshCenter.finishDownloadCard(success: false)
            phase = .failed(error.localizedDescription)
        }
    }

    /// 导入一张证书（.p12 解析 / 保存 / 设为活动证书）。
    ///
    /// `password` 为空串时传 nil（只尝试空密码，与旧行为一致）；
    /// 密码只在本次导入调用期间持有，不做任何持久化。
    @MainActor
    func importCertificate(
        fileURL: URL,
        password: String?,
        certificateService: (any CertificateService)?
    ) async {
        guard let certificateService else { return }
        let didStartAccessing = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { fileURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let record = try await certificateService.importCertificate(
                from: fileURL,
                password: password?.isEmpty == true ? nil : password
            )
            alertItem = .result(
                title: LS("cert.import.title"),
                message: LS("cert.import.success").replacingOccurrences(of: "%@", with: record.name ?? record.id)
            )
        } catch {
            UnifiedLogger.shared.error(error, context: "证书导入失败", category: .signing)
            alertItem = .result(title: LS("cert.error.title"), message: error.localizedDescription)
        }
    }
}

struct InstallView: View {
    @EnvironmentObject private var refreshCenter: RefreshCenterViewModel
    @StateObject private var viewModel = InstallViewModel()
    @Environment(\.dismiss) private var dismiss

    private let installationService: (any InstallationService)?
    private let certificateService: (any CertificateService)?
    private let database: DatabaseStack?
    private let configuration: Configuration

    /// 创建安装视图。服务均为可选注入；未注入时对应入口不
    /// 执行真实安装。`database` + `configuration` 供 D-11
    /// 判定（询问开关 + 活动侧载计数）。
    init(
        installationService: (any InstallationService)? = nil,
        certificateService: (any CertificateService)? = nil,
        database: DatabaseStack? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.installationService = installationService
        self.certificateService = certificateService
        self.database = database
        self.configuration = configuration
    }

    private var targetResolver: InstallTargetResolver {
        InstallTargetResolver(configuration: configuration, database: database)
    }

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
                        text: LS(entries[expanded].noteBodyKey)
                    )
                    .padding(.top, 12)
                    // ID 签名安装说明条内：导入证书入口（证书服务已接线时）。
                    if expanded == 3, certificateService != nil {
                        AppPillButton(title: LS("install.cert.import.title")) {
                            viewModel.showCertImporter = true
                        }
                        .padding(.top, 12)
                    }
                }
                if let stepCard = refreshCenter.stepCard, stepCard.kind == .download {
                    AppStepCard(state: stepCard)
                        .padding(.top, 12)
                }
                resultSection
                AppFootnote(LS("install.footnote"))
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .fileImporter(
            isPresented: $viewModel.showFileImporter,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    await viewModel.requestInstall(
                        from: url,
                        installationService: installationService,
                        refreshCenter: refreshCenter,
                        resolver: targetResolver
                    )
                }
            case .failure(let error):
                UnifiedLogger.shared.error(error, context: "安装文件选择失败", category: .core)
                viewModel.phase = .failed(error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $viewModel.showCertImporter,
            allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                viewModel.certPassword = ""
                viewModel.alertItem = .passwordImport(url)
            case .failure(let error):
                UnifiedLogger.shared.error(error, context: "证书文件选择失败", category: .signing)
                viewModel.alertItem = .result(title: LS("cert.error.title"), message: error.localizedDescription)
            }
        }
        .sheet(item: $viewModel.pendingChoice) { choice in
            InstallTargetChoiceView(
                sourceDescription: choice.sourceDescription,
                onChoose: { target in
                    viewModel.pendingChoice = nil
                    Task {
                        await viewModel.install(
                            from: choice.sourceURL, target: target,
                            installationService: installationService,
                            refreshCenter: refreshCenter
                        )
                    }
                },
                onCancel: { viewModel.pendingChoice = nil }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .alert(
            viewModel.alertTitle,
            isPresented: Binding(
                get: { viewModel.alertItem != nil },
                set: { if !$0 { viewModel.alertItem = nil } }
            ),
            presenting: viewModel.alertItem
        ) { item in
            switch item {
            case .urlInput:
                TextField(LS("install.url.alert.placeholder"), text: $viewModel.urlInput)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                Button(LS("install.url.alert.install")) {
                    guard let url = URL(string: viewModel.urlInput.trimmingCharacters(in: .whitespacesAndNewlines)),
                          url.scheme == "http" || url.scheme == "https" else {
                        let message = LS("install.url.alert.message")
                        UnifiedLogger.shared.warning(
                            presentedMessage: message,
                            context: "安装链接无效",
                            category: .core
                        )
                        viewModel.phase = .failed(message)
                        return
                    }
                    Task {
                        await viewModel.requestInstall(
                            from: url,
                            installationService: installationService,
                            refreshCenter: refreshCenter,
                            resolver: targetResolver
                        )
                    }
                }
                Button(LS("common.cancel"), role: .cancel) {}
            case .passwordImport(let fileURL):
                SecureField(LS("cert.import.password.placeholder"), text: $viewModel.certPassword)
                Button(LS("cert.import.password.import")) {
                    let password = viewModel.certPassword
                    viewModel.certPassword = ""
                    Task {
                        await viewModel.importCertificate(
                            fileURL: fileURL,
                            password: password,
                            certificateService: certificateService
                        )
                    }
                }
                Button(LS("common.cancel"), role: .cancel) {
                    viewModel.certPassword = ""
                }
            case .result:
                Button(LS("common.done")) {}
            }
        } message: { item in
            switch item {
            case .urlInput:
                Text(LS("install.url.alert.message"))
            case .passwordImport:
                Text(LS("cert.import.password.message"))
            case .result(_, let message):
                Text(message)
            }
        }
    }

    // MARK: - 安装结果区（真实管线结果）

    @ViewBuilder
    private var resultSection: some View {
        switch viewModel.phase {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView()
                Text(LS("install.progress.running"))
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
            .padding(.top, 12)
        case .succeeded(let record):
            AppGroupCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LS("install.result.success").replacingOccurrences(of: "%@", with: record.bundleIdentifier))
                        .font(AppFont.bodySmallSemibold())
                        .foregroundStyle(AppColors.label)
                    Text(record.installedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 12)
        case .failed(let message):
            AppErrorView(title: LS("install.failed.title"), detail: message)
                .padding(.top, 12)
        }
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
        } else if index == 0 {
            // 「导入安装文件」：直接打开文件选择器，选 .ipa 后安装。
            Button(action: {
                viewModel.showFileImporter = true
            }) {
                installRowContent(entry: entry, showsChevron: false)
            }
            .buttonStyle(.plain)
        } else if index == 2 {
            // 「从网络链接安装」：直接弹出链接输入框。
            Button(action: {
                viewModel.urlInput = ""
                viewModel.alertItem = .urlInput
            }) {
                installRowContent(entry: entry, showsChevron: false)
            }
            .buttonStyle(.plain)
        } else {
            // 「ID 签名安装」「导入模块」：点按展开/收起说明条。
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

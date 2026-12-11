import SwiftUI
import UniformTypeIdentifiers

// MARK: - InstallView（安装）
//
// 原型：SCREEN_INVENTORY Screen 8（install）。
// 结构：素 chevron 返回按钮 + 标题「安装」；分组列表（3 个安装入口行）；
// 安装结果区。
// 导航（NAVIGATION_MAP #1–#2/#30–#31）：首页 ＋ 按钮与「模块 ›」进入；
// 「从源内安装」→ 源屏；返回按真实导航栈回哪去。
//
// 真实接线（Wave 6 + Phase 7 Wave 3 D-11）：
// - 导入安装文件 / 从网络链接安装：先经 D-11 判定
//   （`InstallTargetResolver`）——询问关或活动侧载 ≥3 直达
//   容器，开且 <3 弹目标选择 sheet，再经安装管线安装；
// - 从源内安装：跳转源屏（源内安装本身待源服务接线）。
// 「ID 签名安装」「导入模块」入口已按 srv 2026-12-10 要求从本
// sheet 移除，只删入口：ID 签名安装仍经上方 D-11 目标选择到达，
// 证书导入在「设置 → 签名设置」，模块（.dylib）导入在开发者
// 设置，底层服务均保留。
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

    var id: String {
        switch self {
        case .urlInput: return "urlInput"
        }
    }
}

final class InstallViewModel: ObservableObject {
    /// 安装流程状态。
    @Published var phase: InstallPhase = .idle
    /// 当前弹窗；nil = 无弹窗。
    @Published var alertItem: InstallAlert? = nil
    /// 用户输入的下载链接。
    @Published var urlInput: String = ""
    /// 是否展示文件选择器（导入 .ipa）。
    @Published var showFileImporter: Bool = false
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
        case .none: return ""
        }
    }

    /// 经安装管线按选定目标安装一个 IPA。进行中出下载
    /// 步进卡（管线阶段推进），结束清卡；用户经下载细线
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
}

struct InstallView: View {
    @EnvironmentObject private var refreshCenter: RefreshCenterViewModel
    @StateObject private var viewModel = InstallViewModel()
    @Environment(\.dismiss) private var dismiss

    private let installationService: (any InstallationService)?
    private let database: DatabaseStack?
    private let configuration: Configuration

    /// 创建安装视图。服务均为可选注入；未注入时对应入口不
    /// 执行真实安装。`database` + `configuration` 供 D-11
    /// 判定（询问开关 + 活动侧载计数）。
    /// `certificateService` 本 sheet 已不再使用（证书导入入口
    /// 随「ID 签名安装」行移除，导入在「设置 → 签名设置」），
    /// 参数暂留以兼容现有调用点，后续可连同调用点一并删除。
    init(
        installationService: (any InstallationService)? = nil,
        certificateService: (any CertificateService)? = nil,
        database: DatabaseStack? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.installationService = installationService
        self.database = database
        self.configuration = configuration
    }

    private var targetResolver: InstallTargetResolver {
        InstallTargetResolver(configuration: configuration, database: database)
    }

    /// 3 个安装入口（图标色按 UI_SPECIFICATION §3.5 行顺序）。
    private var entries: [(icon: String, color: Color, titleKey: String)] {
        [
            ("doc.badge.plus", Color(red: 0.039, green: 0.518, blue: 1.0), "install.entry.file"),
            ("globe", Color(red: 0.188, green: 0.690, blue: 0.776), "install.entry.source"),
            ("link", Color(red: 0.369, green: 0.361, blue: 0.902), "install.entry.url"),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    // P8-043：返回控件不用 30pt 圆圈（直径大于 20pt 标题字高，
                    // 视觉上压过标题），改用约 17pt 素 chevron。
                    Button(action: { dismiss() }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AppColors.label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LS("common.back"))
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
            }
        } message: { item in
            switch item {
            case .urlInput:
                Text(LS("install.url.alert.message"))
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
        entry: (icon: String, color: Color, titleKey: String)
    ) -> some View {
        if index == 1 {
            // 「从源内安装」是唯一跳转行 → 源屏。
            // P8-058：与 P8-044 同根因——NavigationLink 的点按区同样由
            // label 自身的 contentShape 决定，Spacer 透明区不触发；
            // contentShape 须贴在 label 上。
            NavigationLink(destination: SourcesView()) {
                installRowContent(entry: entry, showsChevron: true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if index == 0 {
            // 「导入安装文件」：直接打开文件选择器，选 .ipa 后安装。
            // P8-044：整行可点（不只文字），中间与右边空白也触发。
            // 根因：Button 的点按区由 label 自身的 contentShape 决定；
            // b7a435e 把 `.contentShape(Rectangle())` 贴在 Button 外层，
            // 不改变 label 内 Spacer 透明区的 hit test，真机未生效。
            // contentShape 必须贴在 label 上（与 InstallTargetChoiceView /
            // HealthView 同款行 Button 的做法一致）；label 的 HStack 含
            // Spacer 已撑满卡片整宽，整行即落入点按区。
            Button(action: {
                viewModel.showFileImporter = true
            }) {
                installRowContent(entry: entry, showsChevron: false)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if index == 2 {
            // 「从网络链接安装」：直接弹出链接输入框。
            // P8-044：同上，contentShape 贴在 label 上而非 Button 外层。
            Button(action: {
                viewModel.urlInput = ""
                viewModel.alertItem = .urlInput
            }) {
                installRowContent(entry: entry, showsChevron: false)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func installRowContent(
        entry: (icon: String, color: Color, titleKey: String),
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

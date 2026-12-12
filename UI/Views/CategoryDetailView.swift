import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - CategoryDetailView（设置详情，两大类 13 子分类 + 隐藏诊断）
//
// 两大类重组（srv 2026-12-11 定版映射表）：容器设置 7 子分类
// （多任务 / JIT / 静默切换 / 外观 / 后台保活 / 存储 · 数据 /
// 开发者），侧载设置 6 子分类（账户 / 证书 / 续签 · 刷新 /
// 连接 · 配对 / 缓存 · 备份 / 更新）。原「签名设置」改名侧载
// 设置；「用户自定义 / 技术 / 高级」杂物筐拆入各子分类；证书
// 全在侧载 › 证书，JIT 全在容器 › JIT，续签通知只留一份
// （侧载 › 续签 · 刷新）。只重组导航与分组：功能逻辑、
// UserDefaults key、默认值一律不动。
// 诊断分类默认隐藏（三指上滑三次解锁），不计入 13 子分类，
// 解锁后出现在侧载设置末尾，避免开发者选项 / 实验性功能丢失。
// 全部开关 / 步进 / 滑杆 / 分段 / JIT 选择直绑 Configuration
// 对应键（改了即持久化）；死端行逐行接真页（SettingsSubpages）。

enum CategoryDetailKind: String, CaseIterable {
    // 容器设置（运行行为）
    case multi
    case jit
    case silent
    case appearance
    case keepalive
    case storage
    case dev
    // 侧载设置（管理类）
    case account
    case cert
    case renew
    case connection
    case cache
    case beta
    // 隐藏诊断（解锁后显示，不计入 13 子分类）
    case diag

    static let containerKinds: [CategoryDetailKind] = [
        .multi, .jit, .silent, .appearance, .keepalive, .storage, .dev,
    ]
    static let sideloadKinds: [CategoryDetailKind] = [
        .account, .cert, .renew, .connection, .cache, .beta, .diag,
    ]

    /// 旧分类 rawValue 路由兼容（自动化 / 深链）：自动刷新并入
    /// 续签 · 刷新，技术 / 高级拆分后落连接 · 配对。
    init?(routeID: String) {
        switch routeID {
        case "autorefresh": self = .renew
        case "tech", "advanced": self = .connection
        default:
            guard let kind = CategoryDetailKind(rawValue: routeID) else {
                return nil
            }
            self = kind
        }
    }

    /// 所属大类标题键（搜索结果路径用）。
    var groupTitleKey: String {
        Self.containerKinds.contains(self)
            ? "settings.category.container"
            : "settings.category.sideload"
    }

    /// 详情页设置行数（不含脚注 / 分区标题 / 空态，动态内容取
    /// 最少行数）：多任务 15、JIT 5（工具行 + SideJITServer +
    /// 忽略 JIT + 免 JIT 诊断 + 服务器区）、静默 2、外观 3、
    /// 后台保活 6、存储 3、开发者 10、账户 ≥7、证书 ≥10、
    /// 续签 · 刷新 13、连接 · 配对 9、缓存 · 备份 3、更新 3、
    /// 诊断 3。当前无单行子分类；行数变化时同步更新本表。
    var settingRowCount: Int {
        switch self {
        case .multi: return 15
        case .jit: return 5
        case .silent: return 2
        case .appearance: return 3
        case .keepalive: return 6
        case .storage: return 3
        case .dev: return 10
        case .account: return 7
        case .cert: return 10
        case .renew: return 13
        case .connection: return 9
        case .cache: return 3
        case .beta: return 3
        case .diag: return 3
        }
    }

    /// 单行子分类在设置总览直接内联渲染，不进详情页。
    var isSingleRowInline: Bool { settingRowCount == 1 }

    var titleKey: String {
        switch self {
        case .multi: return "cat.multi.title"
        case .jit: return "cat.jit.title"
        case .silent: return "cat.silent.title"
        case .appearance: return "cat.appearance.title"
        case .keepalive: return "cat.keepalive.title"
        case .storage: return "cat.storage.title"
        case .dev: return "cat.dev.title"
        case .account: return "cat.account.title"
        case .cert: return "cat.cert.title"
        case .renew: return "cat.renew.title"
        case .connection: return "cat.connection.title"
        case .cache: return "cat.cache.title"
        case .beta: return "cat.beta.title"
        case .diag: return "cat.diag.title"
        }
    }

    var title: String { LS(titleKey) }

    /// 子分类行副标题（设置首页行型：图标 + 名 + 副标题 + ›）。
    var subtitle: String {
        switch self {
        case .multi: return LS("cat.multi.subtitle")
        case .jit: return LS("cat.jit.subtitle")
        case .silent: return LS("cat.silent.subtitle")
        case .appearance: return LS("cat.appearance.subtitle")
        case .keepalive: return LS("cat.keepalive.subtitle")
        case .storage: return LS("cat.storage.subtitle")
        case .dev: return LS("cat.dev.subtitle")
        case .account: return LS("cat.account.subtitle")
        case .cert: return LS("cat.cert.subtitle")
        case .renew: return LS("cat.renew.subtitle")
        case .connection: return LS("cat.connection.subtitle")
        case .cache: return LS("cat.cache.subtitle")
        case .beta: return LS("cat.beta.subtitle")
        case .diag: return LS("cat.diag.subtitle")
        }
    }

    var systemImage: String {
        switch self {
        case .multi: return "square.stack.3d.up.fill"
        case .jit: return "bolt.fill"
        case .silent: return "arrow.left.arrow.right"
        case .appearance: return "paintpalette.fill"
        case .keepalive: return "moon.zzz.fill"
        case .storage: return "internaldrive.fill"
        case .dev: return "hammer.fill"
        case .account: return "person.crop.circle.fill"
        case .cert: return "doc.badge.gearshape"
        case .renew: return "arrow.clockwise.circle.fill"
        case .connection: return "antenna.radiowaves.left.and.right"
        case .cache: return "archivebox.fill"
        case .beta: return "arrow.down.circle.fill"
        case .diag: return "stethoscope"
        }
    }

    /// 子分类图标底色。
    var iconColor: Color {
        switch self {
        case .multi: return AppColors.success
        case .jit: return Color(.systemGray)
        case .silent: return AppColors.warning
        case .appearance: return Color(red: 0.686, green: 0.322, blue: 0.871)
        case .keepalive: return Color(red: 0.369, green: 0.361, blue: 0.902)
        case .storage: return Color(.systemGray)
        case .dev: return Color(.systemGray)
        case .account: return Color(red: 0.039, green: 0.518, blue: 1.0)
        case .cert: return Color(.systemGray)
        case .renew: return AppColors.success
        case .connection: return Color(red: 0.039, green: 0.518, blue: 1.0)
        case .cache: return AppColors.warning
        case .beta: return AppColors.accent
        case .diag: return AppColors.danger
        }
    }
}

/// 设置详情 ViewModel：Configuration 真绑定 + 账户页数据 +
/// 开发者动作状态。绑定写入即持久化并触发重渲染。
final class CategoryDetailViewModel: ObservableObject {
    let configuration: Configuration
    /// 统一权限服务（视图经环境注入；续签通知开关打开时
    /// 经它请求，与首启引导 / 设置「权限」区同一服务）。
    var permissionCenter: PermissionCenter?
    @Published var showHistory = false
    @Published var accountTeamID: String?
    @Published var accountCertCount: Int?
    /// 开发者动作结果说明（导出 / 导入 / 重置后展示）。
    @Published var devMessage: String?
    @Published var devShareURL: URL?
    @Published var showModuleImporter = false
    /// 导出活动证书进行中（行内 spinner，P8-013）。
    @Published var isExportingCertificate = false
    /// 配置写入计数（驱动行重渲染读新值）。
    @Published private(set) var revision = 0

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func boolBinding(
        _ keyPath: ReferenceWritableKeyPath<Configuration, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { self.configuration[keyPath: keyPath] },
            set: {
                self.configuration[keyPath: keyPath] = $0
                self.revision += 1
            }
        )
    }

    func intBinding(
        _ keyPath: ReferenceWritableKeyPath<Configuration, Int>
    ) -> Binding<Int> {
        Binding(
            get: { self.configuration[keyPath: keyPath] },
            set: {
                self.configuration[keyPath: keyPath] = $0
                self.revision += 1
            }
        )
    }

    func doubleBinding(
        _ keyPath: ReferenceWritableKeyPath<Configuration, Double>
    ) -> Binding<Double> {
        Binding(
            get: { self.configuration[keyPath: keyPath] },
            set: {
                self.configuration[keyPath: keyPath] = $0
                self.revision += 1
            }
        )
    }

    func stringBinding(
        _ keyPath: ReferenceWritableKeyPath<Configuration, String>
    ) -> Binding<String> {
        Binding(
            get: { self.configuration[keyPath: keyPath] },
            set: { self.configuration[keyPath: keyPath] = $0 }
        )
    }

    /// 后台服务模式（"audio" / "location"，既有字符串设置）：
    /// stringBinding 本身不推 revision，行内 Menu 选后行值与
    /// 说明行不会刷新，故此处包一层并推 revision（同
    /// pairingProtocolBinding 口径）。底层仍是同一字符串设置。
    var backgroundServiceModeBinding: Binding<String> {
        Binding(
            get: { self.configuration.backgroundServiceMode },
            set: {
                self.configuration.backgroundServiceMode = $0
                self.revision += 1
            }
        )
    }

    /// 配对协议分段（0 自动 / 1 rppairing / 2 lockdown，
    /// 原用户自定义页同口径，key 不变）。
    var pairingProtocolBinding: Binding<Int> {
        Binding(
            get: {
                switch self.configuration.preferredPairingProtocol {
                case "rppairing": return 1
                case "lockdown": return 2
                default: return 0
                }
            },
            set: {
                switch $0 {
                case 1:
                    self.configuration.preferredPairingProtocol = "rppairing"
                case 2:
                    self.configuration.preferredPairingProtocol = "lockdown"
                default:
                    self.configuration.preferredPairingProtocol = nil
                }
                self.revision += 1
            }
        )
    }

    /// 设备网关后端分段（0 idevice / 1 libimobiledevice，
    /// 原用户自定义页同口径，key 不变）。
    var gatewayBackendBinding: Binding<Int> {
        Binding(
            get: {
                self.configuration.minimuxerGatewayBackend
                    == "libimobiledevice" ? 1 : 0
            },
            set: {
                self.configuration.minimuxerGatewayBackend =
                    $0 == 1 ? "libimobiledevice" : "idevice"
                self.revision += 1
            }
        )
    }

    /// 多任务模式分段（0 虚拟 / 1 原生，LCMultitaskMode）。
    var multitaskModeBinding: Binding<Int> {
        Binding(
            get: { self.configuration.lcMultitaskMode ?? 0 },
            set: {
                self.configuration.lcMultitaskMode = $0
                self.revision += 1
            }
        )
    }

    /// 续签通知总开关：打开时经统一权限服务请求系统通知
    /// 权限（未决定才弹窗，已拒绝不反复弹；与首启引导 /
    /// 设置「权限」区同一服务同一路径）。权限服务未注入
    /// 时回落临时实例同路径请求。
    var notificationEnabledBinding: Binding<Bool> {
        Binding(
            get: { self.configuration.isRenewalNotificationEnabled },
            set: {
                self.configuration.isRenewalNotificationEnabled = $0
                self.revision += 1
                if $0 {
                    let configuration = self.configuration
                    let permissionCenter = self.permissionCenter
                    Task { @MainActor in
                        if let permissionCenter {
                            await permissionCenter.request(.notifications)
                        } else {
                            await RenewalNotificationService(
                                configuration: configuration
                            ).requestAuthorizationIfNeeded()
                        }
                    }
                }
            }
        )
    }

    /// 续签通知方式分段（0 全部 / 1 仅失败）。
    var notificationModeBinding: Binding<Int> {
        Binding(
            get: {
                self.configuration.renewalNotificationMode == "failuresOnly" ? 1 : 0
            },
            set: {
                self.configuration.renewalNotificationMode =
                    $0 == 1 ? "failuresOnly" : "all"
                self.revision += 1
            }
        )
    }

    /// 自动开启回环收尾动作分段（0 关闭回环 / 1 开启代理，
    /// 底层字符串 `closeLoopback` / `openProxy`）。
    var autoLoopbackFinishActionBinding: Binding<Int> {
        Binding(
            get: {
                self.configuration.autoLoopbackFinishAction == "openProxy" ? 1 : 0
            },
            set: {
                self.configuration.autoLoopbackFinishAction =
                    $0 == 1 ? "openProxy" : "closeLoopback"
                self.revision += 1
            }
        )
    }

    /// 安装成功通知开关（P8-047）：只管安装成功通知，
    /// 失败通知不受它影响。
    var installSuccessNotificationBinding: Binding<Bool> {
        Binding(
            get: { self.configuration.isInstallSuccessNotificationEnabled },
            set: {
                self.configuration.isInstallSuccessNotificationEnabled = $0
                self.revision += 1
            }
        )
    }

    /// Beta 通道勾选（nightly / stable）。
    func selectBetaChannel(_ channel: String) {
        configuration.betaUdpatesTrack = channel
        revision += 1
    }

    /// JIT 工具勾选（按 `JITEnabler` rawValue；已取消的 `.sideStore` 不可再选）。
    func selectJITTool(_ rawValue: Int) {
        configuration.lcJITEnablerType = rawValue
        revision += 1
    }

    @MainActor
    func loadAccount(certificateService: (any CertificateService)?) async {
        guard let certificateService else { return }
        do {
            let certificates = try await certificateService.listCertificates()
            accountCertCount = certificates.count
            accountTeamID = certificates.compactMap(\.teamIdentifier).first
        } catch {
            // 查询失败不填假数据：账户页保持空态。
        }
    }

    // MARK: 开发者动作

    /// 导出活动证书 .p12 到临时文件供分享。
    @MainActor
    func exportActiveCertificate(
        certificateService: (any CertificateService)?
    ) async {
        guard !isExportingCertificate else { return }
        isExportingCertificate = true
        defer { isExportingCertificate = false }
        guard let certificateService else {
            devMessage = LS("settings.backup.cert.not.wired")
            return
        }
        do {
            let certificates = try await certificateService.listCertificates()
            guard let active = certificates.first(where: \.isActive) else {
                devMessage = LS("settings.dev.no.active.cert")
                return
            }
            devShareURL = try await certificateService.exportCertificate(
                certificateID: active.id
            )
            devMessage = LS("settings.dev.export.cert.done")
        } catch {
            devMessage = error.localizedDescription
        }
    }

    /// 导出主 Bundle（分享 bundle 目录）。
    func exportMainBundle() {
        devShareURL = Bundle.main.bundleURL
        devMessage = LS("settings.dev.export.bundle.note")
    }

    /// 导出 dyld 共享缓存路径文件（存在才分享，不存在如实说明）。
    func exportDyld() {
        let candidates = [
            "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e",
            "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64",
        ]
        if let path = candidates.first(where: {
            FileManager.default.fileExists(atPath: $0)
        }) {
            devShareURL = URL(fileURLWithPath: path)
            devMessage = path
        } else {
            devShareURL = nil
            devMessage = LS("settings.common.not.configured")
        }
    }

    /// 重置符号偏移缓存（App Group symbolOffsetCache，
    /// Dyld.m 读同键；清后下次启动重算）。
    func resetSymbolOffsets() {
        UserDefaults(suiteName: Configuration.appGroupIdentifier)?
            .removeObject(forKey: "symbolOffsetCache")
        devMessage = LS("settings.dev.symbols.reset")
    }

    /// 导入模块（.dylib）到 Tweaks 文件夹（下次启动加载）。
    func importModule(from url: URL) {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        let paths = RuntimePaths.standard
        let destination = paths.tweakPath
            .appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(
                at: paths.tweakPath, withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            devMessage = LS("settings.dev.module.imported")
        } catch {
            devMessage = error.localizedDescription
        }
    }

    /// 显示 FLEX 浮层（运行时查找 FLEXManager，与 base 同做法；
    /// 库未加载时如实说明，不假装）。
    func showFLEX() {
        guard let managerClass = NSClassFromString("FLEXManager") as? NSObject.Type,
              let manager = managerClass.perform(
                  NSSelectorFromString("sharedManager")
              )?.takeUnretainedValue() as? NSObject
        else {
            devMessage = LS("settings.dev.flex.unavailable")
            return
        }
        _ = manager.perform(NSSelectorFromString("showExplorer"))
    }

    var isFLEXAvailable: Bool {
        NSClassFromString("FLEXManager") != nil
    }
}

struct CategoryDetailView: View {
    let kind: CategoryDetailKind
    @Environment(\.dismiss) private var dismiss
    /// 设置搜索跳入时要滚动定位并高亮的条目锚点；数秒后清除。
    @State private var highlightedAnchor: String?

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel?

    init(
        kind: CategoryDetailKind,
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil,
        highlightAnchor: String? = nil
    ) {
        self.kind = kind
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
        self.settingsViewModel = settingsViewModel
        _highlightedAnchor = State(initialValue: highlightAnchor)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 固定居中标题头（不随滚动，防上划叠字越界）。
            AppSettingsHeader(title: kind.title) {
                AppGlassRoundButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: LS("common.back")
                ) {
                    dismiss()
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        CategoryDetailContentView(
                            kind: kind,
                            certificateService: certificateService,
                            accountViewModel: accountViewModel,
                            configuration: configuration,
                            settingsViewModel: settingsViewModel
                        )
                    }
                    .padding(
                        .init(top: 4, leading: 16, bottom: 28, trailing: 16)
                    )
                }
                .settingsHighlightAnchor(highlightedAnchor)
                .onAppear {
                    // 搜索跳入：等转场与首帧布局后滚动到条目并
                    // 高亮，数秒后淡出（锚点不存在时 scrollTo
                    // 无操作，不假装定位成功）。
                    guard let anchor = highlightedAnchor else { return }
                    Task { @MainActor in
                        try? await Task.sleep(
                            nanoseconds: 350_000_000
                        )
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(anchor, anchor: .center)
                        }
                        try? await Task.sleep(
                            nanoseconds: 3_000_000_000
                        )
                        highlightedAnchor = nil
                    }
                }
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// 设置详情内容（不含导航头）：详情页与设置总览单行内联共用。
struct CategoryDetailContentView: View {
    let kind: CategoryDetailKind
    @Environment(\.permissionCenter) private var permissionCenter
    @StateObject private var viewModel: CategoryDetailViewModel
    @State private var diagnosticsHidden = false
    @Environment(\.scenePhase) private var scenePhase
    /// 定位授权状态（CLLocationManager 静态 API 直读，不依赖保活运行类）：
    /// 进页与回前台时刷新，供定位模式的授权提示使用。
    @State private var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel

    init(
        kind: CategoryDetailKind,
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil
    ) {
        self.kind = kind
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
        // DI 未注入时的回落（预览 / 测试）：同配置组装子页 VM，
        // 动作仍走真实服务，不填假数据。
        self.settingsViewModel = settingsViewModel ?? SettingsDetailViewModel(
            configuration: configuration,
            pairingFileStore: PairingFileStore(configuration: configuration),
            loopbackProvider: MinimuxerLoopbackProvider(
                configuration: configuration
            ),
            certificateService: certificateService
        )
        _viewModel = StateObject(
            wrappedValue: CategoryDetailViewModel(configuration: configuration)
        )
    }

    var body: some View {
        content
            .navigationDestination(isPresented: $viewModel.showHistory) {
                HistoryView()
            }
            .task {
                viewModel.permissionCenter = permissionCenter
                if kind == .account {
                    await viewModel.loadAccount(
                        certificateService: certificateService
                    )
                    await accountViewModel?.refresh()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .multi: multiContent
        case .jit: jitContent
        case .silent: silentContent
        case .appearance: appearanceContent
        case .keepalive: keepaliveContent
        case .storage: storageContent
        case .dev: devContent
        case .account: accountContent
        case .cert: certContent
        case .renew: renewContent
        case .connection: connectionContent
        case .cache: cacheContent
        case .beta: betaContent
        case .diag: diagContent
        }
    }

    /// 导航行（chevron + 真页）。
    private func navRow<Destination: View>(
        _ title: String,
        anchorKey: String? = nil,
        showsDivider: Bool = true,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            AppListRow(
                title: title, anchorKey: anchorKey,
                showsDivider: showsDivider
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: 侧载 › 证书（证书相关三处合并至此，容器侧无证书入口）

    private var certContent: some View {
        Group {
            if certificateService != nil {
                CertManagementSection(
                    certificateService: certificateService,
                    accountViewModel: accountViewModel
                )
                .settingsSearchAnchor("cat.cert.list")
            } else {
                AppFootnote(LS("cat.cert.gate.note"))
            }
            AppGroupCard {
                if let accountViewModel {
                    AppListRow(
                        title: SignInFieldLogic.localizedOrFallback(
                            key: "cat.account.certificates.reload",
                            localized: LS("cat.account.certificates.reload"),
                            fallback: "Reload Certificate"
                        ),
                        anchorKey: "cat.account.certificates.reload",
                        style: .link,
                        trailing: .none,
                        isDisabled: accountViewModel.isSyncingCertificate,
                        isBusy: accountViewModel.isSyncingCertificate,
                        showsDivider: true
                    ) {
                        Task { await accountViewModel.reloadCertificate() }
                    }
                }
                AppListRow(
                    title: LS("cat.dev.export.cert"),
                    anchorKey: "cat.dev.export.cert",
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isExportingCertificate,
                    isBusy: viewModel.isExportingCertificate,
                    showsDivider: true
                ) {
                    Task {
                        await viewModel.exportActiveCertificate(
                            certificateService: certificateService
                        )
                    }
                }
                navRow(LS("cat.advanced.profiles"), anchorKey: "cat.advanced.profiles") {
                    ProfilesManagementView(viewModel: settingsViewModel)
                }
                navRow(LS("cat.advanced.devportal"), anchorKey: "cat.advanced.devportal", showsDivider: false) {
                    DeveloperPortalView(
                        viewModel: settingsViewModel,
                        accountViewModel: accountViewModel
                    )
                }
            }
            .padding(.top, 12)
            if let message = accountViewModel?.certificateStatusMessage {
                AppFootnote(message)
            }
            if let shareURL = viewModel.devShareURL {
                AppGroupCard {
                    ShareLink(item: shareURL) {
                        AppListRow(
                            title: LS("settings.common.share"),
                            anchorKey: "settings.common.share",
                            style: .link,
                            trailing: .none
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 12)
            }
            if let devMessage = viewModel.devMessage {
                AppFootnote(devMessage)
            }
            AppGroupCard {
                AppListRow(
                    title: LS("cat.cert.no.sign.new"),
                    anchorKey: "cat.cert.no.sign.new",
                    trailing: .toggle(viewModel.boolBinding(\.lcDontSignApp)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.account.cert.banner"),
                    anchorKey: "cat.account.cert.banner",
                    trailing: .toggle(
                        viewModel.boolBinding(\.showCertificateExpiryBanner)
                    )
                )
            }
            .padding(.top, 12)
            AppFootnote(LS("cat.cert.footnote"))
            AppFootnote(LS("cat.account.cert.banner.footnote"))
        }
    }

    // MARK: 侧载 › 续签 · 刷新（续签通知 + 自动刷新合并，通知只留一份）

    /// 随包带的快捷指令文件（Resources/，文件系统同步组自动
    /// 打包）：点按经 ShareLink 分享到快捷指令 App 导入。
    /// 任一文件缺失时对应行不显示，绝不给一个打不开的入口。
    private var autoRenewShortcutURL: URL? {
        Bundle.main.url(forResource: "LiveStoreAutoRenew", withExtension: "shortcut")
    }

    private var turnOffDataShortcutURL: URL? {
        Bundle.main.url(forResource: "TurnOffData", withExtension: "shortcut")
    }

    private var turnOnDataShortcutURL: URL? {
        Bundle.main.url(forResource: "TurnOnData", withExtension: "shortcut")
    }

    private var renewContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.renew.auto"),
                    anchorKey: "cat.renew.auto",
                    trailing: .toggle(viewModel.boolBinding(\.lcAutoRefreshEnabled)),
                    showsDivider: true
                )
                // 剩余天数阈值（唯一触发条件）：打开 App 时任一
                // 应用剩余严格小于本值才续签。
                AppListRow(
                    title: LS("cat.renew.remaining.threshold"),
                    anchorKey: "cat.renew.remaining.threshold",
                    trailing: .stepper(
                        viewModel.intBinding(
                            \.lcAutoRefreshRemainingThresholdDays
                        ),
                        1 ... 6,
                        LS("common.unit.day")
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.background"),
                    anchorKey: "cat.autorefresh.background",
                    trailing: .toggle(
                        viewModel.boolBinding(\.isBackgroundRefreshEnabled)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.disable.idle"),
                    anchorKey: "cat.autorefresh.disable.idle",
                    trailing: .toggle(
                        viewModel.boolBinding(\.disableIdleTimeoutDuringRefresh)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.cellular.jump"),
                    anchorKey: "cat.autorefresh.cellular.jump",
                    trailing: .toggle(
                        viewModel.boolBinding(\.isCellularRefreshEnabled)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.auto.loopback"),
                    anchorKey: "cat.autorefresh.auto.loopback",
                    trailing: .toggle(
                        viewModel.boolBinding(\.isAutoLoopbackEnabled)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.auto.loopback.finish"),
                    anchorKey: "cat.autorefresh.auto.loopback.finish",
                    trailing: .segmented(
                        [
                            LS("cat.autorefresh.auto.loopback.finish.close"),
                            LS("cat.autorefresh.auto.loopback.finish.proxy"),
                        ],
                        viewModel.autoLoopbackFinishActionBinding
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.autorefresh.siri"),
                    anchorKey: "cat.autorefresh.siri",
                    style: .textOnly,
                    trailing: .none
                )
            }
            AppGroupCard {
                SettingsFieldRow(
                    label: LS("settings.custom.turnoff.name"),
                    anchorKey: "settings.custom.turnoff.name",
                    text: viewModel.stringBinding(\.turnOffDataShortcutName)
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.custom.turnon.name"),
                    anchorKey: "settings.custom.turnon.name",
                    text: viewModel.stringBinding(\.turnOnDataShortcutName)
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.custom.loopback.on.name"),
                    anchorKey: "settings.custom.loopback.on.name",
                    text: viewModel.stringBinding(\.loopbackOnShortcutName)
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.custom.loopback.off.name"),
                    anchorKey: "settings.custom.loopback.off.name",
                    text: viewModel.stringBinding(\.loopbackOffShortcutName)
                )
                Divider().padding(.leading, 14)
                SettingsFieldRow(
                    label: LS("settings.custom.proxy.on.name"),
                    anchorKey: "settings.custom.proxy.on.name",
                    text: viewModel.stringBinding(\.proxyOnShortcutName)
                )
            }
            .padding(.top, 12)
            // 导入快捷指令（srv 2026-12-11）：点按分享到快捷
            // 指令 App 导入——自动续签（已去团队名 ID）与
            // 两个数据开关。文件缺失时对应行不显示。
            AppSectionTitle(
                LS("settings.shortcut.import.title"),
                centered: true
            )
            .settingsSearchAnchor("settings.shortcut.import.title")
            AppGroupCard {
                if let autoRenewShortcutURL {
                    ShareLink(item: autoRenewShortcutURL) {
                        AppListRow(
                            title: LS("settings.shortcut.import.auto"),
                            anchorKey: "settings.shortcut.import.auto",
                            style: .link,
                            trailing: .chevron,
                            showsDivider: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                if let turnOffDataShortcutURL {
                    ShareLink(item: turnOffDataShortcutURL) {
                        AppListRow(
                            title: LS("settings.shortcut.import.turnoff"),
                            anchorKey: "settings.shortcut.import.turnoff",
                            style: .link,
                            trailing: .chevron,
                            showsDivider: true
                        )
                    }
                    .buttonStyle(.plain)
                }
                if let turnOnDataShortcutURL {
                    ShareLink(item: turnOnDataShortcutURL) {
                        AppListRow(
                            title: LS("settings.shortcut.import.turnon"),
                            anchorKey: "settings.shortcut.import.turnon",
                            style: .link,
                            trailing: .chevron,
                            showsDivider: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 12)
            // 个人证书安装与快捷指令兼容说明（srv 2026-12-11）：
            // 签名后 application-identifier 可能变化，快捷指令
            // 认不出原先绑定的续签 App Intent 动作。搭建说明
            // 已删，只留这条。P8-049：长文案默认收起、点按展开。
            TeamIDNoteDisclosure()
            AppFootnote(LS("settings.custom.autosaved"))
            AppGroupCard {
                AppListRow(
                    title: LS("cat.renew.notification.enabled"),
                    anchorKey: "cat.renew.notification.enabled",
                    trailing: .toggle(viewModel.notificationEnabledBinding),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.renew.notification.mode"),
                    anchorKey: "cat.renew.notification.mode",
                    trailing: .segmented(
                        [
                            LS("cat.renew.notification.mode.all"),
                            LS("cat.renew.notification.mode.failures"),
                        ],
                        viewModel.notificationModeBinding
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.renew.notification.installSuccess"),
                    anchorKey: "cat.renew.notification.installSuccess",
                    trailing: .toggle(viewModel.installSuccessNotificationBinding),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.renew.clear.notifications"),
                    anchorKey: "cat.renew.clear.notifications",
                    style: .link,
                    trailing: .none,
                    isDisabled: settingsViewModel.isBusy,
                    isBusy: settingsViewModel.busyActionID
                        == .clearNotifications
                ) {
                    Task { await settingsViewModel.clearAllNotifications() }
                }
            }
            .padding(.top, 12)
            SettingsFeedbackRow(
                viewModel: settingsViewModel, actions: [.clearNotifications]
            )
            AppGroupCard {
                AppListRow(
                    title: LS("cat.advanced.history"),
                    anchorKey: "cat.advanced.history",
                    trailing: .chevron
                ) {
                    viewModel.showHistory = true
                }
            }
            .padding(.top, 12)
            AppFootnote(LS("cat.autorefresh.cellular.jump.footnote"))
            AppFootnote(LS("cat.autorefresh.siri.detail"))
            AppFootnote(LS("cat.renew.gate.note"))
            AppFootnote(LS("cat.renew.footnote"))
        }
    }

    // MARK: 容器 › 多任务

    private var multiContent: some View {
        Group {
            AppGroupCard {
                navRow(LS("cat.multi.multiple"), anchorKey: "cat.multi.multiple") {
                    MultipleInstancesView(configuration: configuration)
                }
                AppListRow(
                    title: LS("cat.multi.mode"),
                    anchorKey: "cat.multi.mode",
                    trailing: .segmented(
                        [
                            LS("cat.multi.mode.virtual"),
                            LS("cat.multi.mode.native"),
                        ],
                        viewModel.multitaskModeBinding
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.launch.multitask"),
                    anchorKey: "cat.multi.launch.multitask",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcLaunchInMultitaskMode)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.launch.maximized"),
                    anchorKey: "cat.multi.launch.maximized",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcLaunchMultitaskMaximized)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.single.app.stage"),
                    anchorKey: "cat.multi.single.app.stage",
                    trailing: .toggle(viewModel.boolBinding(\.lcMaxOneAppOnStage)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.hide.window.bar"),
                    anchorKey: "cat.multi.hide.window.bar",
                    trailing: .toggle(viewModel.boolBinding(\.lcHideWindowBar)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.auto.end.pip"),
                    anchorKey: "cat.multi.auto.end.pip",
                    trailing: .toggle(viewModel.boolBinding(\.lcAutoEndPiP)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.skip.terminated"),
                    anchorKey: "cat.multi.skip.terminated",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcSkipTerminatedScreen)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.restart.terminated"),
                    anchorKey: "cat.multi.restart.terminated",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcRestartTerminatedApp)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.bottom.window.bar"),
                    anchorKey: "cat.multi.bottom.window.bar",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcMultitaskBottomWindowBar)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.redirect.url"),
                    anchorKey: "cat.multi.redirect.url",
                    trailing: .toggle(viewModel.boolBinding(\.lcRedirectURLToHost)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.dock.width"),
                    anchorKey: "cat.multi.dock.width",
                    trailing: .slider(
                        viewModel.doubleBinding(\.lcDockWidth),
                        40 ... 160,
                        "\(Int(configuration.lcDockWidth))px"
                    ),
                    showsDivider: true
                )
                navRow(LS("cat.multi.breathing.color"), anchorKey: "cat.multi.breathing.color") {
                    BreathingLightColorView(configuration: configuration)
                }
                navRow(LS("cat.multi.tutorial"), anchorKey: "cat.multi.tutorial") {
                    MultitaskTutorialView()
                }
                navRow(LS("cat.multi.gesture.tutorial"), anchorKey: "cat.multi.gesture.tutorial", showsDivider: false) {
                    MultitaskTutorialView()
                }
            }
            AppFootnote(LS("cat.multi.footnote"))
        }
    }

    // MARK: 容器 › JIT（工具 + SideJITServer + 忽略 JIT + 免 JIT 诊断四处合并）

    private var jitContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.jit.tool"),
                    anchorKey: "cat.jit.tool",
                    trailing: .value(
                        jitToolOptions.first { $0.rawValue == configuration.lcJITEnablerType }?.name
                            ?? jitToolOptions.first?.name ?? ""
                    )
                )
            }
            AppFootnote(LS("cat.jit.footnote"))
            AppSectionTitle(LS("cat.jit.available.tools"), centered: true)
                .settingsSearchAnchor("cat.jit.available.tools")
            AppGroupCard {
                ForEach(jitToolOptions, id: \.rawValue) { option in
                    AppListRow(
                        title: option.name,
                        trailing: .check(configuration.lcJITEnablerType == option.rawValue),
                        showsDivider: option.rawValue != jitToolOptions.last?.rawValue
                    ) {
                        viewModel.selectJITTool(option.rawValue)
                    }
                }
            }
            AppSectionTitle(LS("cat.jit.servers"), centered: true)
                .settingsSearchAnchor("cat.jit.servers")
            if configuration.lcSideJITServerAddress.isEmpty {
                AppEmptyState(
                    title: LS("cat.jit.servers.empty.title"),
                    detail: LS("cat.jit.servers.empty.detail")
                )
            } else {
                AppGroupCard {
                    navRow(configuration.lcSideJITServerAddress, showsDivider: false) {
                        SideJITServerView(configuration: configuration)
                    }
                }
            }
            AppGroupCard {
                navRow(LS("cat.advanced.sidejitserver"), anchorKey: "cat.advanced.sidejitserver") {
                    SideJITServerView(configuration: configuration)
                }
                AppListRow(
                    title: LS("cat.dev.ignore.jit"),
                    anchorKey: "cat.dev.ignore.jit",
                    trailing: .toggle(viewModel.boolBinding(\.lcIgnoreJITOnLaunch)),
                    showsDivider: true
                )
                navRow(LS("cat.cert.jitless.diagnose"), anchorKey: "cat.cert.jitless.diagnose", showsDivider: false) {
                    JITLessDiagnoseView(
                        certificateService: certificateService,
                        configuration: configuration
                    )
                }
            }
            .padding(.top, 12)
        }
    }

    /// JIT 工具名（rawValue 顺序与 JITEnabler 一致，专有名称不本地化）。
    /// 可选的 JIT 方式（rawValue 与显示名）；已取消的 `.sideStore` 不在其中，
    /// 故勾选按 rawValue 而非数组下标写回（旧表按下标写回会错位）。
    private var jitToolOptions: [(rawValue: Int, name: String)] {
        JITEnabler.allCases
            .filter { $0 != .sideStore }
            .map { ($0.rawValue, $0.displayName) }
    }

    // MARK: 容器 › 外观

    private var appearanceContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.appearance.dynamic.colors"),
                    anchorKey: "cat.appearance.dynamic.colors",
                    trailing: .toggle(viewModel.boolBinding(\.dynamicColors)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.appearance.dark.mode.icon"),
                    anchorKey: "cat.appearance.dark.mode.icon",
                    trailing: .toggle(viewModel.boolBinding(\.darkModeIcon)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.appearance.icon.border"),
                    anchorKey: "cat.appearance.icon.border",
                    trailing: .toggle(viewModel.boolBinding(\.lcFrameShortcutIcons))
                )
            }
            AppFootnote(LS("cat.appearance.footnote"))
        }
    }

    // MARK: 容器 › 静默切换

    private var silentContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.silent.switch.app"),
                    anchorKey: "cat.silent.switch.app",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcSwitchAppWithoutAsking)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.silent.open.links"),
                    anchorKey: "cat.silent.open.links",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcOpenWebPageWithoutAsking)
                    )
                )
            }
            AppFootnote(LS("cat.silent.footnote"))
        }
    }

    /// 定位授权状态刷新（静态 API 直读）。
    private func refreshLocationAuthorization() {
        locationAuthorizationStatus = CLLocationManager.authorizationStatus()
    }

    /// 当前后台模式名（行值显示；非法值按音频处理）。
    private var backgroundServiceModeName: String {
        configuration.backgroundServiceMode == "location"
            ? LS("settings.custom.background.mode.location")
            : LS("settings.custom.background.mode.audio")
    }

    /// 当前后台模式一句话说明（只显示选中模式那一行）。
    private var backgroundServiceModeNote: String {
        configuration.backgroundServiceMode == "location"
            ? LS("settings.custom.background.mode.note.location")
            : LS("settings.custom.background.mode.note.audio")
    }

    // MARK: 容器 › 后台保活（原多任务小节 + 原用户自定义两行合并）

    private var keepaliveContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.multi.keepalive.enabled"),
                    anchorKey: "cat.multi.keepalive.enabled",
                    trailing: .toggle(viewModel.boolBinding(\.lcKeepAliveEnabled)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.keepalive.limit"),
                    anchorKey: "cat.multi.keepalive.limit",
                    trailing: .stepper(
                        viewModel.intBinding(\.lcKeepAliveLimitMinutes),
                        0 ... 240,
                        LS("common.unit.minute")
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.keepalive.watchdog"),
                    anchorKey: "cat.multi.keepalive.watchdog",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcKeepAliveWatchdogEnabled)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.multi.keepalive.log"),
                    anchorKey: "cat.multi.keepalive.log",
                    trailing: .toggle(viewModel.boolBinding(\.lcKeepAliveLogEnabled))
                )
            }
            if configuration.lcKeepAliveLimitMinutes == 0 {
                AppFootnote(LS("common.unlimited"))
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.custom.background.service"),
                    anchorKey: "settings.custom.background.service",
                    trailing: .toggle(
                        viewModel.boolBinding(\.isBackgroundServiceEnabled)
                    ),
                    showsDivider: true
                )
                Menu {
                    Picker(selection: viewModel.backgroundServiceModeBinding) {
                        Text(LS("settings.custom.background.mode.audio"))
                            .tag("audio")
                        Text(LS("settings.custom.background.mode.location"))
                            .tag("location")
                    } label: {
                        Text(LS("settings.custom.background.mode"))
                    }
                    .pickerStyle(.inline)
                } label: {
                    AppListRow(
                        title: LS("settings.custom.background.mode"),
                        anchorKey: "settings.custom.background.mode",
                        trailing: .valuePicker(backgroundServiceModeName)
                    )
                }
            }
            .padding(.top, 12)
            .onAppear { refreshLocationAuthorization() }
            .onChange(of: scenePhase) { _, newPhase in
                // 从系统设置回前台时刷新授权状态（改成“始终”后
                // 回来即更新提示，不用重进页面）。
                if newPhase == .active { refreshLocationAuthorization() }
            }
            AppFootnote(backgroundServiceModeNote)
            if configuration.backgroundServiceMode == "location"
                && locationAuthorizationStatus != .authorizedAlways {
                // 定位模式缺“始终”权限只提示，不静默回退音频：
                // 保活运行类自行决定行为，设置页不替用户改模式。
                AppFootnote(
                    LS("settings.custom.background.mode.location.permission")
                )
            }
            AppFootnote(LS("settings.custom.background.footnote"))
        }
    }

    // MARK: 容器 › 存储 · 数据

    private var storageContent: some View {
        Group {
            AppGroupCard {
                navRow(LS("cat.storage.manage"), anchorKey: "cat.storage.manage") {
                    StorageManagementView(viewModel: settingsViewModel)
                }
                navRow(LS("cat.storage.data.manage"), anchorKey: "cat.storage.data.manage") {
                    DataManagementView(viewModel: settingsViewModel)
                }
                NavigationLink(
                    destination: EmulatorSelectionView(configuration: configuration)
                ) {
                    AppListRow(
                        title: LS("cat.storage.emulator"),
                        anchorKey: "cat.storage.emulator",
                        trailing: .valuePicker(
                            configuration.lcSelected32BitEmulator.isEmpty
                                ? LS("common.automatic")
                                : configuration.lcSelected32BitEmulator
                        )
                    )
                }
                .buttonStyle(.plain)
            }
            AppGroupCard {
                navRow(LS("cat.tech.error.log"), anchorKey: "cat.tech.error.log", showsDivider: false) {
                    ErrorLogView(viewModel: settingsViewModel)
                }
            }
            .padding(.top, 12)
            AppFootnote(LS("cat.storage.footnote"))
        }
    }

    // MARK: 容器 › 开发者（导出证书移至侧载 › 证书）

    private var devContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.dev.load.module"),
                    anchorKey: "cat.dev.load.module",
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    viewModel.showModuleImporter = true
                }
                AppListRow(
                    title: LS("cat.dev.load.tweaks.self"),
                    anchorKey: "cat.dev.load.tweaks.self",
                    trailing: .toggle(viewModel.boolBinding(\.lcLoadTweaksToSelf)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.dev.keep.selected"),
                    anchorKey: "cat.dev.keep.selected",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcKeepSelectedWhenQuit)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.dev.wait.debugger"),
                    anchorKey: "cat.dev.wait.debugger",
                    trailing: .toggle(viewModel.boolBinding(\.lcWaitForDebugger)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.dev.share.private"),
                    anchorKey: "cat.dev.share.private",
                    trailing: .toggle(
                        viewModel.boolBinding(\.lcSharePrivateDataWithLiveProcess)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.dev.disable.watchdog"),
                    anchorKey: "cat.dev.disable.watchdog",
                    trailing: .toggle(viewModel.boolBinding(\.bkNoWatchdogs)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.dev.export.dyld"),
                    anchorKey: "cat.dev.export.dyld",
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    viewModel.exportDyld()
                }
                AppListRow(
                    title: LS("cat.dev.export.bundle"),
                    anchorKey: "cat.dev.export.bundle",
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    viewModel.exportMainBundle()
                }
                AppListRow(
                    title: LS("cat.dev.reset.symbols"),
                    anchorKey: "cat.dev.reset.symbols",
                    style: .link,
                    trailing: .none,
                    showsDivider: true
                ) {
                    viewModel.resetSymbolOffsets()
                }
                AppListRow(
                    title: LS("cat.dev.show.flex"),
                    anchorKey: "cat.dev.show.flex",
                    style: .link,
                    trailing: .none,
                    isDisabled: !viewModel.isFLEXAvailable
                ) {
                    viewModel.showFLEX()
                }
            }
            if let shareURL = viewModel.devShareURL {
                AppGroupCard {
                    ShareLink(item: shareURL) {
                        AppListRow(
                            title: LS("settings.common.share"),
                            anchorKey: "settings.common.share",
                            style: .link,
                            trailing: .none
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 12)
            }
            if let devMessage = viewModel.devMessage {
                AppFootnote(devMessage)
            }
            AppFootnote(LS("cat.dev.gate.note"))
        }
        .fileImporter(
            isPresented: $viewModel.showModuleImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.importModule(from: url)
                }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    viewModel.devMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: 侧载 › 账户（+ 登出保留 Anisette 两行，原用户自定义；
    // 安装询问 / 证书横幅移至侧载 › 证书，已导入证书计数重复项删除）

    private var accountContent: some View {
        Group {
            if let accountViewModel {
                AccountSectionView(
                    viewModel: accountViewModel,
                    onSignedIn: {
                        Task {
                            await viewModel.loadAccount(
                                certificateService: certificateService
                            )
                        }
                    }
                )
            } else if let teamID = viewModel.accountTeamID {
                AppGroupCard {
                    AppListRow(
                        title: LS("cat.account.team"),
                        anchorKey: "cat.account.team",
                        style: .keyValue,
                        trailing: .value(teamID)
                    )
                }
                AppFootnote(LS("cat.account.gate.note"))
            } else {
                AppEmptyState(
                    title: LS("cat.account.empty.title"),
                    detail: LS("cat.account.empty.detail")
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.custom.keep.anisette.data"),
                    anchorKey: "settings.custom.keep.anisette.data",
                    trailing: .toggle(
                        viewModel.boolBinding(\.keepAnisetteDataAfterLogout)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.keep.anisette.headers"),
                    anchorKey: "settings.custom.keep.anisette.headers",
                    trailing: .toggle(
                        viewModel.boolBinding(\.keepAnisetteHeadersAfterLogout)
                    )
                )
            }
            .padding(.top, 12)
        }
    }

    // MARK: 侧载 › 连接 · 配对（原高级连接项 + 原用户自定义连接项
    // + 原技术健康检查 / 错误日志）

    private var connectionContent: some View {
        Group {
            AppGroupCard {
                navRow(LS("cat.advanced.connection"), anchorKey: "cat.advanced.connection") {
                    SettingsSubpageScaffold(title: LS("cat.advanced.connection")) {
                        LoopbackConfigView()
                    }
                }
                navRow(LS("cat.advanced.mdns"), anchorKey: "cat.advanced.mdns") {
                    MDNSDiscoveryView(viewModel: settingsViewModel)
                }
                navRow(LS("cat.advanced.pairing"), anchorKey: "cat.advanced.pairing") {
                    PairingFileManagementView(viewModel: settingsViewModel)
                }
                navRow(LS("cat.advanced.anisette"), anchorKey: "cat.advanced.anisette", showsDivider: false) {
                    AnisetteServerView(
                        viewModel: settingsViewModel,
                        configuration: configuration
                    )
                }
            }
            AppGroupCard {
                AppListRow(
                    title: LS("settings.custom.local.vpn"),
                    anchorKey: "settings.custom.local.vpn",
                    trailing: .toggle(viewModel.boolBinding(\.useLocalVPN)),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.pairing.protocol"),
                    anchorKey: "settings.custom.pairing.protocol",
                    trailing: .segmented(
                        [LS("settings.custom.pairing.auto"), "rppairing", "lockdown"],
                        viewModel.pairingProtocolBinding
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("settings.custom.backend"),
                    anchorKey: "settings.custom.backend",
                    trailing: .segmented(
                        ["idevice", "libimobiledevice"],
                        viewModel.gatewayBackendBinding
                    )
                )
            }
            .padding(.top, 12)
        }
    }

    // MARK: 侧载 › 缓存 · 备份（原技术存储浏览器 / 清除缓存 + 原高级备份）

    private var cacheContent: some View {
        Group {
            AppGroupCard {
                navRow(LS("cat.tech.storage.browser"), anchorKey: "cat.tech.storage.browser") {
                    StorageBrowserView(root: settingsViewModel.storageBrowserRoot)
                }
                AppListRow(
                    title: LS("cat.tech.clear.cache"),
                    anchorKey: "cat.tech.clear.cache",
                    style: .link,
                    trailing: .none,
                    isDisabled: settingsViewModel.isBusy,
                    isBusy: settingsViewModel.busyActionID == .clearCache,
                    showsDivider: true
                ) {
                    Task {
                        let freed = await settingsViewModel.clearCache()
                        viewModel.devMessage = LS("settings.tech.cache.cleared")
                            .replacingOccurrences(
                                of: "%@", with: settingsByteText(freed)
                            )
                    }
                }
                navRow(LS("cat.advanced.backup"), anchorKey: "cat.advanced.backup", showsDivider: false) {
                    BackupRestoreView(viewModel: settingsViewModel)
                }
            }
            if let devMessage = viewModel.devMessage {
                AppFootnote(devMessage)
            }
            AppFootnote(LS("cat.tech.footnote"))
        }
    }

    // MARK: 侧载 › 更新

    private var betaContent: some View {
        Group {
            AppGroupCard {
                AppListRow(
                    title: LS("cat.beta.enabled"),
                    anchorKey: "cat.beta.enabled",
                    trailing: .toggle(
                        viewModel.boolBinding(\.isBetaUpdatesEnabled)
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("cat.beta.channel.nightly"),
                    anchorKey: "cat.beta.channel.nightly",
                    trailing: .check(
                        configuration.betaUdpatesTrack == "nightly"
                    ),
                    showsDivider: true
                ) {
                    viewModel.selectBetaChannel("nightly")
                }
                AppListRow(
                    title: LS("cat.beta.channel.stable"),
                    anchorKey: "cat.beta.channel.stable",
                    trailing: .check(
                        configuration.betaUdpatesTrack == "stable"
                    )
                ) {
                    viewModel.selectBetaChannel("stable")
                }
            }
            AppFootnote(LS("cat.beta.footnote"))
        }
    }


    // MARK: 诊断（隐藏，解锁后显示）

    private var diagContent: some View {
        Group {
            AppGroupCard {
                navRow(LS("cat.diag.dev.options"), anchorKey: "cat.diag.dev.options") {
                    DeveloperOptionsView(
                        viewModel: settingsViewModel,
                        configuration: configuration
                    )
                }
                navRow(LS("cat.diag.experimental"), anchorKey: "cat.diag.experimental") {
                    ExperimentalFeaturesView(viewModel: settingsViewModel)
                }
                AppListRow(
                    title: LS("settings.diag.hide"),
                    anchorKey: "settings.diag.hide",
                    style: .link,
                    trailing: .none,
                    isDisabled: diagnosticsHidden
                ) {
                    configuration.diagnosticsUnlocked = false
                    diagnosticsHidden = true
                    viewModel.objectWillChange.send()
                }
            }
            SettingsActionStatusRow(
                message: diagnosticsHidden
                    ? LS("settings.diag.hidden.done") : nil
            )
            AppFootnote(LS("cat.diag.footnote"))
        }
    }
}

// MARK: - 个人证书兼容说明折叠行（P8-049）
//
// 续签 · 通知页的个人证书兼容说明是多段长文案，默认全文展开太占屏，
// 故默认收起、点按展开。标题取自文案首行，正文为其余段落，拼接后与
// 原文案（settings.shortcut.teamid.note，中英）一字不差——只改呈现
// 方式，不动 xcstrings 条目。项目里尚无 DisclosureGroup 用法，用
// 系统 DisclosureGroup（默认收起），不引新依赖；标题用设置正文字
// 体，chevron 用三级文字色，与 AppListRow 的 chevron 一致。
private struct TeamIDNoteDisclosure: View {
    /// 文案首段（标题行）与剩余段落：按首个空行切分。
    private var note: String { LS("settings.shortcut.teamid.note") }

    private var title: String {
        note.components(separatedBy: "\n\n").first ?? note
    }

    private var bodyText: String {
        note.components(separatedBy: "\n\n").dropFirst().joined(separator: "\n\n")
    }

    var body: some View {
        // 防御：文案若只剩一段（无空行），退回原先的全文脚注。
        if bodyText.isEmpty {
            AppFootnote(note)
        } else {
            DisclosureGroup {
                AppFootnote(bodyText)
            } label: {
                Text(title)
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                    .multilineTextAlignment(.leading)
            }
            .tint(AppColors.tertiaryLabel)
            .padding(.init(top: 8, leading: 4, bottom: 0, trailing: 4))
        }
    }
}

// MARK: - 证书管理（设置 · 证书分类的真实接线，Wave 6）
//
// 证书列表 / 导入 / 设为活动 / 删除 / 刷新均接证书服务；
// 导入 .p12 时弹出密码框（SecureField），密码只在本次导入调用期间持有，
// 不做任何持久化。删除只删活动证书，且须经确认框确认。
// 证书服务不可用时本组件不被渲染（见 certContent），不填演示数据。

final class CertManagementViewModel: ObservableObject {
    /// 本地证书列表（真实值）。
    @Published var certificates: [CertificateRecord] = []
    /// 是否正在加载列表。
    @Published var isLoading: Bool = false
    /// 正在执行的动作（行内 spinner，P8-013）：
    /// load / import / delete / setActive:<证书ID>。
    @Published var busyAction: String? = nil
    /// 最近一次动作的完成反馈（卡片旁就近显示，P8-013）；
    /// 失败仍走既有 alert。
    @Published var statusMessage: String? = nil
    /// 操作失败时的真实错误说明；nil 表示未失败。
    @Published var errorMessage: String? = nil
    /// 是否展示失败弹窗。
    @Published var showError: Bool = false
    /// 是否展示文件选择器（导入 .p12）。
    @Published var showImporter: Bool = false
    /// 待输入密码的证书文件；非 nil 时弹出密码框。
    @Published var passwordPromptURL: URL? = nil
    /// 用户输入的 .p12 密码（仅本次导入调用期间持有，不持久化）。
    @Published var certPassword: String = ""
    /// 待删除的证书（活动证书）；非 nil 时弹出删除确认框。
    @Published var certToDelete: CertificateRecord? = nil

    /// 当前活动证书；nil 表示无活动证书。
    var activeCertificate: CertificateRecord? {
        certificates.first(where: { $0.isActive })
    }

    /// 刷新证书列表。
    @MainActor
    func load(certificateService: (any CertificateService)?) async {
        await load(
            certificateService: certificateService,
            action: "load",
            successMessage: nil
        )
    }

    private func load(
        certificateService: (any CertificateService)?,
        action: String,
        successMessage: String?
    ) async {
        guard let certificateService else { return }
        isLoading = true
        busyAction = action
        do {
            certificates = try await certificateService.listCertificates()
            if let successMessage { statusMessage = successMessage }
        } catch {
            fail(with: error)
        }
        isLoading = false
        busyAction = nil
    }

    /// 把一张证书设为活动证书，成功后重读列表。
    @MainActor
    func setActive(
        certificateID: String,
        certificateService: (any CertificateService)?
    ) async {
        guard let certificateService else { return }
        isLoading = true
        busyAction = "setActive:\(certificateID)"
        statusMessage = nil
        do {
            try await certificateService.setActiveCertificate(certificateID: certificateID)
            await load(
                certificateService: certificateService,
                action: "setActive:\(certificateID)",
                successMessage: LS("cert.active.done")
            )
        } catch {
            isLoading = false
            busyAction = nil
            fail(with: error)
        }
    }

    /// 导入一张证书（.p12 解析 / 保存 / 设为活动证书），成功后重读列表。
    ///
    /// `password` 为空串时传 nil（只尝试空密码，与旧行为一致）。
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
        isLoading = true
        busyAction = "import"
        statusMessage = nil
        do {
            _ = try await certificateService.importCertificate(
                from: fileURL,
                password: password?.isEmpty == true ? nil : password
            )
            await load(
                certificateService: certificateService,
                action: "import",
                successMessage: LS("cert.import.done")
            )
        } catch {
            isLoading = false
            busyAction = nil
            fail(with: error)
        }
    }

    /// 从已登录的 Apple ID 获取证书（与登录自动同步、账户
    /// 页重新加载共用后端 syncCertificateFromPortal：本机
    /// 已有可用证书时沿用不重复申请，无可用证书时经门户
    /// 为当前团队申请新证、存 Keychain 并设为活动；未登录
    /// 时后端明确报 sessionRequired，不伪造成功）。
    /// 门户已有证书的私钥不在本机、无法直接加载，故走申请新证
    /// 这一条真实路径（达上限时后端如实报错）。
    @MainActor
    func loadFromAppleID(certificateService: (any CertificateService)?) async {
        guard let certificateService else { return }
        isLoading = true
        busyAction = "generate"
        statusMessage = nil
        do {
            let outcome = try await certificateService
                .syncCertificateFromPortal(expectedTeamIdentifier: nil)
            await load(
                certificateService: certificateService,
                action: "generate",
                successMessage: AccountViewModel.statusMessage(for: outcome)
            )
        } catch {
            isLoading = false
            busyAction = nil
            fail(with: error)
        }
    }

    /// 删除活动证书，成功后重读列表。删到无可用证书且
    /// 已登录时自动获取新证书（P8-027），不让用户再去
    /// 手动获取；自动获取未成功（未登录 / 会话过期 /
    /// 退避 / 同步失败）如实弹窗区分，不静默留 0 张。
    @MainActor
    func deleteActive(
        certificateService: (any CertificateService)?,
        accountViewModel: AccountViewModel? = nil
    ) async {
        guard let certificateService, let active = activeCertificate else { return }
        isLoading = true
        busyAction = "delete"
        statusMessage = nil
        do {
            try await certificateService.deleteCertificate(certificateID: active.id)
            certToDelete = nil
            if let accountViewModel {
                let result = await accountViewModel
                    .ensureCertificateIfNeeded(trigger: .certificateDeleted)
                await load(
                    certificateService: certificateService,
                    action: "delete",
                    successMessage: LS("cert.delete.done")
                )
                // 仍无可用活动证书时把真实原因呈现出来
                // （已自动获取成功则列表已有新证，不弹窗）。
                if certificates.first(where: \.isActive) == nil,
                   let message = result.failureMessage {
                    errorMessage = message
                    showError = true
                }
            } else {
                await load(
                    certificateService: certificateService,
                    action: "delete",
                    successMessage: LS("cert.delete.done")
                )
            }
        } catch {
            isLoading = false
            busyAction = nil
            fail(with: error)
        }
    }

    private func fail(with error: Error) {
        // 证书管理弹窗错误统一出口：记 error 日志后呈现
        // （P8-023；此前只弹窗不记日志）。
        UnifiedLogger.shared.error(error, context: "证书管理操作失败", category: .signing)
        errorMessage = error.localizedDescription
        showError = true
    }
}

struct CertManagementSection: View {
    @StateObject private var viewModel = CertManagementViewModel()

    private let certificateService: (any CertificateService)?
    /// 账户 VM（P8-027 删证书后自动获取）；未注入时不触发。
    private let accountViewModel: AccountViewModel?

    init(
        certificateService: (any CertificateService)?,
        accountViewModel: AccountViewModel? = nil
    ) {
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
    }

    var body: some View {
        Group {
            if viewModel.isLoading && viewModel.certificates.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if viewModel.certificates.isEmpty {
                AppEmptyState(
                    title: LS("cert.empty.title"),
                    detail: LS("cert.empty.detail")
                )
                AppFootnote(SignInFieldLogic.localizedOrFallback(
                    key: "cat.account.certificates.none",
                    localized: LS("cat.account.certificates.none"),
                    fallback: "No certificate on this device. Portal certificates cannot be loaded directly because their private keys are not here; after signing in, Reload Certificate requests a new one for the current team and makes it active."
                ))
            } else {
                AppGroupCard {
                    ForEach(Array(viewModel.certificates.enumerated()), id: \.element.id) { index, cert in
                        AppListRow(
                            title: cert.name ?? cert.id,
                            subtitle: expiryText(for: cert),
                            trailing: .check(cert.isActive),
                            isDisabled: viewModel.isLoading,
                            isBusy: viewModel.busyAction
                                == "setActive:\(cert.id)",
                            showsDivider: index < viewModel.certificates.count - 1
                        ) {
                            Task {
                                await viewModel.setActive(
                                    certificateID: cert.id,
                                    certificateService: certificateService
                                )
                            }
                        }
                    }
                }
            }
            AppGroupCard {
                AppListRow(
                    title: LS("cert.generate.title"),
                    anchorKey: "cert.generate.title",
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isLoading,
                    isBusy: viewModel.busyAction == "generate",
                    showsDivider: true
                ) {
                    Task {
                        await viewModel.loadFromAppleID(
                            certificateService: certificateService
                        )
                    }
                }
                AppListRow(
                    title: LS("cert.import.title"),
                    anchorKey: "cert.import.title",
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isLoading,
                    isBusy: viewModel.busyAction == "import",
                    showsDivider: true
                ) {
                    viewModel.showImporter = true
                }
                AppListRow(
                    title: LS("cert.list.refresh"),
                    anchorKey: "cert.list.refresh",
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isLoading,
                    isBusy: viewModel.busyAction == "load",
                    showsDivider: true
                ) {
                    Task {
                        await viewModel.load(certificateService: certificateService)
                    }
                }
                AppListRow(
                    title: LS("cat.cert.delete"),
                    anchorKey: "cat.cert.delete",
                    style: .danger,
                    trailing: .none,
                    isDisabled: viewModel.activeCertificate == nil
                        || viewModel.isLoading,
                    isBusy: viewModel.busyAction == "delete"
                ) {
                    viewModel.certToDelete = viewModel.activeCertificate
                }
            }
            .padding(.top, 12)
            if !viewModel.certificates.isEmpty,
               viewModel.activeCertificate == nil {
                AppFootnote(SignInFieldLogic.localizedOrFallback(
                    key: "cat.account.certificates.noActive",
                    localized: LS("cat.account.certificates.noActive"),
                    fallback: "Certificates exist on this device but none is active. Reload Certificate activates a usable one or requests a new one."
                ))
            }
            SettingsActionStatusRow(message: viewModel.statusMessage)
            AppFootnote(
                LS("cert.list.count").replacingOccurrences(of: "%lld", with: "\(viewModel.certificates.count)")
            )
        }
        .task {
            await viewModel.load(certificateService: certificateService)
        }
        .fileImporter(
            isPresented: $viewModel.showImporter,
            allowedContentTypes: [UTType(filenameExtension: "p12") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                viewModel.certPassword = ""
                viewModel.passwordPromptURL = url
            case .failure(let error):
                UnifiedLogger.shared.error(error, context: "证书文件选择失败", category: .signing)
                viewModel.errorMessage = error.localizedDescription
                viewModel.showError = true
            }
        }
        .alert(
            LS("cert.import.password.title"),
            isPresented: Binding(
                get: { viewModel.passwordPromptURL != nil },
                set: { if !$0 { viewModel.passwordPromptURL = nil } }
            ),
            presenting: viewModel.passwordPromptURL
        ) { fileURL in
            SecureField(LS("cert.import.password.placeholder"), text: $viewModel.certPassword)
            Button(LS("cert.import.password.import")) {
                let password = viewModel.certPassword
                viewModel.certPassword = ""
                viewModel.passwordPromptURL = nil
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
        } message: { _ in
            Text(LS("cert.import.password.message"))
        }
        .appConfirmationDialog(
            title: LS("cert.delete.confirm.title"),
            isPresented: Binding(
                get: { viewModel.certToDelete != nil },
                set: { if !$0 { viewModel.certToDelete = nil } }
            ),
            message: LS("cert.delete.confirm.message"),
            actions: [
                AppAlertAction(title: LS("cert.delete.confirm.button"), role: .destructive) {
                    Task {
                        await viewModel.deleteActive(
                            certificateService: certificateService,
                            accountViewModel: accountViewModel
                        )
                    }
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    viewModel.certToDelete = nil
                },
            ]
        )
        .appAlert(
            title: LS("cert.error.title"),
            isPresented: $viewModel.showError,
            message: viewModel.errorMessage
        )
    }

    /// 证书行副标题：真实到期日（已过期 / 无到期日均如实展示）。
    private func expiryText(for cert: CertificateRecord) -> String? {
        guard let expiry = cert.expiryDate else { return LS("cert.row.no.expiry") }
        if expiry <= Date() { return LS("cert.row.expired") }
        return LS("cert.row.expiry").replacingOccurrences(
            of: "%@",
            with: expiry.formatted(date: .abbreviated, time: .omitted)
        )
    }
}

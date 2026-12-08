import SwiftUI
import UniformTypeIdentifiers

// MARK: - CategoryDetailView（设置详情，动态单屏，15 分类）
//
// 原型：SCREEN_INVENTORY Screen 4（cat-detail）。
// 原型用同一个 <section> 动态换标题 + 换内容（JS CATS 表驱动），
// 不是 15 个独立屏；Phase 1 保持单屏动态渲染，15 分类的内容边界
// 以 SCREEN_INVENTORY §4 为准。
// 通用结构：圆形毛玻璃返回按钮（‹）+ 分类标题 20/700；
// 返回目标为设置页——按真实导航栈回退（dismiss），不写死目标。
// 导航（NAVIGATION_MAP #25–#27）：技术 → 健康检查；
// 高级 → 查看刷新记录；返回圆按钮 → 设置。
//
// 本地 ViewModel（仅占位 UI 态）：各开关本地状态、步进器值、
// 滑杆值、分段选择、JIT 选择。开关的持久化与联动待 Phase 2+ 接线，
// 默认值取自原型（见各分类注释）。
// 死端行（SCREEN_INVENTORY 附表）：去掉 chevron 并标注 Pending，
// 不保留“有箭头、无反应”的行；危险/链接动作行（删除证书、退出登录等）
// 在 Phase 1 为禁用态 + 门控说明（确认流程待 Phase 2+ 用 AppSheet 包装实现）。

enum CategoryDetailKind: String, CaseIterable {
    case cert
    case renew
    case multi
    case jit
    case appearance
    case silent
    case storage
    case dev
    case account
    case autorefresh
    case tech
    case beta
    case advanced
    case diag
    case connection

    static let containerKinds: [CategoryDetailKind] = [
        .cert, .renew, .multi, .jit, .appearance, .silent, .storage, .dev,
    ]
    static let signingKinds: [CategoryDetailKind] = [
        .account, .autorefresh, .tech, .beta, .advanced, .diag, .connection,
    ]

    /// 详情页设置行数（Phase 7 Wave 2 核实 15 分类；不含脚注 /
    /// 分区标题 / 空态，动态内容取最少行数）：
    /// 证书 ≥5（证书列表动态 + 导入/刷新/删除 + 诊断 + 开关）、
    /// 续签 3、多任务 16、JIT 8（选择器 + 7 勾选）、外观 3、
    /// 静默 2、存储 3、开发者 11、账户 ≥7（登录态动态 + D-11 开关）、
    /// 自动刷新 3、技术 4、Beta 2、高级 11、诊断 2、回环 ≥7。
    /// 当前无单行子分类；行数变化时同步更新本表，内联判定
    /// 自动生效。
    var settingRowCount: Int {
        switch self {
        case .cert: return 5
        case .renew: return 3
        case .multi: return 16
        case .jit: return 8
        case .appearance: return 3
        case .silent: return 2
        case .storage: return 3
        case .dev: return 11
        case .account: return 7
        case .autorefresh: return 3
        case .tech: return 4
        case .beta: return 2
        case .advanced: return 11
        case .diag: return 2
        case .connection: return 7
        }
    }

    /// 单行子分类在设置总览直接内联渲染，不进详情页。
    var isSingleRowInline: Bool { settingRowCount == 1 }

    var title: String {
        switch self {
        case .cert: return LS("cat.cert.title")
        case .renew: return LS("cat.renew.title")
        case .multi: return LS("cat.multi.title")
        case .jit: return LS("cat.jit.title")
        case .appearance: return LS("cat.appearance.title")
        case .silent: return LS("cat.silent.title")
        case .storage: return LS("cat.storage.title")
        case .dev: return LS("cat.dev.title")
        case .account: return LS("cat.account.title")
        case .autorefresh: return LS("cat.autorefresh.title")
        case .tech: return LS("cat.tech.title")
        case .beta: return LS("cat.beta.title")
        case .advanced: return LS("cat.advanced.title")
        case .diag: return LS("cat.diag.title")
        case .connection: return LS("cat.connection.title")
        }
    }

    var systemImage: String {
        switch self {
        case .cert: return "doc.badge.gearshape"
        case .renew: return "bell.fill"
        case .multi: return "square.stack.3d.up.fill"
        case .jit: return "bolt.fill"
        case .appearance: return "paintpalette.fill"
        case .silent: return "arrow.left.arrow.right"
        case .storage: return "internaldrive.fill"
        case .dev: return "hammer.fill"
        case .account: return "person.crop.circle.fill"
        case .autorefresh: return "arrow.clockwise.circle.fill"
        case .tech: return "wrench.fill"
        case .beta: return "flask.fill"
        case .advanced: return "gearshape.2.fill"
        case .diag: return "stethoscope"
        case .connection: return "cable.connector"
        }
    }

    /// 子分类图标底色（UI_SPECIFICATION §3.5）。
    var iconColor: Color {
        switch self {
        case .cert, .jit, .storage, .dev: return Color(.systemGray)
        case .renew: return AppColors.danger
        case .multi: return AppColors.success
        case .appearance: return Color(red: 0.686, green: 0.322, blue: 0.871)
        case .silent: return AppColors.warning
        case .account: return Color(red: 0.039, green: 0.518, blue: 1.0)
        case .autorefresh: return AppColors.success
        case .tech: return Color(.systemGray)
        case .beta: return AppColors.warning
        case .advanced: return Color(red: 0.369, green: 0.361, blue: 0.902)
        case .diag: return AppColors.danger
        case .connection: return AppColors.success
        }
    }
}

final class CategoryDetailViewModel: ObservableObject {
    @Published var toggles: [String: Bool] = [
        // 默认值取自原型 SCREEN_INVENTORY §4。
        "renew.auto": true,
        "cert.noSignNew": false,
        "multi.launchMultitask": false,
        "multi.launchMaximized": false,
        "multi.singleAppStage": false,
        "multi.hideWindowBar": false,
        "multi.autoEndPiP": false,
        "multi.skipTerminated": false,
        "multi.restartTerminated": false,
        "multi.bottomWindowBar": false,
        "multi.redirectURL": false,
        "appearance.dynamicColors": true,
        "appearance.darkModeIcon": false,
        "appearance.iconBorder": false,
        "silent.switchApp": false,
        "silent.openLinksInCurrent": false,
        "dev.ignoreJIT": false,
        "dev.keepSelectedOnQuit": false,
        "dev.waitDebugger": false,
        "dev.sharePrivateData": false,
        "dev.disableWatchdog": false,
        "dev.showFlex": false,
        "autorefresh.background": true,
        "autorefresh.disableIdleTimeout": true,
        "beta.enabled": true,
    ]
    @Published var renewIntervalDays: Int = 6
    @Published var dockWidth: Double = 0.4
    @Published var multitaskMode: Int = 0
    @Published var jitSelection: Int = 0
    @Published var showHealth: Bool = false
    @Published var showHistory: Bool = false
    /// 账户页真实数据：团队 ID（无团队信息时为 nil）与已导入证书数
    ///（nil = 证书服务未接线或尚未查询）。
    @Published var accountTeamID: String? = nil
    @Published var accountCertCount: Int? = nil

    func binding(_ key: String, defaultValue: Bool = false) -> Binding<Bool> {
        Binding(
            get: { self.toggles[key] ?? defaultValue },
            set: { self.toggles[key] = $0 }
        )
    }

    /// 加载账户页数据：已导入证书数与团队 ID（真实值，无数据时不填）。
    ///
    /// 证书服务未接线时直接返回，账户页保持空态。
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
}

struct CategoryDetailView: View {
    let kind: CategoryDetailKind
    @Environment(\.dismiss) private var dismiss

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration

    /// 创建设置详情视图。证书服务为可选注入，供证书页与账户页
    /// 使用；未注入时相关页显示真实空态。账户 ViewModel 供账户页
    /// 登录 / 登出 / 切团队（Wave 1b）；`configuration` 供
    /// D-11 开关真绑定（Wave 3）。
    init(
        kind: CategoryDetailKind,
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.kind = kind
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(kind.title)
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                CategoryDetailContentView(
                    kind: kind,
                    certificateService: certificateService,
                    accountViewModel: accountViewModel,
                    configuration: configuration
                )
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// 设置详情内容（不含导航头）：详情页与设置总览单行内联共用
/// 同一渲染（Phase 7 Wave 2 单行子分类内联判定）。开关状态由
/// 本视图的 ViewModel 持有，两处呈现互不共享本地态（与每次
/// 进详情页新建一致；真开关绑定 Configuration 在 Wave 4）。
struct CategoryDetailContentView: View {
    let kind: CategoryDetailKind
    @StateObject private var viewModel = CategoryDetailViewModel()
    /// D-11「安装时询问目标」开关（真绑定 Configuration，
    /// Wave 3；本页其余开关仍为本地态，Wave 4 全绑）。
    @State private var promptInstallTarget: Bool

    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration

    init(
        kind: CategoryDetailKind,
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.kind = kind
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
        _promptInstallTarget = State(initialValue: configuration.promptInstallTarget)
    }

    var body: some View {
        content
            .navigationDestination(isPresented: $viewModel.showHealth) {
                HealthView()
            }
            .navigationDestination(isPresented: $viewModel.showHistory) {
                HistoryView()
            }
            .task {
                if kind == .account {
                    await viewModel.loadAccount(certificateService: certificateService)
                    await accountViewModel?.refresh()
                }
            }
    }

    // MARK: - 各分类内容（边界以 SCREEN_INVENTORY §4 为准）

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .cert: certContent
        case .renew: renewContent
        case .multi: multiContent
        case .jit: jitContent
        case .appearance: appearanceContent
        case .silent: silentContent
        case .storage: storageContent
        case .dev: devContent
        case .account: accountContent
        case .autorefresh: autorefreshContent
        case .tech: techContent
        case .beta: betaContent
        case .advanced: advancedContent
        case .diag: diagContent
        case .connection: connectionContent
        }
    }

    // MARK: 4.1 证书
    //
    // 真实接线（Wave 6）：证书列表 / 导入 / 设为活动 / 删除 / 刷新均接
    // 证书服务（`CertManagementSection`）；证书服务未接线时保留原 disabled
    // 行 + 门控说明，不填演示数据。“不签名新App”开关与免 JIT 诊断行
    // 保持原样（前者为本地 UI 态，后者无服务）。

    private var certContent: some View {
        Group {
            if certificateService != nil {
                CertManagementSection(certificateService: certificateService)
            } else {
                AppGroupCard {
                    AppListRow(title: LS("cat.cert.delete"), style: .danger, trailing: .none, isDisabled: true, showsDivider: true)
                    AppListRow(title: LS("cat.cert.jitless.diagnose"), trailing: .none, pending: true, showsDivider: true)
                    AppListRow(title: LS("cat.cert.no.sign.new"), trailing: .toggle(viewModel.binding("cert.noSignNew")))
                }
                AppFootnote(LS("cat.cert.gate.note"))
            }
            if certificateService != nil {
                AppGroupCard {
                    AppListRow(title: LS("cat.cert.jitless.diagnose"), trailing: .none, pending: true, showsDivider: true)
                    AppListRow(title: LS("cat.cert.no.sign.new"), trailing: .toggle(viewModel.binding("cert.noSignNew")))
                }
                .padding(.top, 12)
            }
            AppFootnote(LS("cat.cert.footnote"))
        }
    }

    // MARK: 4.2 续签通知

    private var renewContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.renew.auto"), trailing: .toggle(viewModel.binding("renew.auto")), showsDivider: true)
                AppListRow(title: LS("cat.renew.interval"), trailing: .stepper($viewModel.renewIntervalDays, 1 ... 30, LS("common.unit.day")), showsDivider: true)
                AppListRow(title: LS("cat.renew.clear.notifications"), style: .link, trailing: .none, isDisabled: true)
            }
            AppFootnote(LS("cat.renew.gate.note"))
            AppFootnote(LS("cat.renew.footnote"))
        }
    }

    // MARK: 4.3 多任务（行数最多、控件种类最全）

    private var multiContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.multi.multiple"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.multi.mode"), trailing: .segmented([LS("cat.multi.mode.virtual"), LS("cat.multi.mode.native")], $viewModel.multitaskMode), showsDivider: true)
                AppListRow(title: LS("cat.multi.launch.multitask"), trailing: .toggle(viewModel.binding("multi.launchMultitask")), showsDivider: true)
                AppListRow(title: LS("cat.multi.launch.maximized"), trailing: .toggle(viewModel.binding("multi.launchMaximized")), showsDivider: true)
                AppListRow(title: LS("cat.multi.single.app.stage"), trailing: .toggle(viewModel.binding("multi.singleAppStage")), showsDivider: true)
                AppListRow(title: LS("cat.multi.hide.window.bar"), trailing: .toggle(viewModel.binding("multi.hideWindowBar")), showsDivider: true)
                AppListRow(title: LS("cat.multi.auto.end.pip"), trailing: .toggle(viewModel.binding("multi.autoEndPiP")), showsDivider: true)
                AppListRow(title: LS("cat.multi.skip.terminated"), trailing: .toggle(viewModel.binding("multi.skipTerminated")), showsDivider: true)
                AppListRow(title: LS("cat.multi.restart.terminated"), trailing: .toggle(viewModel.binding("multi.restartTerminated")), showsDivider: true)
                AppListRow(title: LS("cat.multi.bottom.window.bar"), trailing: .toggle(viewModel.binding("multi.bottomWindowBar")), showsDivider: true)
                AppListRow(title: LS("cat.multi.redirect.url"), trailing: .toggle(viewModel.binding("multi.redirectURL")), showsDivider: true)
                AppListRow(title: LS("cat.multi.dock.width"), trailing: .slider($viewModel.dockWidth, 0.2 ... 1.0, "\(Int(viewModel.dockWidth * 100))%"), showsDivider: true)
                AppListRow(title: LS("cat.multi.breathing.color"), trailing: .colorDot(Color(red: 0.039, green: 0.518, blue: 1.0)), pending: true, showsDivider: true)
                AppListRow(title: LS("cat.multi.tutorial"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.multi.gesture.tutorial"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.multi.keepalive"), trailing: .none, pending: true)
            }
            AppFootnote(LS("cat.multi.footnote"))
        }
    }

    // MARK: 4.4 JIT

    private var jitContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.jit.tool"), trailing: .valuePicker(jitToolNames[viewModel.jitSelection]), pending: true)
            }
            AppFootnote(LS("cat.jit.footnote"))
            AppSectionTitle(LS("cat.jit.available.tools"))
            AppGroupCard {
                ForEach(Array(jitToolNames.enumerated()), id: \.offset) { index, name in
                    AppListRow(title: name, trailing: .check(viewModel.jitSelection == index), showsDivider: index < jitToolNames.count - 1) {
                        viewModel.jitSelection = index
                    }
                }
            }
            AppSectionTitle(LS("cat.jit.servers"))
            AppEmptyState(
                title: LS("cat.jit.servers.empty.title"),
                detail: LS("cat.jit.servers.empty.detail"),
                featureRef: "FEATURE_INVENTORY §5 · JIT 启用方式选择"
            )
        }
    }

    /// JIT 工具名（原型 §4.4 勾选表，专有名称，不本地化）。
    private var jitToolNames: [String] {
        [
            "SideJITServer/JITStreamer 2.0",
            "StikDebug",
            "JitStreamer-EB (Relaunch)",
            "StikDebug (Another LiveStore/Multitask)",
            "LiveStore",
            "StosDebug",
            "StosDebug (Another LiveStore/Multitask)",
        ]
    }

    // MARK: 4.5 外观

    private var appearanceContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.appearance.dynamic.colors"), trailing: .toggle(viewModel.binding("appearance.dynamicColors")), showsDivider: true)
                AppListRow(title: LS("cat.appearance.dark.mode.icon"), trailing: .toggle(viewModel.binding("appearance.darkModeIcon")), showsDivider: true)
                AppListRow(title: LS("cat.appearance.icon.border"), trailing: .toggle(viewModel.binding("appearance.iconBorder")))
            }
            AppFootnote(LS("cat.appearance.footnote"))
        }
    }

    // MARK: 4.6 静默切换

    private var silentContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.silent.switch.app"), trailing: .toggle(viewModel.binding("silent.switchApp")), showsDivider: true)
                AppListRow(title: LS("cat.silent.open.links"), trailing: .toggle(viewModel.binding("silent.openLinksInCurrent")))
            }
            AppFootnote(LS("cat.silent.footnote"))
        }
    }

    // MARK: 4.7 存储与数据

    private var storageContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.storage.manage"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.storage.data.manage"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.storage.emulator"), trailing: .valuePicker(LS("common.automatic")), pending: true)
            }
            AppFootnote(LS("cat.storage.footnote"))
        }
    }

    // MARK: 4.8 开发者

    private var devContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.dev.load.module"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.dev.ignore.jit"), trailing: .toggle(viewModel.binding("dev.ignoreJIT")), showsDivider: true)
                AppListRow(title: LS("cat.dev.keep.selected"), trailing: .toggle(viewModel.binding("dev.keepSelectedOnQuit")), showsDivider: true)
                AppListRow(title: LS("cat.dev.wait.debugger"), trailing: .toggle(viewModel.binding("dev.waitDebugger")), showsDivider: true)
                AppListRow(title: LS("cat.dev.share.private"), trailing: .toggle(viewModel.binding("dev.sharePrivateData")), showsDivider: true)
                AppListRow(title: LS("cat.dev.disable.watchdog"), trailing: .toggle(viewModel.binding("dev.disableWatchdog")), showsDivider: true)
                AppListRow(title: LS("cat.dev.export.cert"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.dev.export.dyld"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.dev.export.bundle"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.dev.reset.symbols"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.dev.show.flex"), trailing: .toggle(viewModel.binding("dev.showFlex")))
            }
            AppFootnote(LS("cat.dev.gate.note"))
        }
    }

    // MARK: 4.9 账户（第 10 逻辑屏；账户信息为业务数据，不填演示值）
    //
    // 真实接线（Wave 1b）：AccountViewModel 快照驱动（AccountSectionView）——
    // 未登录显示登录行，已登录显示名称 + 邮箱 + 团队，多团队可切换，
    // 退出登录走确认框；ViewModel 未注入时保持空态 + 禁用行。

    private var accountContent: some View {
        Group {
            if let accountViewModel {
                AccountSectionView(
                    viewModel: accountViewModel,
                    certCount: viewModel.accountCertCount,
                    onSignedIn: {
                        Task { await viewModel.loadAccount(certificateService: certificateService) }
                    }
                )
            } else if let certCount = viewModel.accountCertCount {
                AppGroupCard {
                    AppListRow(
                        title: LS("cat.account.team"),
                        style: .keyValue,
                        trailing: .value(viewModel.accountTeamID ?? "—"),
                        showsDivider: true
                    )
                    AppListRow(
                        title: LS("cat.account.certificates"),
                        style: .keyValue,
                        trailing: .value(LS("cert.list.count").replacingOccurrences(of: "%lld", with: "\(certCount)"))
                    )
                }
                AppGroupCard {
                    AppListRow(title: LS("cat.account.signout"), style: .danger, trailing: .none, isDisabled: true)
                }
                .padding(.top, 12)
                AppFootnote(LS("cat.account.gate.note"))
            } else {
                AppEmptyState(
                    title: LS("cat.account.empty.title"),
                    detail: LS("cat.account.empty.detail"),
                    featureRef: "FEATURE_INVENTORY §1 · 账号状态行（名称/团队/邮箱/类型）与账号验证提示"
                )
            }
            // D-11 安装目标询问开关（签名设置，Wave 3 真绑定）：
            // 关时文件 / 链接 / 深链安装直达容器；开且活动侧载
            // <3 时弹选择，≥3 直达容器。
            AppGroupCard {
                AppListRow(
                    title: LS("cat.account.prompt.install.target"),
                    trailing: .toggle(Binding(
                        get: { promptInstallTarget },
                        set: {
                            promptInstallTarget = $0
                            configuration.promptInstallTarget = $0
                        }
                    ))
                )
            }
            .padding(.top, 12)
            AppFootnote(LS("cat.account.prompt.install.target.footnote"))
        }
    }

    // MARK: 4.10 自动刷新

    private var autorefreshContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.autorefresh.background"), trailing: .toggle(viewModel.binding("autorefresh.background")), showsDivider: true)
                AppListRow(title: LS("cat.autorefresh.disable.idle"), trailing: .toggle(viewModel.binding("autorefresh.disableIdleTimeout")), showsDivider: true)
                AppListRow(title: LS("cat.autorefresh.siri"), style: .textOnly, trailing: .none, pending: true)
            }
            AppFootnote(LS("cat.autorefresh.footnote"))
        }
    }

    // MARK: 4.11 技术

    private var techContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.tech.health"), trailing: .chevron, showsDivider: true) {
                    viewModel.showHealth = true
                }
                AppListRow(title: LS("cat.tech.error.log"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.tech.storage.browser"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.tech.clear.cache"), style: .textOnly, trailing: .none, pending: true)
            }
            AppFootnote(LS("cat.tech.footnote"))
        }
    }

    // MARK: 4.12 Beta 测试

    private var betaContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.beta.enabled"), trailing: .toggle(viewModel.binding("beta.enabled")), showsDivider: true)
                AppListRow(title: LS("cat.beta.channel"), trailing: .valuePicker(LS("cat.beta.channel.nightly")), pending: true)
            }
            AppFootnote(LS("cat.beta.footnote"))
        }
    }

    // MARK: 4.13 高级

    private var advancedContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.advanced.history"), trailing: .chevron, showsDivider: true) {
                    viewModel.showHistory = true
                }
                ForEach(Array(advancedDeadEndRows.enumerated()), id: \.offset) { index, row in
                    AppListRow(title: row, trailing: .none, pending: true, showsDivider: index < advancedDeadEndRows.count - 1)
                }
            }
            AppFootnote(LS("cat.advanced.footnote"))
        }
    }

    /// 高级死端行（原型 §4.13：除“查看刷新记录”外均为死端；连接配置、
    /// Anisette、配对文件等是蜂窝续签关键入口，原型里只有行标题，无下一级页面）。
    private var advancedDeadEndRows: [String] {
        [
            LS("cat.advanced.sidejitserver"),
            LS("cat.advanced.pairing"),
            LS("cat.advanced.anisette"),
            LS("cat.advanced.connection"),
            LS("cat.advanced.mdns"),
            LS("cat.advanced.devportal"),
            LS("cat.advanced.profiles"),
            LS("cat.advanced.certmgmt"),
            LS("cat.advanced.backup"),
            LS("cat.advanced.custom"),
        ]
    }

    // MARK: 4.14 诊断

    private var diagContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.diag.dev.options"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.diag.experimental"), trailing: .none, pending: true)
            }
            AppFootnote(LS("cat.diag.footnote"))
        }
    }

    // MARK: 4.15 回环连接（最小可用配置入口，Phase 4，P1-2）
    //
    // 回环 IP 编辑 + 就绪探针结果显示 + 错误文案；完整设置页仍留 Phase 7。
    // 内容在 `LoopbackConfigView`，ViewModel 经 environmentObject 注入。

    private var connectionContent: some View {
        LoopbackConfigView()
    }
}

// MARK: - 证书管理（设置 · 证书分类的真实接线，Wave 6）
//
// 证书列表 / 导入 / 设为活动 / 删除 / 刷新均接证书服务；
// 导入 .p12 时弹出密码框（SecureField），密码只在本次导入调用期间持有，
// 不做任何持久化。删除只删活动证书，且须经确认框确认。
// 证书服务未接线时本组件不被渲染（见 certContent），不填演示数据。

final class CertManagementViewModel: ObservableObject {
    /// 本地证书列表（真实值）。
    @Published var certificates: [CertificateRecord] = []
    /// 是否正在加载列表。
    @Published var isLoading: Bool = false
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
        guard let certificateService else { return }
        isLoading = true
        do {
            certificates = try await certificateService.listCertificates()
        } catch {
            fail(with: error)
        }
        isLoading = false
    }

    /// 把一张证书设为活动证书，成功后重读列表。
    @MainActor
    func setActive(
        certificateID: String,
        certificateService: (any CertificateService)?
    ) async {
        guard let certificateService else { return }
        do {
            try await certificateService.setActiveCertificate(certificateID: certificateID)
            await load(certificateService: certificateService)
        } catch {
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
        do {
            _ = try await certificateService.importCertificate(
                from: fileURL,
                password: password?.isEmpty == true ? nil : password
            )
            await load(certificateService: certificateService)
        } catch {
            fail(with: error)
        }
    }

    /// 删除活动证书，成功后重读列表。
    @MainActor
    func deleteActive(certificateService: (any CertificateService)?) async {
        guard let certificateService, let active = activeCertificate else { return }
        do {
            try await certificateService.deleteCertificate(certificateID: active.id)
            certToDelete = nil
            await load(certificateService: certificateService)
        } catch {
            fail(with: error)
        }
    }

    private func fail(with error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }
}

struct CertManagementSection: View {
    @StateObject private var viewModel = CertManagementViewModel()

    private let certificateService: (any CertificateService)?

    init(certificateService: (any CertificateService)?) {
        self.certificateService = certificateService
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
            } else {
                AppGroupCard {
                    ForEach(Array(viewModel.certificates.enumerated()), id: \.element.id) { index, cert in
                        AppListRow(
                            title: cert.name ?? cert.id,
                            subtitle: expiryText(for: cert),
                            trailing: .check(cert.isActive),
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
                AppListRow(title: LS("cert.import.title"), style: .link, trailing: .none, showsDivider: true) {
                    viewModel.showImporter = true
                }
                AppListRow(title: LS("cert.list.refresh"), style: .link, trailing: .none, showsDivider: true) {
                    Task {
                        await viewModel.load(certificateService: certificateService)
                    }
                }
                AppListRow(
                    title: LS("cat.cert.delete"),
                    style: .danger,
                    trailing: .none,
                    isDisabled: viewModel.activeCertificate == nil
                ) {
                    viewModel.certToDelete = viewModel.activeCertificate
                }
            }
            .padding(.top, 12)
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
                        await viewModel.deleteActive(certificateService: certificateService)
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

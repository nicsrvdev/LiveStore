import SwiftUI

// MARK: - CategoryDetailView（设置详情，动态单屏，14 分类）
//
// 原型：SCREEN_INVENTORY Screen 4（cat-detail）。
// 原型用同一个 <section> 动态换标题 + 换内容（JS CATS 表驱动），
// 不是 14 个独立屏；Phase 1 保持单屏动态渲染，14 分类的内容边界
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

    static let containerKinds: [CategoryDetailKind] = [
        .cert, .renew, .multi, .jit, .appearance, .silent, .storage, .dev,
    ]
    static let signingKinds: [CategoryDetailKind] = [
        .account, .autorefresh, .tech, .beta, .advanced, .diag,
    ]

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

    func binding(_ key: String, defaultValue: Bool = false) -> Binding<Bool> {
        Binding(
            get: { self.toggles[key] ?? defaultValue },
            set: { self.toggles[key] = $0 }
        )
    }
}

struct CategoryDetailView: View {
    let kind: CategoryDetailKind
    @StateObject private var viewModel = CategoryDetailViewModel()
    @Environment(\.dismiss) private var dismiss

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
                content
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $viewModel.showHealth) {
            HealthView()
        }
        .navigationDestination(isPresented: $viewModel.showHistory) {
            HistoryView()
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
        }
    }

    // MARK: 4.1 证书

    private var certContent: some View {
        Group {
            AppGroupCard {
                AppListRow(title: LS("cat.cert.delete"), style: .danger, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.cert.refresh"), style: .link, trailing: .none, isDisabled: true, showsDivider: true)
                AppListRow(title: LS("cat.cert.jitless.diagnose"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.cert.no.sign.new"), trailing: .toggle(viewModel.binding("cert.noSignNew")))
            }
            AppFootnote(LS("cat.cert.gate.note"))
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

    // MARK: 4.9 账户（第 10 逻辑屏；账户信息为业务数据，Phase 1 不填演示值）

    private var accountContent: some View {
        Group {
            AppEmptyState(
                title: LS("cat.account.empty.title"),
                detail: LS("cat.account.empty.detail"),
                featureRef: "FEATURE_INVENTORY §1 · 账号状态行（名称/团队/邮箱/类型）与账号验证提示"
            )
            AppGroupCard {
                AppListRow(title: LS("cat.account.verify"), trailing: .none, pending: true, showsDivider: true)
                AppListRow(title: LS("cat.account.signout"), style: .danger, trailing: .none, isDisabled: true)
            }
            .padding(.top, 12)
            AppFootnote(LS("cat.account.gate.note"))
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
}

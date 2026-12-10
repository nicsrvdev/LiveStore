import SwiftUI

// MARK: - HealthView（健康检查）
//
// 原型：SCREEN_INVENTORY Screen 6（health）。
// 结构：圆形返回按钮 + 标题「健康检查」；健康横幅；
// 「Core Requirements」分组（四核行 + ipsec 适用时条件行）；
// 「JIT Requirements」分组（DDI / JIT 展示行）；重新检查行；
// 脚注结论规则。
// 导航：设置 → 技术 → 健康检查整页进入（CategoryDetailView）；
// ID 签页（MyAppsView）顶部健康药丸点击下拉半屏
//（HealthStatusSheet，srv 2026-12-10 首页改版）；首页居中
// 「ID签」药丸只带呼吸灯颜色，点击进 ID 签页，不再直达本页。
// 整页与半屏共用 HealthDetailContent 一份状态详情逻辑，
// 不复制第二份；两处打开均触发一次真实检查（与原整页
// 进页行为一致），结论经 ViewModel 写入 AppState，首页 /
// ID 签页药丸同源。
// 可操作三项整行可点跳转对应设置页（srv 2026-12-10）：
// 回环端点（Ping）→ 高级 → 连接配置、JIT → JIT 设置、
// 配对文件 → 高级 → 配对文件管理；其余项无对应设置页，
// 不可点。整页在主导航栈内 push；半屏自带 NavigationStack，
// push 后返回半屏状态页，半屏本身的关闭方式不变。
//
// Phase 7 Wave 2 接线：进页触发真实健康检查（四核 verdict，
// ipsec 仅适用时计入，DDI/JIT 只展示）；横幅按 verdict 三变体
//（绿 ready / 红 actionRequired / 橙或灰 undetermined），
// 检查中各行灰色「检查中」；首次未检查不假绿。

// MARK: - 健康结论呈现（药丸颜色 / 文案 / 呼吸灯，单源）

extension HealthVerdict {
    /// 药丸圆点颜色：按真实结论四色；未评估灰色，绝不默认绿。
    var dotColor: Color {
        switch self {
        case .healthy: return AppColors.success
        case .degraded: return AppColors.warning
        case .unhealthy: return AppColors.danger
        case .unknown: return Color(.tertiaryLabel)
        }
    }

    /// 结论状态文案（无障碍朗读用）：首次检查中（尚无结论）
    /// 显示「检查中」而非「待检查」；已有结论时重检保留旧
    /// 文案，检查中由转圈指示（P8-017）。
    func statusText(isChecking: Bool) -> String {
        switch self {
        case .healthy: return LS("home.health.pill")
        case .degraded: return LS("home.health.pill.degraded")
        case .unhealthy: return LS("home.health.pill.unhealthy")
        case .unknown:
            return isChecking
                ? LS("health.status.checking")
                : LS("home.health.pill.unknown")
        }
    }
}

/// 呼吸灯圆点：同色光晕扩散淡出 + 圆点明暗缓动，颜色随
/// 健康结论（srv 2026-12-10）。系统「减弱动态效果」开启时
/// 静止显示，不呼吸。
struct BreathingHealthDot: View {
    let verdict: HealthVerdict

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBreathing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(verdict.dotColor)
                .frame(width: 8, height: 8)
                .scaleEffect(isBreathing ? 2.1 : 1)
                .opacity(isBreathing ? 0 : 0.35)
            Circle()
                .fill(verdict.dotColor)
                .frame(width: 8, height: 8)
                .scaleEffect(isBreathing ? 1 : 0.88)
                .opacity(isBreathing ? 1 : 0.6)
        }
        .frame(width: 8, height: 8)
        .animation(.easeInOut(duration: 0.3), value: verdict)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(
                .easeInOut(duration: 1.6).repeatForever(autoreverses: true)
            ) {
                isBreathing = true
            }
        }
    }
}

/// 健康状态药丸：呼吸灯圆点 + 标题，毛玻璃胶囊底。
/// 首页居中「ID签」与 ID 签页顶部「健康检查」共用同一形态；
/// 检查中以转圈替代圆点（颜色仍按当前结论，保留旧结论
/// 不闪烁、不假绿，P8-017），检查结束恢复呼吸灯。
struct HealthStatusPill: View {
    let title: String
    let verdict: HealthVerdict
    let isChecking: Bool
    /// 是否带下拉箭头（ID 签页顶部药丸提示可下拉半屏）。
    var showsChevron: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .tint(verdict.dotColor)
                    .frame(width: 8, height: 8)
            } else {
                BreathingHealthDot(verdict: verdict)
            }
            Text(title)
                .font(AppFont.pill())
                .foregroundStyle(AppColors.label)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.secondaryLabel)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.6), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
    }
}

// MARK: - 健康行跳转目标（纯映射，单测覆盖）

/// 健康状态行可跳转的设置页。回环项是 Ping 行：它探的
/// 正是连接配置里的回环端点（地址 / 端口 / 自动发现），
/// 故跳高级 → 连接配置（不跳签名设置子菜单的回环连接
/// 入口，该入口正在移除）；网络 / VPN / IPSec / DDI
/// 无对应设置页，不跳转。
enum HealthRowDestination: Equatable {
    /// 高级 → 连接配置（LoopbackConfigView）。
    case loopbackConnection
    /// JIT 设置（CategoryDetailView .jit）。
    case jitSettings
    /// 高级 → 配对文件管理（PairingFileManagementView）。
    case pairingFile

    static func destination(
        for item: HealthCheckItem
    ) -> HealthRowDestination? {
        switch item {
        case .ping: return .loopbackConnection
        case .jit: return .jitSettings
        case .pairing: return .pairingFile
        case .net, .vpn, .ipsec, .ddi: return nil
        }
    }
}

// MARK: - 健康状态详情（整页与半屏共用）

/// 状态详情内容：健康横幅 + 四核行 + JIT 行 + 错误 / 上次
/// 检查 / 脚注。整页带「重新检查」行；半屏的重新检查在
/// 顶部右上角，不重复出行。
struct HealthDetailContent: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel

    /// 是否显示内容区「重新检查」行（整页 true，半屏 false）。
    var showsRecheckRow: Bool = true

    /// 跳转目标页依赖：配置与设置子页 VM 由呈现方注入
    /// 真实实例（与设置总览进同一批页面时同源）；未注入
    /// 时按 CategoryDetailContentView 同款回落组装，动作
    /// 仍走真实服务。回环页 VM 经根视图 environmentObject
    /// 注入，push / 半屏内均继承，不在此另传。
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel

    init(
        showsRecheckRow: Bool = true,
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil
    ) {
        self.showsRecheckRow = showsRecheckRow
        self.configuration = configuration
        self.settingsViewModel = settingsViewModel
            ?? SettingsDetailViewModel(
                configuration: configuration,
                pairingFileStore: PairingFileStore(
                    configuration: configuration
                ),
                loopbackProvider: MinimuxerLoopbackProvider(
                    configuration: configuration
                )
            )
    }

    /// 核心行顺序：四核恒显，ipsec 仅在检查结果适用时出现
    ///（远程配对 / 低版本系统不适用，不占行、不拉低结论）。
    private var coreItems: [HealthCheckItem] {
        var items: [HealthCheckItem] = [.net, .vpn]
        if let ipsec = result(for: .ipsec), ipsec.isApplicable {
            items.append(.ipsec)
        }
        items.append(contentsOf: [.ping, .pairing])
        return items
    }

    private var bannerVariant: AppHealthBanner.Variant {
        switch viewModel.healthResult?.verdict {
        case .green:
            return .ready
        case .red:
            return .actionRequired
        case .orange, .grey, .none:
            return .undetermined
        }
    }

    private var bannerDetail: String? {
        if viewModel.isCheckingHealth {
            return LS("health.banner.checking.body")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppHealthBanner(variant: bannerVariant, detail: bannerDetail)
            AppSectionTitle(LS("health.section.core"))
            AppGroupCard {
                ForEach(Array(coreItems.enumerated()), id: \.element) { index, item in
                    healthRow(item: item)
                    if index < coreItems.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            AppSectionTitle(LS("health.section.jit"))
            AppGroupCard {
                healthRow(item: .ddi)
                Divider().padding(.leading, 14)
                healthRow(item: .jit)
            }
            if showsRecheckRow {
                AppGroupCard {
                    AppListRow(
                        title: LS("health.recheck"),
                        style: .link,
                        trailing: .none,
                        isDisabled: viewModel.isCheckingHealth
                    ) {
                        Task { await viewModel.runHealthCheck() }
                    }
                }
                .padding(.top, 12)
            }
            if let errorMessage = viewModel.healthErrorMessage {
                Text(errorMessage)
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.danger)
                    .padding(.top, 8)
            }
            if let checkedAt = viewModel.healthResult?.checkedAt {
                AppFootnote(
                    LS("health.last.checked").replacingOccurrences(
                        of: "%@",
                        with: checkedAt.formatted(date: .abbreviated, time: .shortened)
                    )
                )
            }
            AppFootnote(LS("health.footnote"))
        }
    }

    // MARK: - 检查行

    private func result(for item: HealthCheckItem) -> HealthCheckItemResult? {
        viewModel.healthResult?.items.first { $0.item == item }
    }

    private func title(for item: HealthCheckItem) -> String {
        switch item {
        case .net: return LS("health.core.network")
        case .vpn: return LS("health.core.vpn")
        case .ipsec: return LS("health.core.ipsec")
        case .ping: return LS("health.core.ping")
        case .pairing: return LS("health.core.pairing")
        case .ddi: return LS("health.jit.ddi")
        case .jit: return LS("health.jit.jit")
        }
    }

    /// 行状态：尚无结果且检查中显示检查中；未检查 unknown；
    /// 有结果按通过/失败/未知。P8-017 自动重检期间保留旧
    /// 行状态（横幅副文案 + 顶栏转圈指示检查中），不整页
    /// 闪回灰色；与药丸同源同语义。
    private func status(for item: HealthCheckItem) -> (AppHealthStatusText.Status, String) {
        guard let result = result(for: item) else {
            if viewModel.isCheckingHealth {
                return (.checking, LS("health.status.checking"))
            }
            return (.unknown, LS("health.status.unknown"))
        }
        if result.isUnknown || !result.isApplicable {
            return (.unknown, result.detail ?? LS("health.status.unknown"))
        }
        if result.isPassing {
            return (.ok, result.detail ?? LS("health.status.ok"))
        }
        return (.bad, result.detail ?? LS("health.status.bad"))
    }

    /// 检查行：有跳转目标的三项（回环 / JIT / 配对文件）
    /// 整行可点 push 对应设置页并带 chevron 提示；其余项
    /// 纯展示。返回由目标页自带返回按钮 pop 回本页。
    @ViewBuilder
    private func healthRow(item: HealthCheckItem) -> some View {
        if let destination = HealthRowDestination.destination(for: item) {
            NavigationLink {
                destinationView(for: destination)
            } label: {
                healthRowContent(item: item, showsChevron: true)
            }
            .buttonStyle(.plain)
        } else {
            healthRowContent(item: item, showsChevron: false)
        }
    }

    private func healthRowContent(
        item: HealthCheckItem, showsChevron: Bool
    ) -> some View {
        let rowStatus = status(for: item)
        return HStack(spacing: 10) {
            Text(title(for: item))
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
            Spacer()
            AppHealthStatusText(status: rowStatus.0, text: rowStatus.1)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
            }
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
        // 整行（含标题与状态间的空白）都是点按区。
        .contentShape(Rectangle())
    }

    /// 跳转目标页：与设置内进入同一页的构造一致（高级 →
    /// 连接配置 / 配对文件管理、JIT 分类详情）。JIT 页
    /// 只读配置与设置子页 VM，不需证书 / 账户依赖。
    @ViewBuilder
    private func destinationView(
        for destination: HealthRowDestination
    ) -> some View {
        switch destination {
        case .loopbackConnection:
            SettingsSubpageScaffold(title: LS("cat.advanced.connection")) {
                LoopbackConfigView()
            }
        case .jitSettings:
            CategoryDetailView(
                kind: .jit,
                configuration: configuration,
                settingsViewModel: settingsViewModel
            )
        case .pairingFile:
            PairingFileManagementView(viewModel: settingsViewModel)
        }
    }
}

// MARK: - 健康检查整页（设置入口）

struct HealthView: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel
    @Environment(\.dismiss) private var dismiss

    /// 三行跳转目标页依赖，呈现方注入真实实例后转发。
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel?

    init(
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil
    ) {
        self.configuration = configuration
        self.settingsViewModel = settingsViewModel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("health.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                    if viewModel.isCheckingHealth {
                        ProgressView()
                    }
                }
                .padding(.bottom, 12)
                HealthDetailContent(
                    showsRecheckRow: true,
                    configuration: configuration,
                    settingsViewModel: settingsViewModel
                )
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.runHealthCheck()
        }
    }
}

// MARK: - 健康状态半屏（ID 签页顶部药丸下拉）

/// 半屏状态详情（srv 2026-12-10）：左上角返回关闭、标题
/// 居中、右上角重新检查；内容与整页共用 HealthDetailContent。
/// 呈现方设 presentationDetents([.medium]) 且不设
/// interactiveDismissDisabled，下拉手势与点击上半屏（sheet
/// 外区域）均由系统关闭。打开即触发一次真实检查，与整页
/// 进页行为一致；检查中右上角转圈禁用、横幅副文案提示。
/// 半屏自带 NavigationStack：回环 / JIT / 配对文件三行
/// 在半屏内 push 对应设置页，目标页返回 pop 回本状态页；
/// 栈根左上角返回仍是关闭半屏（dismiss 作用于 sheet）。
struct HealthStatusSheet: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel
    @Environment(\.dismiss) private var dismiss

    /// 三行跳转目标页依赖，呈现方注入真实实例后转发。
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel?

    init(
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil
    ) {
        self.configuration = configuration
        self.settingsViewModel = settingsViewModel
    }

    var body: some View {
        NavigationStack {
            sheetContent
                .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            await viewModel.runHealthCheck()
        }
    }

    private var sheetContent: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Spacer()
                    recheckButton
                }
                Text(LS("health.title"))
                    .font(AppFont.centeredNavTitle())
                    .foregroundStyle(AppColors.label)
            }
            .padding(.init(top: 14, leading: 16, bottom: 12, trailing: 16))
            ScrollView {
                HealthDetailContent(
                    showsRecheckRow: false,
                    configuration: configuration,
                    settingsViewModel: settingsViewModel
                )
                    .padding(.init(top: 0, leading: 16, bottom: 28, trailing: 16))
            }
        }
        .background(AppColors.pageBackground)
    }

    /// 右上角重新检查：触发真检查；检查中转圈 + 禁用，
    /// 给可见反馈（srv 设置反馈口径同理）。
    private var recheckButton: some View {
        Button {
            Task { await viewModel.runHealthCheck() }
        } label: {
            HStack(spacing: 5) {
                if viewModel.isCheckingHealth {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(AppColors.accent)
                }
                Text(LS("health.recheck"))
                    .font(AppFont.pill())
                    .foregroundStyle(
                        viewModel.isCheckingHealth
                            ? AppColors.secondaryLabel
                            : AppColors.accent
                    )
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isCheckingHealth)
        .accessibilityLabel(LS("health.recheck"))
    }
}

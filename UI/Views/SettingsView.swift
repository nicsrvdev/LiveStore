import SwiftUI
import UIKit

// MARK: - SettingsView（设置）
//
// 原型：SCREEN_INVENTORY Screen 3（settings）。
// 结构：文字返回「‹ 首页」+ 大标题「设置」+ 搜索栏；
// 大类头「容器设置」（LC 图标，7 子分类）+ 大类头「侧载设置」
//（SS 图标，6 子分类，诊断解锁时多一行）；「权限」区；
//「关于 LiveStore」行 + 版本行。
// 导航（NAVIGATION_MAP #9–#24）：文字返回 → 首页（真实导航栈回退）；
// 子分类行 → 设置详情（CategoryDetailView，动态单屏）；
// 「关于 LiveStore」行 → 关于。
//
// 两大类不支持折叠、始终展开（srv UI 清单第 4 条，推翻
// Phase 7 Wave 2 的可折叠 + 展开状态持久化）；大类头换 LC/SS
// 真实图标并居中；标题头固定居中不随滚动（清单第 2/3 条）；
// 设置首页支持边缘右划返回（清单第 1 条，推翻 P8-014 主设置页
// 禁用决定）；
// 单行子分类（详情只有一个设置项）在总览直接内联渲染
//（与详情共用 CategoryDetailContentView，不进详情页）——
// 当前 13 子分类 + 诊断经核实均非单行（见 settingRowCount），
// 判定机制就绪，行数变化时自动生效。
// Phase 7 Wave 4a：诊断分类默认隐藏，设置页三指上滑三次
// 切换显示（解锁态持久化 Configuration.diagnosticsUnlocked）；
// 子页 ViewModel 透传详情页。

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    private let certificateService: (any CertificateService)?
    private let accountViewModel: AccountViewModel?
    private let configuration: Configuration
    private let settingsViewModel: SettingsDetailViewModel?
    @State private var diagnosticsUnlocked: Bool
    @State private var unlockMachine = DiagnosticsUnlockMachine()
    /// 设置搜索（同 iOS 设置）：输入实时过滤全部条目，
    /// 结果显示条目 + 路径，点按跳详情页定位高亮。
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    /// 搜索点按权限条目后回首页定位高亮的锚点，数秒后清除。
    @State private var permissionHighlight: String?
    /// 首次安装引导重看 sheet（首页行 / 搜索「首次」打开；
    /// 流程照常，不重置完成标记）。
    @State private var showOnboardingReview = false
    @Environment(\.permissionCenter) private var permissionCenter

    /// 创建设置视图。证书服务为可选注入，供设置详情的证书/账户页
    /// 使用；未注入时相关页显示真实空态。账户 ViewModel 透传给
    /// 账户页登录接线；`configuration` 供各开关真绑定。
    init(
        certificateService: (any CertificateService)? = nil,
        accountViewModel: AccountViewModel? = nil,
        configuration: Configuration = Configuration(),
        settingsViewModel: SettingsDetailViewModel? = nil
    ) {
        self.certificateService = certificateService
        self.accountViewModel = accountViewModel
        self.configuration = configuration
        self.settingsViewModel = settingsViewModel
        _diagnosticsUnlocked = State(
            initialValue: configuration.diagnosticsUnlocked
        )
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchCatalog.filter(
            query: searchText, diagnosticsUnlocked: diagnosticsUnlocked
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // 固定居中标题头（不随滚动）：文字返回「‹ 首页」在左，
            // 大标题「设置」居中，两侧对称留白防叠字。
            AppSettingsHeader(title: LS("settings.title")) {
                AppTextBack(parentTitle: LS("nav.parent.home")) {
                    dismiss()
                }
            }
            searchBar
            ScrollViewReader { proxy in
                ScrollView {
                    if isSearching {
                        searchResultsContent
                    } else {
                        homeContent
                    }
                }
                .settingsHighlightAnchor(permissionHighlight)
                .onChange(of: permissionHighlight) { _, anchor in
                    guard let anchor else { return }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(anchor, anchor: .center)
                        }
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        permissionHighlight = nil
                    }
                }
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        // 设置首页与各级子页一样支持边缘右划返回（判定见
        // InteractivePopGesture，根页全局安装）。
        .background(
            ThreeFingerSwipeUpView {
                if unlockMachine.registerSwipe() {
                    diagnosticsUnlocked.toggle()
                    configuration.diagnosticsUnlocked = diagnosticsUnlocked
                }
            }
        )
        .onAppear {
            diagnosticsUnlocked = configuration.diagnosticsUnlocked
        }
        .sheet(isPresented: $showOnboardingReview) {
            if let permissionCenter {
                OnboardingView(
                    center: permissionCenter,
                    accountViewModel: accountViewModel
                ) {
                    showOnboardingReview = false
                }
            }
        }
    }

    /// 搜索栏：放大镜 + 输入框 + 清除，聚焦或有输入时显示
    /// 「取消」恢复首页（同 iOS 设置）。
    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppColors.secondaryLabel)
                TextField(
                    LS("settings.search.placeholder"), text: $searchText
                )
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .focused($searchFocused)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(AppColors.tertiaryLabel)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LS("settings.search.clear"))
                }
            }
            .padding(.init(top: 8, leading: 10, bottom: 8, trailing: 10))
            .background(AppColors.insetBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            if searchFocused || isSearching {
                Button(LS("common.cancel")) {
                    searchText = ""
                    searchFocused = false
                }
                .font(AppFont.body())
                .foregroundStyle(AppColors.accent)
            }
        }
        .padding(.init(top: 4, leading: 16, bottom: 8, trailing: 16))
    }

    /// 设置首页：两大类子分类 + 权限区 + 关于 / 版本。
    private var homeContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppCategoryHeader(
                title: LS("settings.category.container"),
                imageName: "LCAppIcon"
            )
            categoryGroup(kinds: CategoryDetailKind.containerKinds)
            AppCategoryHeader(
                title: LS("settings.category.sideload"),
                imageName: "SSAppIcon"
            )
            categoryGroup(kinds: visibleSideloadKinds)
            // 「权限」检测区：宿主三项真实权限状态 + 点按授权 /
            // 去系统设置，回前台刷新（PermissionViews）。
            PermissionSettingsSection()
            AppGroupCard {
                AppListRow(
                    title: LS("onboarding.title"),
                    anchorKey: "onboarding.title",
                    showsDivider: true
                ) {
                    showOnboardingReview = true
                }
                NavigationLink(destination: AboutView()) {
                    AppListRow(title: LS("settings.about.row"))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 20)
            // 版本行与关于页同源：Bundle 派生 Version 1.0 (N)。
            Text(AppVersionText.current)
                .font(.system(size: 13.5))
                .foregroundStyle(AppColors.secondaryLabel)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
        }
        .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
    }

    /// 搜索结果：条目名 + 路径（大类 › 子分类）；点按跳详情页
    /// 定位高亮（权限条目回首页权限区定位，关于进关于页）。
    @ViewBuilder
    private var searchResultsContent: some View {
        let results = searchResults
        VStack(alignment: .leading, spacing: 0) {
            if results.isEmpty {
                AppEmptyState(
                    title: LS("settings.search.empty.title"),
                    detail: LS("settings.search.empty.detail")
                )
                .padding(.top, 40)
            } else {
                AppGroupCard {
                    ForEach(
                        Array(results.enumerated()), id: \.element.id
                    ) { index, entry in
                        searchResultRow(
                            entry: entry,
                            showsDivider: index < results.count - 1
                        )
                    }
                }
            }
        }
        .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
    }

    @ViewBuilder
    private func searchResultRow(
        entry: SettingsSearchEntry, showsDivider: Bool
    ) -> some View {
        switch entry.destination {
        case .category(let kind):
            NavigationLink(
                destination: CategoryDetailView(
                    kind: kind,
                    certificateService: certificateService,
                    accountViewModel: accountViewModel,
                    configuration: configuration,
                    settingsViewModel: settingsViewModel,
                    highlightAnchor: entry.anchor
                )
            ) {
                AppListRow(
                    title: LS(entry.titleKey),
                    subtitle: entry.pathText(),
                    icon: (kind.systemImage, kind.iconColor),
                    showsDivider: showsDivider
                )
            }
            .buttonStyle(.plain)
        case .permission:
            AppListRow(
                title: LS(entry.titleKey),
                subtitle: entry.pathText(),
                icon: ("lock.shield.fill", AppColors.success),
                showsDivider: showsDivider
            ) {
                searchText = ""
                searchFocused = false
                permissionHighlight = entry.anchor
            }
        case .about:
            NavigationLink(destination: AboutView()) {
                AppListRow(
                    title: LS(entry.titleKey),
                    subtitle: entry.pathText(),
                    icon: ("info.circle.fill", AppColors.accent),
                    showsDivider: showsDivider
                )
            }
            .buttonStyle(.plain)
        case .onboarding:
            AppListRow(
                title: LS(entry.titleKey),
                subtitle: entry.pathText(),
                icon: ("sparkles", AppColors.accent),
                showsDivider: showsDivider
            ) {
                searchText = ""
                searchFocused = false
                showOnboardingReview = true
            }
        }
    }

    /// 侧载大类可见子分类：诊断未解锁时隐藏。
    private var visibleSideloadKinds: [CategoryDetailKind] {
        CategoryDetailKind.sideloadKinds.filter {
            $0 != .diag || diagnosticsUnlocked
        }
    }

    /// 一个大类的子分类分组：单行子分类内联渲染其详情内容，
    /// 其余行点按进详情页。
    private func categoryGroup(kinds: [CategoryDetailKind]) -> some View {
        AppGroupCard {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                if kind.isSingleRowInline {
                    inlineCategory(kind: kind, showsDivider: index < kinds.count - 1)
                } else {
                    NavigationLink(destination: CategoryDetailView(kind: kind, certificateService: certificateService, accountViewModel: accountViewModel, configuration: configuration, settingsViewModel: settingsViewModel)) {
                        categoryRow(kind: kind, showsDivider: index < kinds.count - 1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 8)
    }

    /// 单行子分类内联：行头（图标 + 标题，无 chevron）下直接渲染
    /// 与详情页共用的内容视图。
    private func inlineCategory(kind: CategoryDetailKind, showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            categoryRow(kind: kind, showsDivider: false, showsChevron: false)
            CategoryDetailContentView(
                kind: kind,
                certificateService: certificateService,
                accountViewModel: accountViewModel,
                configuration: configuration,
                settingsViewModel: settingsViewModel
            )
            .padding(.init(top: 0, leading: 14, bottom: 12, trailing: 14))
            if showsDivider {
                Divider()
                    .padding(.leading, 53)
            }
        }
        .background(AppColors.groupBackground)
    }

    /// 子分类行内容（NavigationLink 的 label；行本身不包 Button，
    /// 避免 NavigationLink 与 Button 嵌套抢点按）。
    private func categoryRow(
        kind: CategoryDetailKind,
        showsDivider: Bool,
        showsChevron: Bool = true
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: kind.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(kind.iconColor)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title)
                        .font(AppFont.body())
                        .foregroundStyle(AppColors.label)
                    Text(kind.subtitle)
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                Spacer()
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppColors.tertiaryLabel)
                }
            }
            .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
            .frame(minHeight: 44)
            if showsDivider {
                Divider()
                    .padding(.leading, 53)
            }
        }
        .background(AppColors.groupBackground)
    }
}

// MARK: - ThreeFingerSwipeUpView（诊断解锁手势）
//
// 三指上滑识别器挂在 window 上（不拦截点按：
// cancelsTouchesInView = false），设置页消失时移除。
// 计数 / 超时 / 切换判定在 DiagnosticsUnlockMachine（可测）。

private struct ThreeFingerSwipeUpView: UIViewRepresentable {
    var onSwipe: () -> Void

    final class Coordinator: NSObject {
        var onSwipe: () -> Void
        weak var recognizer: UISwipeGestureRecognizer?

        init(onSwipe: @escaping () -> Void) {
            self.onSwipe = onSwipe
        }

        @objc func handleSwipe() {
            onSwipe()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipe: onSwipe)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onSwipe = onSwipe
        guard context.coordinator.recognizer == nil else { return }
        Task { @MainActor in
            guard let window = view.window,
                  context.coordinator.recognizer == nil else { return }
            let recognizer = UISwipeGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleSwipe)
            )
            recognizer.direction = .up
            recognizer.numberOfTouchesRequired = 3
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            window.addGestureRecognizer(recognizer)
            context.coordinator.recognizer = recognizer
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        if let recognizer = coordinator.recognizer {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
        coordinator.recognizer = nil
    }
}

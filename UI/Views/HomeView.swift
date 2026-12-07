import CoreData
import SwiftUI

// MARK: - HomeView（首页 / Dashboard）
//
// 原型：SCREEN_INVENTORY Screen 1（home）。
// 结构：顶部栏（＋ / 灯泡 / 健康药丸 / 布局切换 / 排序 / 齿轮）、
// 搜索框、下载细线、证书横幅、提示行、「应用」分区头 +「模块 ›」、
// 应用卡列表、底部计数、扇形 pill、下载圆圈。
// 导航（NAVIGATION_MAP #1–#5）：＋ → 安装；灯泡 → 我的应用；
// 健康药丸 → 健康；齿轮 → 设置；「模块 ›」→ 安装。
//
// 真实接线（Wave 6）：
// - 健康药丸：`AppState.healthVerdict`（初始 .unknown 时灰点“待检查”，
//   绝不默认绿灯；健康检查本身由 Phase 2+ 的探针写入 AppState）。
// - 证书横幅：`AppState.certificateExpiryDate` 优先，否则问证书服务的
//   `nextCertificateExpiry()`；>0 天显示横幅，已过期显示过期提示，
//   两者皆无时保持 Pending 空态。
// - 应用列表：数据库 InstalledApp 记录中 target == guest 的行；
//   搜索过滤名称与 Bundle ID；列表/网格按本地布局切换，排序按名称。
// - 下载细线/圆圈：`AppState.downloadProgressByTask` 的真实进度；
//   圆圈取消仅收起指示器，不取消下载本身（下载取消待下载服务接线）。
// 服务经 init 注入（可选，默认为 nil）；Wave 7 在 ContentRootView
// 接线依赖注入容器的真实服务。服务未注入时各业务区显示
// 真实的空态/ Pending，不填演示数据。

/// 已安装应用的列表行（只读展示模型，从数据库 InstalledApp 记录读取）。
struct InstalledAppListItem: Sendable, Equatable, Identifiable {
    /// 应用标识（Bundle ID）。
    var id: String
    /// 显示名称。
    var name: String
    /// 版本号（可能为空串）。
    var version: String
    /// 证书过期日期（Guest 应用通常为 nil）。
    var expirationDate: Date?
    /// 是否为活动应用。
    var isActive: Bool
    /// 安装目标（guest / sideloaded）。
    var target: String

    /// 证书剩余天数（无过期日时为 nil；已过期时为 0）。
    var daysRemaining: Int? {
        guard let expirationDate else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
        return max(0, days)
    }

    /// 卡片副标题：版本号优先，无版本时显示 Bundle ID。
    var subtitle: String {
        version.isEmpty ? id : version
    }
}

/// 从数据库读已安装应用列表（按目标过滤，按名称排序）。
///
/// 直接读 `DatabaseStack` 的 Core Data 上下文：`DatabaseStack` 暂无列表
/// 查询方法（Wave 7 可把本查询收进 `DatabaseStack.listInstalledApps()`）。
func fetchInstalledApps(database: DatabaseStack, target: InstallationTarget) async throws -> [InstalledAppListItem] {
    let context = database.newBackgroundContext()
    return try await context.perform {
        let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
        request.predicate = NSPredicate(format: "%K == %@", "target", target.rawValue)
        request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        let objects = try context.fetch(request)
        return objects.compactMap { object in
            guard let bundleIdentifier = object.value(forKey: "bundleIdentifier") as? String,
                  !bundleIdentifier.isEmpty else { return nil }
            return InstalledAppListItem(
                id: bundleIdentifier,
                name: (object.value(forKey: "name") as? String) ?? bundleIdentifier,
                version: (object.value(forKey: "version") as? String) ?? "",
                expirationDate: object.value(forKey: "expirationDate") as? Date,
                isActive: (object.value(forKey: "isActive") as? NSNumber)?.boolValue ?? true,
                target: (object.value(forKey: "target") as? String) ?? ""
            )
        }
    }
}

final class HomeViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var layout: AppCard.Layout = .list
    @Published var sortAscending: Bool = true
    @Published var isHintVisible: Bool = true
    @Published var isFanOpen: Bool = false
    /// 证书剩余天数；nil = 未接线或已过期（见 `certExpired`）。
    @Published var certDaysRemaining: Int? = nil
    /// 证书是否已过期（有到期日但已过）。
    @Published var certExpired: Bool = false
    /// 真实 guest 列表（数据库 InstalledApp 记录，target == guest）。
    @Published var apps: [InstalledAppListItem] = []
    /// 列表加载失败时的真实错误说明；nil 表示未失败。
    @Published var appsLoadError: String? = nil

    var filteredApps: [InstalledAppListItem] {
        let sorted = apps.sorted {
            sortAscending
                ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending
        }
        guard !searchText.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.id.localizedCaseInsensitiveContains(searchText)
        }
    }

    /// 加载首页数据：证书横幅 + guest 应用列表。
    ///
    /// 证书横幅取 `AppState` 的到期日优先，否则问证书服务；查询失败不阻塞
    /// 首页，横幅区保持 Pending 空态。数据库未注入时列表保持空态。
    @MainActor
    func load(
        database: DatabaseStack?,
        certificateService: (any CertificateService)?,
        appStateExpiry: Date?
    ) async {
        if let expiry = appStateExpiry {
            setCertBanner(expiry: expiry)
        } else if let certificateService {
            do {
                if let expiry = try await certificateService.nextCertificateExpiry() {
                    setCertBanner(expiry: expiry)
                }
            } catch {
                // 证书查询失败不阻塞首页：横幅区保持 Pending 空态。
            }
        }
        guard let database else { return }
        do {
            apps = try await fetchInstalledApps(database: database, target: .guest)
            appsLoadError = nil
        } catch {
            appsLoadError = error.localizedDescription
        }
    }

    private func setCertBanner(expiry: Date) {
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expiry).day ?? 0
        if days > 0 {
            certDaysRemaining = days
            certExpired = false
        } else {
            certDaysRemaining = nil
            certExpired = true
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel = HomeViewModel()

    private let certificateService: (any CertificateService)?
    private let installationService: (any InstallationService)?
    private let refreshService: (any RefreshService)?
    private let database: DatabaseStack?

    /// 创建首页视图。服务均为可选注入（Wave 7 接线真实服务）；
    /// 未注入时各业务区显示真实空态，不填演示数据。
    init(
        certificateService: (any CertificateService)? = nil,
        installationService: (any InstallationService)? = nil,
        refreshService: (any RefreshService)? = nil,
        database: DatabaseStack? = nil
    ) {
        self.certificateService = certificateService
        self.installationService = installationService
        self.refreshService = refreshService
        self.database = database
    }

    /// 当前下载进度（取进度最大的一个任务；无下载时为 nil）。
    private var downloadProgressEntry: (id: UUID, progress: Double)? {
        appState.downloadProgressByTask.max(by: { $0.value < $1.value })
            .map { (id: $0.key, progress: $0.value) }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    topBar
                    AppSearchBar(text: $viewModel.searchText, placeholder: LS("home.search.placeholder"))
                    // 下载细线：仅在有进行中的下载时出现（真实进度）。
                    AppDownloadLine(progress: downloadProgressEntry?.progress)
                    // 证书横幅区：有真实到期日时渲染横幅/过期提示，
                    // 无数据时可见地标注 Pending，不渲染假的到期天数。
                    if let days = viewModel.certDaysRemaining {
                        AppCertBanner(daysRemaining: days)
                    } else if viewModel.certExpired {
                        AppErrorView(
                            title: LS("home.cert.expired.title"),
                            detail: LS("home.cert.expired.detail")
                        )
                    } else {
                        AppEmptyState(
                            title: LS("home.cert.empty.title"),
                            detail: LS("home.cert.empty.detail"),
                            featureRef: "FEATURE_INVENTORY §1 · 证书有效期跟踪 / 到期警告通知 / 首页到期横幅"
                        )
                    }
                    if viewModel.isHintVisible {
                        AppHintRow(text: LS("home.hint.hidden.apps")) {
                            viewModel.isHintVisible = false
                        }
                    }
                    appsSectionHeader
                    appsList
                    AppBottomCount(visibleCount: viewModel.filteredApps.count)
                        .padding(.top, 8)
                }
                .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
            }
            // 扇形快切 pill（右边缘）；dock 内容为真实 guest 列表。
            AppFanSwitch(isDockOpen: $viewModel.isFanOpen, hasApps: !viewModel.filteredApps.isEmpty)
                .padding(.trailing, 0)
            // 下载圆圈：仅在有进行中的下载时出现（右下角）。
            if let entry = downloadProgressEntry {
                VStack {
                    Spacer()
                    AppDownloadCircle(progress: entry.progress) {
                        // 仅收起指示器，不取消下载本身；下载取消待下载服务接线。
                        appState.downloadProgressByTask.removeValue(forKey: entry.id)
                    }
                    .padding(.init(top: 0, leading: 0, bottom: 22, trailing: 16))
                }
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.load(
                database: database,
                certificateService: certificateService,
                appStateExpiry: await appState.certificateExpiryDate
            )
        }
    }

    // MARK: - 顶部栏（原型 §1.1：自由排列圆按钮 + 居中健康药丸）

    private var topBar: some View {
        ZStack {
            HStack(spacing: 8) {
                NavigationLink(destination: InstallView(installationService: installationService, certificateService: certificateService)) {
                    glassIcon("plus", label: LS("home.topbar.install"))
                }
                NavigationLink(destination: MyAppsView(database: database, refreshService: refreshService, installationService: installationService)) {
                    // 存疑（UI_SPECIFICATION §8）：原型灯泡/问号形图标
                    // 与其“我的应用”功能不匹配，Phase 1 暂用 apps 图标，
                    // 待 srv 复核图标语义后定夺（见 docs/UI_SKELETON.md）。
                    glassIcon("square.stack", label: LS("home.topbar.myapps"))
                }
                Spacer()
                AppGlassRoundButton(systemImage: viewModel.layout == .list ? "square.grid.2x2" : "list.bullet", accessibilityLabel: LS("home.topbar.layout")) {
                    viewModel.layout = viewModel.layout == .list ? .grid : .list
                }
                AppGlassRoundButton(systemImage: "arrow.up.arrow.down", accessibilityLabel: LS("home.topbar.sort")) {
                    viewModel.sortAscending.toggle()
                }
                NavigationLink(destination: SettingsView(certificateService: certificateService)) {
                    glassIcon("gearshape.fill", label: LS("home.topbar.settings"))
                }
            }
            NavigationLink(destination: HealthView()) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(healthDotColor)
                        .frame(width: 8, height: 8)
                    Text(healthPillText)
                        .font(AppFont.pill())
                        .foregroundStyle(AppColors.label)
                }
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// 健康药丸圆点颜色：按 `AppState.healthVerdict` 的真实结论；
    /// 未评估时为灰色，绝不默认绿灯。
    private var healthDotColor: Color {
        switch appState.healthVerdict {
        case .healthy: return AppColors.success
        case .degraded: return AppColors.warning
        case .unhealthy: return AppColors.danger
        case .unknown: return Color(.tertiaryLabel)
        }
    }

    /// 健康药丸文字：按 `AppState.healthVerdict` 的真实结论。
    private var healthPillText: String {
        switch appState.healthVerdict {
        case .healthy: return LS("home.health.pill")
        case .degraded: return LS("home.health.pill.degraded")
        case .unhealthy: return LS("home.health.pill.unhealthy")
        case .unknown: return LS("home.health.pill.unknown")
        }
    }

    private func glassIcon(_ systemImage: String, label: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(AppColors.accent)
            .frame(width: 30, height: 30)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 8)
            .accessibilityLabel(label)
    }

    // MARK: - 「应用」分区头 +「模块 ›」

    private var appsSectionHeader: some View {
        HStack {
            Text(LS("home.section.apps"))
                .font(AppFont.title1())
                .foregroundStyle(AppColors.label)
            Spacer()
            NavigationLink(destination: InstallView(installationService: installationService, certificateService: certificateService)) {
                HStack(spacing: 2) {
                    // 存疑（UI_SPECIFICATION §8）：原型「模块 ›」文案
                    // 与安装屏目标不匹配（可能是旧命名残留），Phase 1 保留
                    // 原型文案，待 Phase 2+ 决策是否改名。
                    Text(LS("home.section.modules"))
                        .font(AppFont.value())
                        .foregroundStyle(AppColors.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppColors.accent)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    // MARK: - 应用卡列表（业务数据区：真实 guest 数据）

    @ViewBuilder
    private var appsList: some View {
        if !viewModel.searchText.isEmpty && viewModel.filteredApps.isEmpty {
            // 搜索无结果：原型唯一有设计的空态（纯 UI 空态，无 featureRef）。
            AppEmptyState(title: LS("home.search.no.result"))
        } else if let loadError = viewModel.appsLoadError {
            AppErrorView(title: LS("common.load.failed.title"), detail: loadError)
        } else if viewModel.filteredApps.isEmpty {
            AppEmptyState(
                title: LS("home.apps.empty.title"),
                detail: LS("home.apps.empty.detail"),
                featureRef: "FEATURE_INVENTORY §4 · Guest 列表（网格 / 列表、搜索、自定义排序）"
            )
        } else if viewModel.layout == .list {
            ForEach(viewModel.filteredApps) { app in
                AppCard(
                    name: app.name,
                    subtitle: app.subtitle,
                    daysRemaining: app.daysRemaining,
                    layout: .list
                )
            }
        } else {
            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                spacing: 12
            ) {
                ForEach(viewModel.filteredApps) { app in
                    AppCard(
                        name: app.name,
                        subtitle: app.subtitle,
                        daysRemaining: app.daysRemaining,
                        layout: .grid
                    )
                }
            }
        }
    }
}

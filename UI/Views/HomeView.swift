import CoreData
import SwiftUI
import UIKit

// MARK: - HomeView（首页 / Dashboard）
//
// 原型：SCREEN_INVENTORY Screen 1（home）。
// 结构：顶部栏（＋ / 模块图标 / 居中「ID签」状态药丸 /
// 布局与排序菜单 / 齿轮）、搜索框、下载细线、证书横幅、
// 提示行、应用卡列表、底部计数（无分区头字样）。
// 导航：＋ → 安装底部 sheet（detents）；模块图标 → 模块
// 管理半屏（ModuleSheetView，srv 2026-12-10）；居中
// 「ID签」药丸 → ID 签页（MyAppsView，整个药丸呼吸、
// 颜色随健康结论）；齿轮 → 设置。
//
// 真实接线（Phase 7 Wave 2 + Wave 3）：
// - 「ID签」药丸：整丸呼吸颜色随 `AppState.healthVerdict`
//   四色（unknown 灰，不假绿），顶栏固定置顶；P8-017
//   自动检测（启动/前台/网络变化）更新结论，检查中转圈
//   指示、保留旧结论不闪烁；健康详情在 ID 签页顶部
//   药丸下拉半屏（HealthStatusSheet）；
// - 证书横幅：真实到期日，无数据隐藏；
// - 应用列表：数据库 guest 记录 + bundle 图标 / plist 显隐
//   合并（`GuestAppFiles`）；隐藏应用默认不显示，三击底部
//   计数经设备主人验证后显示、再三击隐藏（P8-018）；
//   计数只计当前可见 / 已解锁应用：未解锁的隐藏应用不计，
//   解锁显示后计入、重新隐藏后不计（搜索不影响，不单独
//   写隐藏数，srv 2026-12-10）；
// - 布局 / 排序合并为顶栏单个菜单（srv UI 清单 5）：布局
//   列表 / 卡片网格 / LC 式图标网格（清单 6）三选，排序
//   名称升序 / 降序 / 手动三选（srv 2026-12-10 长按拖动
//   排序：长按拖动区内重排并持久化，名称模式下拖动以
//   当前显示序为种子自动切手动，升 / 降序不改写手动序
//   存储；隐藏区只区内拖、搜索中禁用拖动）；选择持久化
//   （Configuration 键，布局值含 "icons"）；
// - 卡片点按启动客人应用，长按菜单对齐原版 fork
//   （容器单选组 / 数据文件夹 / 三种启动模式 / 添加到
//   主屏幕子菜单 / 设置 / 卸载两段确认，显隐见
//   `GuestMenuVisibility`）；
// - 下载细线：`AppState.downloadProgressByTask` 真实
//   进度，行尾 × 真取消（全部进行中的任务）；
// - 真实扇形在 dock 内（`LCFanQuickSwitch`），首页不再有
//   扇形占位 pill。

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
    /// 是否隐藏（数据库 isHidden 与客人 plist 合并后的结果）。
    var isHidden: Bool = false
    /// 是否锁定（客人 plist `isLocked`，P8-018）：锁定应用
    /// 启动前需设备主人验证，与原版 banner / 网格一致。
    var isLocked: Bool = false
    /// 真实图标数据（数据库 iconData 或客人 bundle 图标文件）；
    /// nil 时列表显示占位图标。
    var iconData: Data? = nil

    /// 剩余天数（无过期日时为 nil；已过期时为 0），仅供
    /// 首页客人卡徽章。向上取整口径见
    /// `Date.remainingDays(asOf:)`，与 Widget / 横幅一致；
    /// ID 签列表不用本值，直接按 expirationDate 显示
    /// 逐秒倒计时（RemainingCountdown，不取整）。
    var daysRemaining: Int? {
        expirationDate.map { max(0, $0.remainingDays(asOf: Date())) }
    }

    /// 卡片副标题：版本号优先，无版本时显示 Bundle ID。
    var subtitle: String {
        version.isEmpty ? id : version
    }
}

/// 从数据库读已安装应用列表（按目标过滤，按名称排序）。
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
                target: (object.value(forKey: "target") as? String) ?? "",
                isHidden: (object.value(forKey: "isHidden") as? NSNumber)?.boolValue ?? false,
                iconData: object.value(forKey: "iconData") as? Data
            )
        }
    }
}

final class HomeViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var layout: AppCard.Layout
    /// 客人应用图标尺寸档位（大 / 中 / 小，布局菜单选择）。
    @Published var iconSize: AppCard.IconSize
    /// 图标网格列数（3–7 列，布局菜单选择；默认 5 列，
    /// 与图标尺寸档位解耦，P8-063）。
    @Published var iconGridColumns: Int
    /// 图标网格图标缩放（0.7–1.0，排列菜单滑块手动调；
    /// 默认 1.0 即现尺寸，P8-063）。
    @Published var iconGridScale: Double
    /// 排序模式（名称升序 / 降序 / 手动，srv 2026-12-10
    /// 长按拖动排序）：合并菜单排序 Picker 三选，
    /// 持久化 homeSortMode（旧 homeSortAscending 推导 /
    /// 回写兼容）。升 / 降序不改写手动序存储。
    @Published var sortMode: HomeSortMode
    /// 手动顺序（客人 Bundle ID 全序，普通 / 隐藏两区
    /// 共用，区内相对序即显示序）：持久化
    /// homeManualOrder，重启保留；新装追加末尾、
    /// 卸载清理残留（加载对账 + 卸载即时移除）。
    @Published var manualOrder: [String]
    @Published var isHintVisible: Bool
    /// 三击底部计数经设备主人验证后显示隐藏应用；再三击
    /// 隐藏（免验证）。不持久化，每次进首页默认隐藏；
    /// 再次显示需重新验证（P8-018）。
    @Published var showHiddenApps: Bool = false
    /// 证书横幅状态；无数据时 .hidden（横幅不渲染）。
    @Published var certBanner: CertBannerState = .hidden
    /// 真实 guest 列表（数据库记录 + bundle 图标 / 显隐合并）。
    @Published var apps: [InstalledAppListItem] = []
    /// 列表加载失败时的真实错误说明；nil 表示未失败。
    @Published var appsLoadError: String? = nil
    /// 长按菜单动作失败说明（弹窗）；nil 表示未失败。
    @Published var actionError: String? = nil
    /// 待确认删除的客人应用（第一段确认）；nil 表示无确认框。
    @Published var pendingDelete: InstalledAppListItem? = nil
    /// 待确认是否删数据的客人应用（第二段确认，原版
    /// uninstall 的 deleteData 段）；nil 表示无确认框。
    @Published var pendingDeleteData: InstalledAppListItem? = nil
    /// 客人菜单快照（Bundle ID → bundle / 共享 / 容器），
    /// 加载时扫描填充，菜单构建只读它做显隐（见
    /// GuestMenuVisibility）。
    @Published var guestMenuInfo: [String: GuestAppMenuInfo] = [:]
    /// 正在多任务舞台运行的容器 folderName 集合（原版运行
    /// 指示同口径）：最小化后图标带运行点，点按恢复窗口
    /// （恢复在 RuntimeServiceImpl 启动路径）。随
    /// MultitaskRunningAppsChanged 通知刷新。
    @Published var runningContainerIDs: Set<String> = []
    /// 关闭角标点按后关闭进行中的客人 Bundle ID 集合：
    /// 角标禁用防重复点按，完成后移除（成功时运行点 /
    /// 角标随 runningContainerIDs 刷新即时消失）。
    @Published var closingGuestIDs: Set<String> = []
    /// 待打开客人设置 sheet 的应用；nil 表示无。
    @Published var pendingSettingsApp: GuestAppRecord? = nil

    /// 打开客人设置：列表行是 InstalledAppListItem，设置页
    /// 需要 GuestAppRecord——经菜单快照的 bundlePath 实读
    /// 记录（快照缺失时全扫描兜底），读不到不打开。
    func openGuestSettings(_ app: InstalledAppListItem) {
        if let info = guestMenuInfo[app.id],
           let record = GuestAppRecord.load(
               bundlePath: info.bundlePath,
               isShared: info.isShared,
               paths: .standard
           ) {
            pendingSettingsApp = record
            return
        }
        pendingSettingsApp = GuestAppRecord.scanAll(paths: .standard)
            .first { $0.id == app.id }
    }
    /// 待选图标样式的请求（保存图标 / 创建 App Clip，
    /// iOS 18+）；nil 表示无弹窗。
    @Published var pendingIconStyleRequest: GuestIconStyleRequest? = nil
    /// 待导出的图标文件（UIDocumentPicker sheet）。
    @Published var iconExportFile: GuestIconExportFile? = nil
    /// 待经 Safari 安装的 App Clip 描述文件。
    @Published var webClipInstall: GuestWebClipInstall? = nil
    /// 是否展示安装底部 sheet。
    @Published var showInstallSheet: Bool = false
    /// 是否展示模块半屏（srv 2026-12-10：模块图标不再
    /// 打开安装页，改模块管理半屏 ModuleSheetView）。
    @Published var showModuleSheet: Bool = false
    /// 列表加载合并门（P8-015）：多路重载触发合并，
    /// 不并发、不丢最后一次。仅 MainActor 上访问。
    private var reloadGate = ReloadGate()

    private var runningAppsObserver: NSObjectProtocol?
    private var guestHiddenObserver: NSObjectProtocol?
    private let configuration: Configuration
    /// 设备主人认证器（P8-018，可注入供测试）。
    private let authenticator: any DeviceOwnerAuthenticating
    /// 验证进行中门：弹窗未结束时重复三击不叠加验证。
    private var isAuthenticating = false

    init(
        configuration: Configuration,
        authenticator: any DeviceOwnerAuthenticating = LiveDeviceOwnerAuthenticator()
    ) {
        self.configuration = configuration
        self.authenticator = authenticator
        switch configuration.homeAppLayout {
        case "grid": self.layout = .grid
        case "icons": self.layout = .icons
        default: self.layout = .list
        }
        self.iconSize = AppCard.IconSize(
            storageValue: configuration.homeIconSize
        )
        // 图标网格列数：越界旧值回退默认 5 列（与未知
        // 图标尺寸回退中档同口径，P8-063）。
        let columns = configuration.homeIconGridColumns
        self.iconGridColumns = (3...7).contains(columns) ? columns : 5
        // 图标网格图标缩放：越界旧值回退默认 1.0（与列
        // 数越界回退默认同口径，P8-063）。
        let scale = configuration.homeIconGridScale
        self.iconGridScale = (0.7...1.0).contains(scale) ? scale : 1.0
        self.sortMode = HomeSortMode(
            storageValue: configuration.homeSortMode,
            legacyAscending: configuration.homeSortAscending
        )
        self.manualOrder = HomeManualOrder.sanitized(
            configuration.homeManualOrder
        )
        self.isHintVisible = !configuration.homeHiddenAppsHintDismissed
        refreshRunningContainers()
        runningAppsObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.MultitaskRunningAppsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshRunningContainers() }
        }
        // 客人设置改隐藏后即时联动：就地更新列表行，
        // 图标显隐与底部计数随 `apps` 派生同步，不等
        // sheet 关闭重载 / 切后台回前台（1.0(20) 真机：
        // 设置里打开隐藏返回首页图标不消失）。
        guestHiddenObserver = NotificationCenter.default.addObserver(
            forName: .guestAppHiddenDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let change = GuestAppHiddenChange.parse(notification)
            else { return }
            Task { @MainActor in
                self?.applyGuestHiddenChange(
                    bundleID: change.bundleID, hidden: change.hidden
                )
            }
        }
    }

    deinit {
        if let runningAppsObserver {
            NotificationCenter.default.removeObserver(runningAppsObserver)
        }
        if let guestHiddenObserver {
            NotificationCenter.default.removeObserver(guestHiddenObserver)
        }
    }

    /// 把客人设置的隐藏变更就地应用到首页列表（纯逻辑，
    /// 单测钉死）：只改目标行，其余行与顺序不动；
    /// 目标不在列表时原样返回。
    static func applyingGuestHiddenChange(
        _ apps: [InstalledAppListItem],
        bundleID: String,
        hidden: Bool
    ) -> [InstalledAppListItem] {
        apps.map { app in
            guard app.id == bundleID, app.isHidden != hidden else {
                return app
            }
            var updated = app
            updated.isHidden = hidden
            return updated
        }
    }

    /// 客人设置隐藏变更即时生效：更新 `apps` 后过滤
    /// 列表与底部计数（均派生自 `apps`）同步刷新；
    /// 无实际变化时不发布。最终真相仍由随后的重载
    /// （数据库同步广播 / sheet 关闭）按 OR 合并校准。
    @MainActor
    func applyGuestHiddenChange(bundleID: String, hidden: Bool) {
        guard apps.contains(where: {
            $0.id == bundleID && $0.isHidden != hidden
        }) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            apps = Self.applyingGuestHiddenChange(
                apps, bundleID: bundleID, hidden: hidden
            )
        }
    }

    /// 从多任务注册表刷新运行中容器集合（注册表是运行
    /// 状态的事实来源，最小化不注销、关闭才注销）。
    /// 调用方均在主线程（init / 加载 / 主队列通知）。
    func refreshRunningContainers() {
        runningContainerIDs = Set(MultitaskManager.registeredContainers())
    }

    /// 客人当前容器是否在舞台运行（当前容器 = 容器列表
    /// 首项，与长按菜单打勾 / 启动选容器同口径）。纯逻辑，
    /// 供单测。
    static func isRunning(
        info: GuestAppMenuInfo?,
        runningContainerIDs: Set<String>
    ) -> Bool {
        guard let folderName = info?.containers.first?.id else {
            return false
        }
        return runningContainerIDs.contains(folderName)
    }

    func isRunning(_ app: InstalledAppListItem) -> Bool {
        Self.isRunning(
            info: guestMenuInfo[app.id],
            runningContainerIDs: runningContainerIDs
        )
    }

    /// 关闭角标要停的容器全集（纯逻辑，单测钉死）：
    /// 该客人的全部容器（与卸载先停同口径），未运行的
    /// 容器由 terminateApps 跳过；快照缺失为空集。
    static func containersToClose(
        info: GuestAppMenuInfo?
    ) -> [String] {
        info?.containers.map(\.id) ?? []
    }

    /// 关闭是否成功（纯逻辑，单测钉死）：点按时在舞台
    /// 注册的容器必须全部真停（退出清理注销后
    /// terminateApps 才计入 stopped）；只清运行时状态
    /// 不算关掉舞台客人——那正是假关闭（红角标消失、
    /// 客人还在悬浮岛里）。无注册容器时（角标过期 /
    /// 经典模式）运行时状态清了才算成功。
    static func closeSucceeded(
        registeredContainers: [String],
        stoppedContainers: [String],
        runtimeTerminated: Bool
    ) -> Bool {
        if !registeredContainers.isEmpty {
            return Set(registeredContainers)
                .isSubset(of: Set(stoppedContainers))
        }
        return runtimeTerminated
    }

    /// 点按关闭角标关闭运行中客人：复用卸载的先停路径
    /// ——MultitaskManager.terminateApps 真关窗（虚拟
    /// closeWindow 杀进程 / 原生发关闭请求）并等退出
    /// 清理注销，再清运行时状态。真停后刷新运行集合，
    /// 角标随注销消失（通知刷新为第二重保障）；没真
    /// 停（无宿主窗口 / 超时仍活着）角标保留、记日志
    /// 并经 actionError 弹窗，不静默、不先消角标。重
    /// 复点按由 closingGuestIDs 门挡住（关闭等待期间
    /// 角标转圈）。
    @MainActor
    func closeRunningGuest(
        _ app: InstalledAppListItem,
        runtimeService: (any RuntimeService)?
    ) async {
        guard !closingGuestIDs.contains(app.id) else { return }
        closingGuestIDs.insert(app.id)
        defer { closingGuestIDs.remove(app.id) }
        let containers = Self.containersToClose(
            info: guestMenuInfo[app.id]
        )
        let registered = containers.filter {
            MultitaskManager.isUsing(container: $0)
        }
        let stopped = await MultitaskManager.terminateApps(
            containers: containers
        )
        var runtimeTerminated = false
        var runtimeError: Error? = nil
        // 舞台没真停时不清运行时状态：客人还活着，状态
        // 必须与之一致（也避免 terminateGuest 对同一批
        // 容器再等一轮）。
        let stageStopped = registered.isEmpty
            || Set(registered).isSubset(of: Set(stopped))
        if stageStopped, let runtimeService {
            do {
                try await runtimeService.terminateGuest(
                    bundleID: app.id
                )
                runtimeTerminated = true
            } catch {
                // 舞台已停时运行时表可能本就无记录
                // （notRunning），不单独判失败；两者都
                // 没停成时才把错误带进失败反馈。
                runtimeError = error
            }
        }
        refreshRunningContainers()
        if Self.closeSucceeded(
            registeredContainers: registered,
            stoppedContainers: stopped,
            runtimeTerminated: runtimeTerminated
        ) {
            UnifiedLogger.shared.info(
                "关闭运行中客人（\(app.id)，停容器 \(stopped.count) 个）",
                category: .runtime
            )
            return
        }
        let message = String(
            format: LS("home.running.close.failed"),
            app.name
        )
        if let runtimeError {
            UnifiedLogger.shared.error(
                runtimeError,
                context: "关闭运行中客人失败（\(app.id)）",
                category: .runtime
            )
        } else {
            UnifiedLogger.shared.warning(
                presentedMessage: message,
                context: "关闭运行中客人失败（\(app.id)：无运行容器）",
                category: .runtime
            )
        }
        actionError = message
    }

    var filteredApps: [InstalledAppListItem] {
        HomeAppListFilter.visibleApps(
            apps,
            searchText: searchText,
            showHidden: showHiddenApps,
            sortMode: sortMode,
            manualOrder: manualOrder
        )
    }

    /// 名称升序口径（兼容既有读取）：手动模式下为
    /// true 仅作旧口径占位，显示序以 sortMode 为准。
    var sortAscending: Bool {
        sortMode != .nameDescending
    }

    /// 当前是否可拖动排序：搜索中禁用（子集重排会
    /// 产生歧义，视图给视觉 / 无障碍说明）；其余
    /// 布局（列表 / 卡片网格 / 图标网格）与排序模式
    /// 均可拖，名称模式下首次拖动自动切手动。
    var canReorder: Bool {
        searchText.isEmpty
    }

    /// 可见集的普通 / 隐藏分区（srv 2026-12-10）：隐藏
    /// 应用显示时另起一行专门显示、不混排、无标签，视图
    /// 按此切分断行；隐藏 / 取消隐藏经 `apps` 派生即时
    /// 重排到所属区。
    var filteredSections: (
        regular: [InstalledAppListItem],
        hidden: [InstalledAppListItem]
    ) {
        HomeAppListFilter.sections(filteredApps)
    }

    /// 底部计数口径（纯函数，单测钉死；srv 2026-12-10）：
    /// 只计当前可见 / 已解锁应用——隐藏应用未解锁
    /// （`showHiddenApps == false`）不计，解锁显示后计入，
    /// 重新隐藏后不计；搜索不影响，不单独显示隐藏数。
    static func bottomCount(
        apps: [InstalledAppListItem],
        showHiddenApps: Bool
    ) -> Int {
        showHiddenApps
            ? apps.count
            : apps.filter { !$0.isHidden }.count
    }

    /// 底部计数，与隐藏应用显示状态联动（见上）。
    var bottomCount: Int {
        Self.bottomCount(apps: apps, showHiddenApps: showHiddenApps)
    }

    /// 设置布局并持久化（既有 homeAppLayout 键，值
    /// "list" / "grid" / "icons"，旧值兼容）。
    func setLayout(_ newLayout: AppCard.Layout) {
        layout = newLayout
        switch newLayout {
        case .list: configuration.homeAppLayout = "list"
        case .grid: configuration.homeAppLayout = "grid"
        case .icons: configuration.homeAppLayout = "icons"
        }
    }

    /// 设置客人应用图标尺寸档位并持久化（homeIconSize 键，
    /// 值 "small" / "medium" / "large"，未知值读回退中档）。
    func setIconSize(_ newSize: AppCard.IconSize) {
        iconSize = newSize
        configuration.homeIconSize = newSize.storageValue
    }

    /// 设置图标网格列数并持久化（homeIconGridColumns 键，
    /// 3–7，越界钳制到最近档；默认 5 列，P8-063）。
    func setIconGridColumns(_ columns: Int) {
        let clamped = min(max(columns, 3), 7)
        iconGridColumns = clamped
        configuration.homeIconGridColumns = clamped
    }

    /// 设置图标网格图标缩放并持久化（homeIconGridScale 键，
    /// 0.7–1.0，越界钳制；默认 1.0，P8-063）。
    func setIconGridScale(_ scale: Double) {
        let clamped = min(max(scale, 0.7), 1.0)
        iconGridScale = clamped
        configuration.homeIconGridScale = clamped
    }

    /// 设置排序模式并持久化：升 / 降序同步回写旧
    /// homeSortAscending 键；切手动不改旧键、更不
    /// 改写已存手动序（升 / 降序只是显示口径，切回
    /// 手动恢复原手动序）。手动序为空时切手动以当前
    /// 全集显示序为种子落盘，图标不跳位。
    func setSortMode(_ mode: HomeSortMode) {
        if mode == .manual, manualOrder.isEmpty {
            manualOrder = HomeAppListFilter.seedOrder(
                apps, sortMode: sortMode, manualOrder: manualOrder
            )
            configuration.homeManualOrder = manualOrder
        }
        sortMode = mode
        configuration.homeSortMode = mode.rawValue
        switch mode {
        case .nameAscending:
            configuration.homeSortAscending = true
        case .nameDescending:
            configuration.homeSortAscending = false
        case .manual:
            break
        }
    }

    /// 设置名称排序方向（既有入口兼容）：等价于切到
    /// 对应名称模式，手动序存储不受影响。
    func setSortAscending(_ ascending: Bool) {
        setSortMode(ascending ? .nameAscending : .nameDescending)
    }

    /// 长按拖动重排一步（悬停实时移动 / 落点确认共用）：
    /// 只在同区（普通 / 隐藏）内移动，跨区返回 false
    /// 不接受、视图回弹；搜索中一律不接受。名称模式
    /// 下首次拖动以当前全集显示序为种子切到手动，
    /// 再应用本次移动，图标不跳位。返回是否接受本次
    /// 拖放（同区即接受，哪怕位置未变，防落点回弹
    /// 误判）；顺序真变化才写盘。
    @discardableResult
    func moveApp(draggedID: String, toTargetID targetID: String) -> Bool {
        guard canReorder,
              let dragged = apps.first(where: { $0.id == draggedID }),
              let target = apps.first(where: { $0.id == targetID }),
              dragged.isHidden == target.isHidden
        else { return false }
        // 种子 / 对账先行：手动序须覆盖全集，区内
        // 显示序才与全序占位对得上（新装未对账时
        // 显示在区尾，种子 / 对账后同样在区尾）。
        var order = manualOrder
        if sortMode != .manual {
            order = HomeAppListFilter.seedOrder(
                apps, sortMode: sortMode, manualOrder: manualOrder
            )
        } else {
            order = HomeManualOrder.reconciled(
                stored: order,
                installedIDs: apps
                    .sorted {
                        $0.name.localizedCaseInsensitiveCompare($1.name)
                            == .orderedAscending
                    }
                    .map(\.id)
            )
        }
        let sections = filteredSections
        let sectionIDs = (dragged.isHidden
            ? sections.hidden : sections.regular).map(\.id)
        guard let moved = HomeManualOrder.applyingMove(
            order: order,
            draggedID: draggedID,
            targetID: targetID,
            sectionIDs: sectionIDs
        ) else { return false }
        if sortMode != .manual {
            sortMode = .manual
            configuration.homeSortMode = HomeSortMode.manual.rawValue
        }
        if moved != manualOrder {
            manualOrder = moved
            configuration.homeManualOrder = moved
        }
        return true
    }

    /// 无障碍前移 / 后移一位（区内相邻，不跨区、
    /// 搜索中禁用）：与拖动共用 moveApp 口径。
    @discardableResult
    func moveAppByOffset(id: String, offset: Int) -> Bool {
        guard canReorder,
              let app = apps.first(where: { $0.id == id })
        else { return false }
        let sections = filteredSections
        let sectionIDs = (app.isHidden
            ? sections.hidden : sections.regular).map(\.id)
        guard let targetID = HomeManualOrder.adjacentTarget(
            sectionIDs: sectionIDs, id: id, offset: offset
        ) else { return false }
        return moveApp(draggedID: id, toTargetID: targetID)
    }

    /// 加载对账：新装客人追加手动序末尾、已卸载残留
    /// 序清理，变化才写盘。已安装集为空时不清理
    /// （数据库瞬时为空不该抹掉整条手动序；真卸载
    /// 走 deleteGuest 即时移除）。手动序为空且从未
    /// 拖过时不种序：名称模式显示不受影响，切手动
    /// / 首次拖动时再以当时显示序为种子。
    func reconcileManualOrder(installed: [InstalledAppListItem]) {
        guard !installed.isEmpty, !manualOrder.isEmpty else { return }
        let reconciled = HomeManualOrder.reconciled(
            stored: manualOrder,
            installedIDs: installed.map(\.id)
        )
        guard reconciled != manualOrder else { return }
        manualOrder = reconciled
        configuration.homeManualOrder = reconciled
    }

    /// 卸载即时清理残留序（deleteGuest 成功后调用）。
    func removeFromManualOrder(id: String) {
        let cleaned = HomeManualOrder.removing(manualOrder, id: id)
        guard cleaned != manualOrder else { return }
        manualOrder = cleaned
        configuration.homeManualOrder = cleaned
    }

    func dismissHint() {
        isHintVisible = false
        configuration.homeHiddenAppsHintDismissed = true
    }

    /// 三击底部计数（P8-018）：已显示时直接隐藏（免验证）；
    /// 显示前走设备主人验证（面容 / 指纹 + 设备密码回退），
    /// 失败 / 取消不显示并给可见反馈，不静默。
    @MainActor
    func toggleHiddenAppsVisibility() async {
        if showHiddenApps {
            withAnimation(.easeInOut(duration: 0.2)) {
                showHiddenApps = false
            }
            return
        }
        guard await authenticateForHiddenAccess(unlocksHiddenApps: false)
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            showHiddenApps = true
        }
    }

    /// 受保护动作（显示隐藏应用 / 启动锁定应用 / 取消隐藏）
    /// 的统一验证门。已解锁（隐藏应用已显示）时不再重复
    /// 验证，与原版 `isHiddenAppUnlocked` 全局解锁一致；
    /// 成功后置解锁态。失败 / 取消写 `actionError` 弹窗。
    @MainActor
    func authenticateForHiddenAccess(unlocksHiddenApps: Bool = true) async -> Bool {
        if showHiddenApps { return true }
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        switch await authenticator.authenticate(reason: LS("home.auth.reason")) {
        case .authenticated:
            // 三击路径由调用方带动画置位，其余路径直接解锁。
            if unlocksHiddenApps { showHiddenApps = true }
            return true
        case .cancelled:
            let message = LS("home.auth.cancelled")
            UnifiedLogger.shared.warning(
                presentedMessage: message,
                context: "受保护应用验证取消",
                category: .runtime
            )
            actionError = message
            return false
        case .failed(let detail):
            let message = LS("home.auth.failed")
                .replacingOccurrences(of: "%@", with: detail ?? "")
            UnifiedLogger.shared.error(
                presentedMessage: message,
                context: "受保护应用验证失败",
                category: .runtime
            )
            actionError = message
            return false
        }
    }

    /// 加载首页数据：证书横幅 + guest 应用列表（图标与 plist
    /// 显隐在后台扫描 bundle 后合并，数据库图标优先）。
    /// P8-015：经 ReloadGate 合并——加载中再来的重载请求
    /// （安装完成通知 / 回前台 / sheet 关闭等）只补跑一次。
    @MainActor
    func load(
        database: DatabaseStack?,
        certificateService: (any CertificateService)?,
        appStateExpiry: Date?
    ) async {
        guard reloadGate.request() else { return }
        repeat {
            await loadOnce(
                database: database,
                certificateService: certificateService,
                appStateExpiry: appStateExpiry
            )
        } while reloadGate.finish()
    }

    @MainActor
    private func loadOnce(
        database: DatabaseStack?,
        certificateService: (any CertificateService)?,
        appStateExpiry: Date?
    ) async {
        if !configuration.showCertificateExpiryBanner {
            certBanner = .hidden
        } else if let expiry = appStateExpiry {
            certBanner = CertBannerState.make(expiryDate: expiry)
        } else if let certificateService {
            do {
                if let expiry = try await certificateService.nextCertificateExpiry() {
                    certBanner = CertBannerState.make(expiryDate: expiry)
                }
            } catch {
                // 证书查询失败不阻塞首页：横幅保持隐藏，
                // 但记 warning 日志供诊断（P8-023）。
                UnifiedLogger.shared.warning(
                    presentedMessage: error.localizedDescription,
                    context: "首页证书到期查询失败",
                    category: .signing
                )
            }
        }
        guard let database else { return }
        do {
            var items = try await fetchInstalledApps(database: database, target: .guest)
            let bundleInfo = await Task.detached(priority: .userInitiated) {
                // 一次扫描同时取显隐、锁定（P8-018）与长按
                // 菜单快照（共享 / 容器），与
                // GuestAppFiles.guestHiddenStates 同口径。
                // 同 Bundle ID 私有与共享 bundle 并存时菜单
                // 快照取私有（可卸载 / 可开数据文件夹）。
                var hidden: [String: Bool] = [:]
                var locked: [String: Bool] = [:]
                var menuInfo: [String: GuestAppMenuInfo] = [:]
                for record in GuestAppRecord.scanAll(paths: .standard) {
                    hidden[record.id] = (hidden[record.id] ?? false) || record.isHidden
                    locked[record.id] = (locked[record.id] ?? false) || record.isLocked
                    if menuInfo[record.id] == nil
                        || (menuInfo[record.id]?.isShared == true
                            && !record.isShared) {
                        menuInfo[record.id] = GuestAppMenuInfo(
                            bundlePath: record.bundlePath,
                            isShared: record.isShared,
                            containers: record.containers.map {
                                GuestMenuContainer(
                                    id: $0.folderName,
                                    name: $0.name,
                                    isShared: $0.isShared
                                )
                            }
                        )
                    }
                }
                return (
                    icons: GuestAppFiles.guestIcons(),
                    hidden: hidden,
                    locked: locked,
                    menuInfo: menuInfo
                )
            }.value
            guestMenuInfo = bundleInfo.menuInfo
            refreshRunningContainers()
            for index in items.indices {
                if items[index].iconData == nil {
                    items[index].iconData = bundleInfo.icons[items[index].id]
                }
                items[index].isHidden = items[index].isHidden
                    || (bundleInfo.hidden[items[index].id] ?? false)
                items[index].isLocked = bundleInfo.locked[items[index].id] ?? false
            }
            apps = items
            // 手动序对账（items 为数据库名称升序取序）：
            // 新装追加末尾、残留清理，重启后序仍对得上。
            reconcileManualOrder(installed: items)
            appsLoadError = nil
        } catch {
            UnifiedLogger.shared.error(error, context: "首页应用列表加载失败", category: .database)
            appsLoadError = error.localizedDescription
        }
    }

    /// 启动客人应用（点按卡片，经典重启动 + 签名，
    /// RuntimeService 真路径；无 mode 调用保持兼容）。
    @MainActor
    func launch(_ app: InstalledAppListItem, runtimeService: (any RuntimeService)?) async {
        guard let runtimeService else { return }
        guard await authenticateIfLocked(app) else { return }
        do {
            try await runtimeService.launchGuest(bundleID: app.id)
        } catch {
            // 启动失败已在 RuntimeServiceImpl 记 error 日志，
            // 此处只弹窗呈现（P8-023）。
            actionError = error.localizedDescription
        }
    }

    /// 按指定模式启动客人应用（长按菜单单任务 / 多任务 /
    /// 小窗口，原版 runApp 的模式项）。
    @MainActor
    func launch(
        _ app: InstalledAppListItem,
        mode: GuestLaunchMode,
        runtimeService: (any RuntimeService)?
    ) async {
        guard let runtimeService else { return }
        guard await authenticateIfLocked(app) else { return }
        do {
            try await runtimeService.launchGuest(
                bundleID: app.id, mode: mode
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// P8-018：锁定应用启动前验证（原版 banner / 网格
    /// 同口径）；隐藏应用只在已验证显示后可达。
    @MainActor
    private func authenticateIfLocked(
        _ app: InstalledAppListItem
    ) async -> Bool {
        guard app.isLocked else { return true }
        return await authenticateForHiddenAccess()
    }

    /// 容器单选组切换当前容器（>1 个容器时，原版
    /// uiSelectedContainer）：重排 LCContainers 置首，
    /// 成功后就地更新菜单快照打勾；失败如实弹窗。
    @MainActor
    func selectContainer(
        _ app: InstalledAppListItem,
        folderName: String
    ) async {
        guard let info = guestMenuInfo[app.id],
              info.currentContainer?.id != folderName else { return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try GuestHomeScreenActions.selectContainer(
                    bundlePath: info.bundlePath,
                    folderName: folderName
                )
            }.value
            var updated = info
            if let index = updated.containers.firstIndex(
                where: { $0.id == folderName }
            ) {
                let selected = updated.containers.remove(at: index)
                updated.containers.insert(selected, at: 0)
                guestMenuInfo[app.id] = updated
            }
        } catch {
            UnifiedLogger.shared.error(
                error,
                context: "切换客人容器失败（\(app.id)）",
                category: .runtime
            )
            actionError = error.localizedDescription
        }
    }

    /// 添加到主屏幕的保存图标 / 创建 App Clip 入口：
    /// iOS 18+ 先弹样式选择（浅 / 深 / 原始，原版同），
    /// 以下直接浅色执行。
    func requestIconStyle(
        _ app: InstalledAppListItem,
        purpose: GuestIconStylePurpose
    ) {
        let request = GuestIconStyleRequest(app: app, purpose: purpose)
        if #available(iOS 18.0, *) {
            pendingIconStyleRequest = request
        } else {
            performIconStyleRequest(request, style: .Light)
        }
    }

    /// 按所选样式执行保存图标（生成 PNG → 文档选择器
    /// 导出）或创建 App Clip（生成描述文件 → Safari
    /// 安装）。bundle 不在磁盘 / 生成失败如实弹窗。
    func performIconStyleRequest(
        _ request: GuestIconStyleRequest,
        style: GeneratedIconStyle
    ) {
        pendingIconStyleRequest = nil
        let app = request.app
        guard let info = guestMenuInfo[app.id] else {
            let message = request.purpose == .saveIcon
                ? String(localized: "Could not save the app icon")
                : String(localized: "Could not create the App Clip")
            UnifiedLogger.shared.warning(
                presentedMessage: message,
                context: "客人 bundle 不在磁盘（\(app.id)）",
                category: .runtime
            )
            actionError = message
            return
        }
        do {
            // 样式弹窗关闭动画结束后再呈现导出 / Safari，
            // 同一轮呈现会被 SwiftUI 吞掉。
            switch request.purpose {
            case .saveIcon:
                let fileURL = try GuestHomeScreenActions
                    .writeIconExportFile(
                        bundlePath: info.bundlePath,
                        displayName: app.name,
                        style: style
                    )
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    iconExportFile = GuestIconExportFile(url: fileURL)
                }
            case .createAppClip:
                let url = try GuestHomeScreenActions
                    .webClipInstallURL(
                        bundlePath: info.bundlePath,
                        containerFolderName: info.currentContainer?.id,
                        style: style
                    )
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    webClipInstall = GuestWebClipInstall(url: url)
                }
            }
        } catch {
            UnifiedLogger.shared.error(
                error,
                context: "添加到主屏幕失败（\(app.id)）",
                category: .runtime
            )
            actionError = error.localizedDescription
        }
    }

    /// 图标导出结束（完成 / 取消 / sheet 关闭）：清理
    /// 临时目录并关闭选择器。
    func finishIconExport() {
        if let file = iconExportFile {
            try? FileManager.default.removeItem(
                at: file.url.deletingLastPathComponent()
            )
        }
        iconExportFile = nil
    }

    /// 打开数据文件夹（P8-019，原版 openDataFolder）：
    /// 当前指定私有容器经 shareddocuments:// 跳 Files。
    /// 共享容器 / 无当前指定 / 打开失败如实弹窗，不假装
    /// 已打开（原版共享或无容器时不出现该项；本菜单同步
    /// 构建拿不到容器状态，点击时判定）。
    @MainActor
    func openDataFolder(
        _ app: InstalledAppListItem,
        containerService: (any ContainerService)?
    ) async {
        guard let containerService else { return }
        do {
            let containers = try await containerService.listContainers()
            let currentIDs = ContainerAssignment.currentContainerIDs(
                bundleID: app.id, containers: containers
            )
            let url = containers
                .filter { currentIDs.contains($0.id) }
                .compactMap { ContainerAssignment.dataFolderURL(container: $0) }
                .first
            guard let url, await UIApplication.shared.open(url) else {
                let message = LS("home.menu.open.data.folder.unavailable")
                UnifiedLogger.shared.warning(
                    presentedMessage: message,
                    context: "打开数据文件夹失败（\(app.id)）",
                    category: .runtime
                )
                actionError = message
                return
            }
        } catch {
            UnifiedLogger.shared.error(error, context: "首页应用操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
        }
    }

    /// 复制启动链接（P8-019，原版 copyLaunchUrl）：客人
    /// 记录扫描取 bundle 文件夹名与当前容器，拼
    /// livestore://livestore-launch 深链写剪贴板；记录
    /// 不存在如实弹窗。成功静默（与原版一致）。
    @MainActor
    func copyLaunchURL(_ app: InstalledAppListItem) async {
        let link = await Task.detached(priority: .userInitiated) {
            GuestAppRecord.scanAll(paths: .standard)
                .first { $0.id == app.id }
                .flatMap {
                    GuestLaunchURL.string(
                        relativeBundlePath: $0.relativeBundlePath,
                        containerFolderName: $0.currentContainer?.folderName
                    )
                }
        }.value
        guard let link else {
            let message = LS("home.menu.copy.launch.url.failed")
            UnifiedLogger.shared.warning(
                presentedMessage: message,
                context: "复制启动链接失败（\(app.id)）",
                category: .runtime
            )
            actionError = message
            return
        }
        UIPasteboard.general.string = link
    }

    /// 隐藏 / 取消隐藏：数据库与客人 plist 同步写，任一失败
    /// 都如实报错并重读列表，不假装已切换。
    @MainActor
    func setHidden(
        _ app: InstalledAppListItem,
        hidden: Bool,
        database: DatabaseStack?,
        certificateService: (any CertificateService)?,
        appStateExpiry: Date?
    ) async {
        // P8-018：取消隐藏前验证（原版取消锁定同口径）；
        // 菜单仅在已验证显示后可达，此为纵深门。
        if !hidden && app.isHidden {
            guard await authenticateForHiddenAccess() else { return }
        }
        guard let database else { return }
        do {
            _ = try await database.setAppHidden(bundleID: app.id, hidden: hidden)
            _ = try GuestAppFiles.setGuestHidden(bundleID: app.id, hidden: hidden)
            await load(
                database: database,
                certificateService: certificateService,
                appStateExpiry: appStateExpiry
            )
        } catch {
            UnifiedLogger.shared.error(error, context: "首页应用操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
        }
    }

    /// 卸载客人应用（原版 uninstall，共享 / 私有 bundle
    /// 同等对待）：运行中先停（舞台容器关窗注销 + 运行时
    /// 状态清除），再删 bundle 本体（两根全扫）+ 数据库
    /// 记录；deleteData 为 true 时再经容器服务删全部容器
    /// 数据文件夹（共享 / 私有数据根都查，第二段确认选
    /// 「删除」），为 false 时数据文件夹原样保留。
    /// bundle 删除失败不删记录、不删数据；数据删除失败
    /// 时应用已删，如实弹窗说明，不假装全部完成。成功后
    /// 就地移除列表行（计数随 apps 派生即时更新）再重载
    /// 校准，并发布小组件快照。
    @MainActor
    func deleteGuest(
        _ app: InstalledAppListItem,
        deleteData: Bool,
        containerService: (any ContainerService)?,
        database: DatabaseStack?,
        certificateService: (any CertificateService)?,
        appStateExpiry: Date?,
        runtimeService: (any RuntimeService)? = nil,
        publishWidgetData: (@Sendable () async -> Void)? = nil
    ) async {
        guard let database else { return }
        // 容器全集须在删 bundle 前取：菜单快照 + 实扫
        // 记录合并（共享 / 私有同 Bundle ID 并存时快照
        // 只含私有优先一份，见 GuestUninstallPlan）。
        let scannedContainerIDs = GuestAppRecord.scanAll(
            paths: .standard
        )
        .filter { $0.id == app.id }
        .flatMap { $0.containers.map(\.folderName) }
        let containerIDs = GuestUninstallPlan.containerIDs(
            snapshot: guestMenuInfo[app.id]?.containers.map(\.id) ?? [],
            scanned: scannedContainerIDs
        )
        // 运行中先停再删：舞台容器关窗 + 注销（运行点随
        // MultitaskRunningAppsChanged 刷新）；运行时状态
        // 表一并清（未运行抛 notRunning，非失败，忽略）。
        _ = await MultitaskManager.terminateApps(
            containers: containerIDs
        )
        if let runtimeService {
            try? await runtimeService.terminateGuest(
                bundleID: app.id
            )
        }
        do {
            _ = try GuestAppFiles.deleteGuestBundles(bundleID: app.id)
            _ = try await database.deleteInstalledApp(bundleID: app.id)
        } catch {
            UnifiedLogger.shared.error(error, context: "首页应用操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
            return
        }
        // 就地移除：列表与底部计数即时更新，不等重载
        // 返回（重载随后校准全表）。
        apps.removeAll { $0.id == app.id }
        guestMenuInfo.removeValue(forKey: app.id)
        // 手动序残留即时清理（重载对账为第二重保障）。
        removeFromManualOrder(id: app.id)
        var dataError: Error? = nil
        if deleteData {
            if let containerService {
                for containerID in containerIDs {
                    // 文件夹已不在磁盘的容器跳过（服务会对
                    // 不存在目录抛 notFound，那不是删除失败）。
                    let paths = RuntimePaths.standard
                    let exists = [paths.dataPath, paths.lcGroupDataPath]
                        .contains {
                            FileManager.default.fileExists(
                                atPath: $0.appendingPathComponent(containerID).path
                            )
                        }
                    guard exists else { continue }
                    do {
                        try await containerService.deleteContainer(
                            containerID: containerID, deleteData: true
                        )
                    } catch {
                        dataError = dataError ?? error
                    }
                }
            } else if !containerIDs.isEmpty {
                // 选了删数据但容器服务未接线：数据实际保留，
                // 如实报错，不假装删干净。
                dataError = AppError.storage(
                    reason: LS("home.uninstall.data.unavailable")
                )
            }
        }
        await load(
            database: database,
            certificateService: certificateService,
            appStateExpiry: appStateExpiry
        )
        // 小组件快照随记录变化发布（与安装 / 刷新完成
        // 同挂点语义；发布失败只记日志，不阻断卸载结果）。
        if let publishWidgetData {
            await publishWidgetData()
        }
        if let dataError {
            UnifiedLogger.shared.error(
                dataError,
                context: "删除客人数据失败（\(app.id)）",
                category: .runtime
            )
            actionError = dataError.localizedDescription
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    /// 软件源共享状态（与源页同一 updates 列表）：
    /// 可更新客人在图标下方中间显更新箭头，点按直接
    /// 更新；更新中同位置显进度条。
    @EnvironmentObject private var sourceManager: SourceManagerViewModel
    @StateObject private var viewModel: HomeViewModel

    private let certificateService: (any CertificateService)?
    private let installationService: (any InstallationService)?
    private let runtimeService: (any RuntimeService)?
    /// JIT 启用回调（P8-053：转交 ID 签页启用 JIT 菜单）；
    /// 可选注入，未注入时该项不出现。UI 只持闭包，不直接
    /// 引用 Features Store 类型（架构规则）。
    private let enableJITAction: ((String) async throws -> Void)?
    private let database: DatabaseStack?
    private let configuration: Configuration
    private let accountViewModel: AccountViewModel?
    private let settingsViewModel: SettingsDetailViewModel?
    /// 容器服务（长按菜单数据文件夹 / 删数据 / 客人设置
    /// sheet）；可选注入，未注入时对应菜单项不出现，
    /// 不破坏现有调用点。
    /// 接线：ContentRootView 传 container.containerService。
    private let containerService: (any ContainerService)?
    /// 重新排序模式（srv 2026-12-10）：合并菜单入口进入，
    /// 图标抖动、点按启动；长按菜单入口已按 srv 2026-12-11
    /// 要求隐藏（P8-045），只留合并菜单入口与直接长按拖动。
    /// 与长按菜单停用、关闭角标隐藏，长按拖动区内
    /// 重排；「完成」退出。直接长按拖动（不经此模式）
    /// 同样可用，手势优先级见 appCard。
    @State private var isReordering = false
    /// 排列弹出面板（P8-065）：原系统 Menu 放不了滑块，
    /// 图标大小被拆成灰字 + −/+ 三行；改面板后滑块可拖。
    @State private var showArrangePanel = false
    /// 正在拖动的客人 Bundle ID（拖动预览出现置位；
    /// 松手 / 取消 / 落点 / 卡消失 / 上下文重置多路
    /// 清除，见 HomeDragDimState）：原位半透明占位，
    /// 拖动中全部关闭角标隐藏不响应，防第二指误触。
    @State private var draggingID: String? = nil
    /// 手指当前按住的客人卡 Bundle ID（按压追踪置位 /
    /// 复位）：拖动预览 onAppear 可能迟于松手到达
    /// （菜单胜出后系统补建预览），此时不得再置蒙版，
    /// 否则松手后灰蒙版卡住、长按另一图标才恢复。
    @State private var pressingCardID: String? = nil
    /// 自动续签蜂窝确认动作（srv 2026-12-10）：黄色药丸点按
    /// 弹确认后，「执行转跳续签」/「取消」回调到状态机；
    /// 未注入时无操作（药丸仍按 AppState 提醒态呈现）。
    /// 接线：ContentRootView 传 container.autoRenewService。
    private let onAutoRenewConfirm: () -> Void
    private let onAutoRenewCancel: () -> Void

    /// 点按药丸进 ID 签页（无提醒/已取消确认时）。
    @State private var showIDSignPage = false
    /// 蜂窝转跳确认弹窗（提醒未取消时点按药丸优先弹出）。
    @State private var showAutoRenewPrompt = false
    /// 本次源更新是否由首页箭头发起：失败弹窗只认首页
    /// 发起的更新，源页动作的错误仍由源页自己弹窗，
    /// 不在首页重复呈现。更新结束（成功 / 取消）复位。
    @State private var didInitiateSourceUpdate = false

    /// 创建首页视图。服务均为可选注入；未注入时各业务区显示
    /// 真实空态，对应菜单动作不出现，不填演示数据。
    init(
        certificateService: (any CertificateService)? = nil,
        installationService: (any InstallationService)? = nil,
        runtimeService: (any RuntimeService)? = nil,
        enableJITAction: ((String) async throws -> Void)? = nil,
        database: DatabaseStack? = nil,
        configuration: Configuration = Configuration(),
        accountViewModel: AccountViewModel? = nil,
        settingsViewModel: SettingsDetailViewModel? = nil,
        containerService: (any ContainerService)? = nil,
        onAutoRenewConfirm: @escaping () -> Void = {},
        onAutoRenewCancel: @escaping () -> Void = {}
    ) {
        self.certificateService = certificateService
        self.installationService = installationService
        self.runtimeService = runtimeService
        self.enableJITAction = enableJITAction
        self.database = database
        self.configuration = configuration
        self.accountViewModel = accountViewModel
        self.settingsViewModel = settingsViewModel
        self.containerService = containerService
        self.onAutoRenewConfirm = onAutoRenewConfirm
        self.onAutoRenewCancel = onAutoRenewCancel
        _viewModel = StateObject(wrappedValue: HomeViewModel(configuration: configuration))
    }

    /// 取消全部进行中的下载（下载细线行尾 ×）：
    /// 逐个走安装服务真取消（中断下载 / 阶段检查点
    /// 中止）；进度条目立即清除，细线随之消失。
    /// 管线单飞，正常只有一个任务；进度字典残留多条
    /// 时一并取消，不留无入口的在途任务。
    private func cancelAllDownloads() {
        let taskIDs = Array(appState.downloadProgressByTask.keys)
        for taskID in taskIDs {
            appState.downloadProgressByTask.removeValue(forKey: taskID)
            if let installationService {
                Task { await installationService.cancelInstall(taskID: taskID) }
            }
        }
        // 排队中的安装没有任务 id，不在上面循环里；一并清掉
        //（P8-057），否则「取消全部」后它们还会依次装下去。
        if let installationService {
            Task { await installationService.cancelAllInstalls() }
        }
    }

    /// 下载细线进度：全部任务按字节加权的总进度（已写字节之和 /
    /// 总字节之和）；总长未知的任务不计入；无已知总长的任务时
    /// 为 nil（细线隐藏）。单任务时与该任务自身进度相同。
    private var downloadLineProgress: Double? {
        var writtenBytes: Int64 = 0
        var totalBytes: Int64 = 0
        for progress in appState.downloadProgressByTask.values {
            guard let taskTotal = progress.totalBytes, taskTotal > 0 else { continue }
            writtenBytes += progress.writtenBytes
            totalBytes += taskTotal
        }
        guard totalBytes > 0 else { return nil }
        return min(1, max(0, Double(writtenBytes) / Double(totalBytes)))
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // 顶栏（含「ID签」药丸）固定置顶，不随内容滚动。
                topBar
                    .padding(.init(top: 4, leading: 16, bottom: 8, trailing: 16))
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        AppSearchBar(text: $viewModel.searchText, placeholder: LS("home.search.placeholder"))
                        // 排序状态行：重新排序模式给拖动提示
                        // 与「完成」；搜索中明示拖动禁用
                        // （子集重排歧义），清空搜索恢复。
                        if isReordering {
                            reorderBar
                        } else if !viewModel.searchText.isEmpty {
                            Text(LS("home.reorder.search.disabled"))
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryLabel)
                                .accessibilityLabel(
                                    LS("home.reorder.search.disabled")
                                )
                        }
                        // 下载细线：仅在有进行中的下载时出现（真实进度），
                        // 行尾 × 取消全部进行中的下载。
                        AppDownloadLine(progress: downloadLineProgress, onCancel: cancelAllDownloads)
                        switch viewModel.certBanner {
                        case .warning:
                            AppCertBanner(variant: .expiring)
                        case .expired:
                            AppCertBanner(variant: .expired)
                        case .hidden:
                            EmptyView()
                        }
                        if viewModel.isHintVisible {
                            AppHintRow(text: LS("home.hint.hidden.apps")) {
                                viewModel.dismissHint()
                            }
                        }
                        appsList
                            .animation(
                                .easeInOut(duration: 0.2),
                                value: viewModel.iconSize
                            )
                            // 拖动悬停实时重排 / 切排序模式时
                            // 图标平滑让位，不瞬移。
                            .animation(
                                .easeInOut(duration: 0.2),
                                value: viewModel.manualOrder
                            )
                            .animation(
                                .easeInOut(duration: 0.2),
                                value: viewModel.sortMode
                            )
                        // 底部计数：只计当前可见 / 已解锁
                        // 应用（未解锁隐藏不计）；三击显隐
                        // 隐藏应用手势保留。
                        AppBottomCount(visibleCount: viewModel.bottomCount)
                        .padding(.top, 8)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 3) {
                            // P8-018：显示前设备主人验证，
                            // 隐藏免验证（见 ViewModel）。
                            Task { await viewModel.toggleHiddenAppsVisibility() }
                        }
                        .accessibilityLabel(LS("home.bottom.count.accessibility"))
                    }
                    .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
                }
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        // P8-014：根页为主导航栈安装边缘右划返回判定
        //（主设置页除外，见 SettingsView）。
        .interactivePopGestureInstalled()
        // 蒙版兜底清除：进 / 出重新排序模式、首页被
        // 推走（进设置 / 启动客人）时无条件清，任何
        // 残留灰蒙版不带到下一次呈现。
        .onChange(of: isReordering) { _, _ in
            pressingCardID = nil
            applyDragDim(.contextReset, appID: nil)
        }
        .onDisappear {
            pressingCardID = nil
            applyDragDim(.contextReset, appID: nil)
        }
        // P8-015：安装 sheet 关闭即重载（sheet 内装完的
        // 应用立即出现，不等重启）；与安装完成通知 /
        // 数据库保存触发互为冗余，ReloadGate 合并。
        .sheet(
            isPresented: $viewModel.showInstallSheet,
            onDismiss: { reloadApps() }
        ) {
            NavigationStack {
                InstallView(
                    installationService: installationService,
                    certificateService: certificateService
                )
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // 模块半屏（srv 2026-12-10）：与健康半屏 / 安装
        // sheet 同形态，下拉或点上半屏收起；右上角
        // 「签名模块」在 ModuleSheetView 内。
        .sheet(isPresented: $viewModel.showModuleSheet) {
            ModuleSheetView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // 长按菜单「设置」→ 客人设置 sheet（原版
        // LCAppSettingsView 入口）。关闭即重载（与安装
        // sheet 同口径）：隐藏变更已由广播就地生效，
        // 重载校准数据库 / plist OR 合并的最终真相，
        // 并覆盖锁定等其余设置变更；ReloadGate 合并。
        .sheet(
            item: $viewModel.pendingSettingsApp,
            onDismiss: { reloadApps() }
        ) { app in
            GuestAppSettingsView(
                app: app,
                containerService: containerService,
                runtimeService: runtimeService,
                database: database
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // 保存应用图标：UIDocumentPicker 导出生成的 PNG。
        .sheet(
            item: $viewModel.iconExportFile,
            onDismiss: { viewModel.finishIconExport() }
        ) { file in
            GuestDocumentExporterView(fileURL: file.url) {
                viewModel.finishIconExport()
            }
            .ignoresSafeArea()
        }
        // 创建 App Clip：Safari 打开描述文件 data URL 安装
        // （原版 installMdm 全屏 Safari 同款）。
        .fullScreenCover(item: $viewModel.webClipInstall) { install in
            GuestSafariView(url: install.url)
                .ignoresSafeArea()
        }
        // 图标样式选择（iOS 18+，原版
        // promptForGeneratedIconStyle：浅 / 深 / 原始）。
        .confirmationDialog(
            String(localized: "Choose Icon Style"),
            isPresented: Binding(
                get: { viewModel.pendingIconStyleRequest != nil },
                set: { if !$0 { viewModel.pendingIconStyleRequest = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let request = viewModel.pendingIconStyleRequest {
                Button(String(localized: "Light")) {
                    viewModel.performIconStyleRequest(
                        request, style: .Light
                    )
                }
                Button(String(localized: "Dark")) {
                    viewModel.performIconStyleRequest(
                        request, style: .Dark
                    )
                }
                Button(String(localized: "Original")) {
                    viewModel.performIconStyleRequest(
                        request, style: .Original
                    )
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                viewModel.pendingIconStyleRequest = nil
            }
        }
        .appAlert(
            title: LS("home.action.failed.title"),
            isPresented: Binding(
                get: { viewModel.actionError != nil },
                set: { if !$0 { viewModel.actionError = nil } }
            ),
            message: viewModel.actionError
        )
        // 首页箭头发起的源更新失败在此弹窗（源页动作的
        // 错误不经此呈现，见 didInitiateSourceUpdate）。
        // 安装目标选择 sheet 由根视图单点呈现。
        .alert(
            LS("sources.error.title"),
            isPresented: Binding(
                get: {
                    didInitiateSourceUpdate
                        && sourceManager.errorMessage != nil
                },
                set: {
                    if !$0 {
                        didInitiateSourceUpdate = false
                        sourceManager.errorMessage = nil
                    }
                }
            )
        ) {
            Button(LS("common.done"), role: .cancel) {
                didInitiateSourceUpdate = false
                sourceManager.errorMessage = nil
            }
        } message: {
            Text(sourceManager.errorMessage ?? "")
        }
        .onChange(of: sourceManager.installingBundleIdentifiers) { _, _ in
            resetSourceUpdateInitiationIfFinished()
        }
        // 删除第一段确认（原版 uninstall 的
        // confirmUninstall）：确认后有容器数据且容器服务
        // 可达时进第二段问是否删数据，否则直接删。
        .confirmationDialog(
            LS("home.uninstall.confirm.title"),
            isPresented: Binding(
                get: { viewModel.pendingDelete != nil },
                set: { if !$0 { viewModel.pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let app = viewModel.pendingDelete {
                Button(LS("home.menu.uninstall"), role: .destructive) {
                    viewModel.pendingDelete = nil
                    if menuVisibility(for: app).showsDeleteDataPrompt {
                        // 等第一段弹窗关闭动画结束再呈现
                        // 第二段，同一轮呈现会被吞掉。
                        Task { @MainActor in
                            try? await Task.sleep(
                                nanoseconds: 350_000_000
                            )
                            viewModel.pendingDeleteData = app
                        }
                    } else {
                        deleteGuest(app, deleteData: false)
                    }
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                viewModel.pendingDelete = nil
            }
        } message: {
            if let app = viewModel.pendingDelete {
                Text(String(
                    format: LS("home.uninstall.confirm.message"),
                    app.name
                ))
            }
        }
        // 删除第二段确认（原版 deleteData）：删数据 /
        // 保留数据二选一；下滑关闭则整段删除取消。
        .confirmationDialog(
            String(localized: "Delete App Data?"),
            isPresented: Binding(
                get: { viewModel.pendingDeleteData != nil },
                set: { if !$0 { viewModel.pendingDeleteData = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let app = viewModel.pendingDeleteData {
                Button(LS("settings.common.delete"), role: .destructive) {
                    viewModel.pendingDeleteData = nil
                    deleteGuest(app, deleteData: true)
                }
                Button(String(localized: "Keep Data"), role: .cancel) {
                    viewModel.pendingDeleteData = nil
                    deleteGuest(app, deleteData: false)
                }
            }
        } message: {
            if let app = viewModel.pendingDeleteData {
                Text(String(
                    format: String(
                        localized: "Also delete the data folders of %@? This cannot be undone."
                    ),
                    app.name
                ))
            }
        }
        // P8-015：首次出现 / 从子页返回 / 回前台 / 安装
        // 完成通知 / InstalledApp 落盘，任一触发即重载
        //（覆盖文件 / 源 / 链接 / 深链 / 快捷指令全部
        // 安装入口，见 InstalledAppsReload 文件头）。
        .onInstalledAppsMayHaveChanged { reloadApps() }
        // 搜索开始即退出重新排序模式（搜索中拖动禁用，
        // 不留抖动 / 完成按钮与搜索结果并存的歧义态）。
        .onChange(of: viewModel.searchText) { _, text in
            if !text.isEmpty { isReordering = false }
        }
    }

    /// 两段确认落定后执行删除（deleteData 为第二段选择）。
    private func deleteGuest(
        _ app: InstalledAppListItem,
        deleteData: Bool
    ) {
        Task {
            await viewModel.deleteGuest(
                app,
                deleteData: deleteData,
                containerService: containerService,
                database: database,
                certificateService: certificateService,
                appStateExpiry: await appState.certificateExpiryDate,
                runtimeService: runtimeService,
                publishWidgetData: database.map { database in
                    {
                        do {
                            try await WidgetDataPublisher(
                                database: database
                            ).publish()
                        } catch {
                            UnifiedLogger.shared.error(
                                error,
                                context: "卸载后小组件数据发布失败",
                                category: .core
                            )
                        }
                    }
                }
            )
        }
    }

    /// 重载首页列表（合并并发，见 ReloadGate）。
    private func reloadApps() {
        Task {
            await viewModel.load(
                database: database,
                certificateService: certificateService,
                appStateExpiry: await appState.certificateExpiryDate
            )
        }
    }

    /// 「ID签」药丸呈现结论：自动回环开且条件满足时红色
    /// 降为黄色（可一键跳开回环），绿色优先由判定函数
    /// 保证。自动续签黄色提醒的呈现与优先级不变，仍由
    /// `autoRenewReminder` 叠加在药丸之上（见 topBar）。
    private var displayVerdict: HealthVerdict {
        AutoLoopbackDecision.displayVerdict(
            enabled: configuration.isAutoLoopbackEnabled,
            inputs: AutoLoopbackInputs(
                verdict: appState.healthVerdict,
                pairingFileLoaded: appState.pairingFileLoaded,
                networkReachable: appState.networkReachable,
                networkKind: appState.networkKind
            )
        )
    }

    // MARK: - 顶部栏（自由排列圆按钮 + 居中「ID签」状态药丸）

    private var topBar: some View {
        ZStack {
            HStack(spacing: 8) {
                // ＋：安装入口底部 sheet（detents）。
                Button(action: { viewModel.showInstallSheet = true }) {
                    glassIcon("plus", label: LS("home.topbar.install"))
                }
                .buttonStyle(.plain)
                // 模块：打开模块管理半屏（srv 2026-12-10，
                // 不再错接安装页），图标与另三个圆按钮同
                // glassIcon 风格。
                Button(action: { viewModel.showModuleSheet = true }) {
                    glassIcon(
                        "puzzlepiece.extension.fill",
                        label: LS("home.topbar.modules")
                    )
                }
                .buttonStyle(.plain)
                Spacer()
                arrangeButton
                NavigationLink(destination: SettingsView(
                    certificateService: certificateService,
                    accountViewModel: accountViewModel,
                    configuration: configuration,
                    settingsViewModel: settingsViewModel
                )) {
                    glassIcon("gearshape.fill", label: LS("home.topbar.settings"))
                }
            }
            // 居中「ID签」状态药丸（原健康药丸位置）：整个
            // 药丸呼吸（背景 / 描边 / 光晕随健康结论四色，
            // srv 2026-12-10，不再只是圆点呼吸），点击进
            // ID 签页；健康详情在 ID 签页顶部药丸下拉半屏。
            // 自动续签蜂窝提醒时整丸黄色抖动，点按优先弹
            // 转跳确认（本轮已取消则直达 ID 签页，药丸仍
            // 黄色）；确认走现有蜂窝转跳 6 步。
            Button {
                if appState.autoRenewReminder.shouldPromptOnTap {
                    showAutoRenewPrompt = true
                } else {
                    showIDSignPage = true
                }
            } label: {
                HomeIDSignPill(
                    title: LS("home.topbar.idsign"),
                    verdict: displayVerdict,
                    isChecking: appState.isHealthChecking,
                    isRenewalReminder: appState.autoRenewReminder.isPending
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                LS("home.topbar.idsign") + ", "
                    + (appState.autoRenewReminder.isPending
                        ? LS("autoRenew.cellular.prompt.title")
                        : displayVerdict.statusText(
                            isChecking: appState.isHealthChecking
                        ))
            )
        }
        .navigationDestination(isPresented: $showIDSignPage) {
            MyAppsView(
                database: database,
                installationService: installationService,
                configuration: configuration,
                accountViewModel: accountViewModel,
                settingsViewModel: settingsViewModel,
                enableJITAction: enableJITAction
            )
        }
        .appAlert(
            title: LS("autoRenew.cellular.prompt.title"),
            isPresented: $showAutoRenewPrompt,
            message: LS("autoRenew.cellular.prompt.message"),
            actions: [
                AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                    onAutoRenewCancel()
                },
                AppAlertAction(
                    title: LS("autoRenew.cellular.prompt.confirm")
                ) {
                    onAutoRenewConfirm()
                },
            ]
        )
    }

    /// 布局与排序合并菜单（srv UI 清单 5）：顶栏只留一个
    /// 图标（随当前布局变化），菜单内布局三选（列表 /
    /// 卡片网格 / 图标网格，清单 6）、图标网格列数
    /// 3–7 选（仅图标网格布局时显示，在布局 Picker
    /// 下方，P8-063）、客人应用图标尺寸三选（大 / 中 /
    /// 小，srv 2026-12-10）与排序二选（名称升序 /
    /// 降序——核实既有排序能力仅此维度，全部保留），
    /// 当前项带勾选，选择即持久化。
    /// 排列按钮（P8-065）：点开弹出面板。原系统 Menu 放不了
    /// 滑块，图标大小被拆成灰字 + −/+ 三行且拖不动；面板里
    /// 滑块可拖、图标实时跟随。图标网格模式下不显示大/中/小
    /// 档位（网格图标大小由列数与百分比决定，档位只影响圆角
    /// 与名称字号，并列只会混淆）。
    private var arrangeButton: some View {
        Button {
            showArrangePanel = true
        } label: {
            glassIcon(arrangeMenuIcon, label: LS("home.topbar.arrange"))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LS("home.topbar.arrange"))
        .popover(isPresented: $showArrangePanel) {
            arrangePanel
                .presentationCompactAdaptation(.popover)
                // 面板自带液态玻璃底（与顶栏 glassIcon 同款
                // ultraThinMaterial + 白描边），系统 popover
                // 底透明，不叠两层（srv 2026-12-12）。
                .presentationBackground(.clear)
        }
    }

    private var arrangePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            arrangeCaption(LS("home.arrange.layout"))
            Picker(LS("home.arrange.layout"), selection: layoutBinding) {
                Text(LS("home.arrange.layout.list"))
                    .tag(AppCard.Layout.list)
                Text(LS("home.arrange.layout.grid"))
                    .tag(AppCard.Layout.grid)
                Text(LS("home.arrange.layout.icons"))
                    .tag(AppCard.Layout.icons)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            if viewModel.layout == .icons {
                arrangeCaption(LS("home.arrange.icon.grid.columns"))
                Picker(
                    LS("home.arrange.icon.grid.columns"),
                    selection: iconGridColumnsBinding
                ) {
                    ForEach(3...7, id: \.self) { columns in
                        Text(String(
                            format: LS("home.arrange.icon.grid.columns.count"),
                            columns
                        ))
                        .tag(columns)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                HStack(spacing: 8) {
                    Text(LS("home.arrange.icon.grid.scale"))
                        .font(.subheadline)
                    Slider(
                        value: iconGridScaleBinding,
                        in: 0.7...1.0,
                        step: 0.05
                    )
                    .accessibilityLabel(
                        LS("home.arrange.icon.grid.scale")
                    )
                    Text("\(Int(viewModel.iconGridScale * 100))%")
                        .font(.subheadline)
                        .monospacedDigit()
                        .frame(minWidth: 38, alignment: .trailing)
                }
            } else {
                arrangeCaption(LS("home.arrange.icon.size"))
                Picker(LS("home.arrange.icon.size"), selection: iconSizeBinding) {
                    Text(LS("home.arrange.icon.size.large"))
                        .tag(AppCard.IconSize.large)
                    Text(LS("home.arrange.icon.size.medium"))
                        .tag(AppCard.IconSize.medium)
                    Text(LS("home.arrange.icon.size.small"))
                        .tag(AppCard.IconSize.small)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            arrangeCaption(LS("home.arrange.sort"))
            VStack(alignment: .leading, spacing: 0) {
                arrangeSortRow(
                    .nameAscending,
                    LS("home.arrange.sort.name.ascending"),
                    "arrow.up"
                )
                arrangeSortRow(
                    .nameDescending,
                    LS("home.arrange.sort.name.descending"),
                    "arrow.down"
                )
                arrangeSortRow(
                    .manual,
                    LS("home.arrange.sort.manual"),
                    "hand.draw"
                )
            }
            Divider()
            // 重新排序模式入口（与直接长按拖动并存：
            // 长按菜单在场时拖动可能被菜单先行，此入口
            // 保证可达）。搜索中禁用，原因见状态行。
            Button {
                showArrangePanel = false
                isReordering = true
            } label: {
                Label(
                    LS("home.reorder.enter"),
                    systemImage: "arrow.up.and.down.and.arrow.left.and.right"
                )
            }
            .font(.subheadline)
            .disabled(!viewModel.canReorder || viewModel.apps.count < 2)
        }
        .padding(12)
        .frame(width: 276)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.5), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
    }

    private func arrangeCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(AppColors.secondaryLabel)
    }

    private func arrangeSortRow(
        _ mode: HomeSortMode,
        _ title: String,
        _ systemImage: String
    ) -> some View {
        Button {
            viewModel.setSortMode(mode)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .opacity(viewModel.sortMode == mode ? 1 : 0)
                    .frame(width: 16)
                Label(title, systemImage: systemImage)
                Spacer()
            }
            .font(.subheadline)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 排列按钮图标随当前布局变化，一眼可辨当前排列。
    private var arrangeMenuIcon: String {
        switch viewModel.layout {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        case .icons: return "square.grid.3x3"
        }
    }

    private var layoutBinding: Binding<AppCard.Layout> {
        Binding(
            get: { viewModel.layout },
            set: { viewModel.setLayout($0) }
        )
    }

    private var iconSizeBinding: Binding<AppCard.IconSize> {
        Binding(
            get: { viewModel.iconSize },
            set: { viewModel.setIconSize($0) }
        )
    }

    private var iconGridColumnsBinding: Binding<Int> {
        Binding(
            get: { viewModel.iconGridColumns },
            set: { viewModel.setIconGridColumns($0) }
        )
    }

    private var iconGridScaleBinding: Binding<Double> {
        Binding(
            get: { viewModel.iconGridScale },
            set: { viewModel.setIconGridScale($0) }
        )
    }


    /// 重新排序模式状态行：拖动提示 + 「完成」退出。
    private var reorderBar: some View {
        HStack(spacing: 12) {
            Text(LS("home.reorder.hint"))
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryLabel)
            Spacer()
            Button(LS("home.reorder.done")) {
                isReordering = false
            }
            .font(.subheadline.weight(.semibold))
            .accessibilityLabel(LS("home.reorder.done"))
        }
        .accessibilityElement(children: .contain)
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

    // MARK: - 应用卡列表（点按启动 + 长按菜单 + 真实图标）

    @ViewBuilder
    private var appsList: some View {
        if !viewModel.searchText.isEmpty && viewModel.filteredApps.isEmpty {
            AppEmptyState(title: LS("home.search.no.result"))
        } else if let loadError = viewModel.appsLoadError {
            AppErrorView(title: LS("common.load.failed.title"), detail: loadError)
        } else if viewModel.filteredApps.isEmpty {
            AppEmptyState(
                title: LS("home.apps.empty.title"),
                detail: LS("home.apps.empty.detail")
            )
        } else if viewModel.layout == .list {
            // 普通区在前、隐藏区在后两段连续排列（无标签）；
            // 隐藏行保留 appCard 的灰蒙板区分。
            ForEach(viewModel.filteredSections.regular) { app in
                appCard(app, layout: .list)
            }
            ForEach(viewModel.filteredSections.hidden) { app in
                appCard(app, layout: .list)
            }
        } else if viewModel.layout == .grid {
            // 卡片网格列数随图标档位适配：大一列、中两列、
            // 小三列（度量见 AppCard.IconSize）。普通与隐藏
            // 各一个网格上下排列，隐藏从整行起始、不接在
            // 普通最后一行后面；区为空不渲染，区间距与
            // 行距一致，无标签。
            VStack(spacing: viewModel.iconSize.cardGridSpacing) {
                if !viewModel.filteredSections.regular.isEmpty {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(
                                .flexible(),
                                spacing: viewModel.iconSize.cardGridSpacing
                            ),
                            count: viewModel.iconSize.cardColumnCount
                        ),
                        spacing: viewModel.iconSize.cardGridSpacing
                    ) {
                        ForEach(viewModel.filteredSections.regular) { app in
                            appCard(app, layout: .grid)
                        }
                    }
                }
                if !viewModel.filteredSections.hidden.isEmpty {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(
                                .flexible(),
                                spacing: viewModel.iconSize.cardGridSpacing
                            ),
                            count: viewModel.iconSize.cardColumnCount
                        ),
                        spacing: viewModel.iconSize.cardGridSpacing
                    ) {
                        ForEach(viewModel.filteredSections.hidden) { app in
                            appCard(app, layout: .grid)
                        }
                    }
                }
            }
        } else {
            // LC 式图标网格（清单 6）：列数由布局菜单的列数
            // 选择决定（3–7 列，默认 5 列，P8-063），列距 /
            // 行距仍随图标尺寸档位缩放（度量见
            // AppCard.IconSize）。点按启动 / 长按菜单 /
            // 隐藏半透明与列表、卡片网格共用 appCard 外层。
            // 普通与隐藏各一个网格上下排列，隐藏从整行
            // 起始；区为空不渲染，区间距与行距一致，无标签。
            VStack(spacing: viewModel.iconSize.iconsRowSpacing) {
                if !viewModel.filteredSections.regular.isEmpty {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(
                                .flexible(),
                                spacing: viewModel.iconSize.iconsColumnSpacing
                            ),
                            count: viewModel.iconGridColumns
                        ),
                        spacing: viewModel.iconSize.iconsRowSpacing
                    ) {
                        ForEach(viewModel.filteredSections.regular) { app in
                            appCard(app, layout: .icons)
                        }
                    }
                }
                if !viewModel.filteredSections.hidden.isEmpty {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(
                                .flexible(),
                                spacing: viewModel.iconSize.iconsColumnSpacing
                            ),
                            count: viewModel.iconGridColumns
                        ),
                        spacing: viewModel.iconSize.iconsRowSpacing
                    ) {
                        ForEach(viewModel.filteredSections.hidden) { app in
                            appCard(app, layout: .icons)
                        }
                    }
                }
            }
        }
    }

    /// 客人卡手势优先级（srv 2026-12-10 长按拖动排序）：
    /// - 点按：启动（重新排序模式下停用，只拖不动开）；
    /// - 长按静止：长按菜单（重新排序模式下不挂菜单，
    ///   长按只起拖；普通模式下长按拖动与菜单同为长按，
    ///   系统决定先行者）；
    /// - 长按后移动：拖动重排（draggable / dropDestination
    ///   悬停实时区内让位，跨区不接受回弹，搜索中不挂
    ///   拖放、只点按 / 菜单）；
    /// - 关闭角标：Button 点按优先于卡片点按；拖动中 /
    ///   重新排序模式下角标不渲染（不响应），防误触关闭。
    @ViewBuilder
    private func appCard(_ app: InstalledAppListItem, layout: AppCard.Layout) -> some View {
        if isReordering {
            reorderableCard(app, layout: layout)
                .modifier(ReorderJiggle(
                    seed: app.id.hashValue,
                    active: draggingID != app.id
                ))
        } else if viewModel.canReorder {
            reorderableCard(app, layout: layout)
                .contextMenu {
                    guestContextMenu(app)
                }
        } else {
            cardContent(app, layout: layout)
                .onTapGesture {
                    Task { await viewModel.launch(app, runtimeService: runtimeService) }
                }
                .contextMenu {
                    guestContextMenu(app)
                }
        }
    }

    /// 蒙版状态迁移统一入口（口径见 HomeDragDimState）。
    private func applyDragDim(
        _ event: HomeDragDimState.Event,
        appID: String?
    ) {
        draggingID = HomeDragDimState.next(
            current: draggingID, event: event, appID: appID,
            isPressing: appID != nil && pressingCardID == appID
        )
    }

    /// 可拖卡（普通模式与重新排序模式共用拖放接线）：
    /// 点按启动只在非重新排序模式生效；拖动预览出现
    /// 置 draggingID（原位半透明、角标隐藏），松手 /
    /// 取消 / 落点多路复位。悬停目标卡即实时区内移动
    /// （moveApp 跨区 / 搜索拒绝），落点再确认一次
    /// （同区接受不回弹）。
    private func reorderableCard(
        _ app: InstalledAppListItem,
        layout: AppCard.Layout
    ) -> some View {
        cardContent(app, layout: layout)
            .onTapGesture {
                guard !isReordering else { return }
                Task { await viewModel.launch(app, runtimeService: runtimeService) }
            }
            .draggable(app.id) {
                dragPreview(app, layout: layout)
                    .onAppear {
                        applyDragDim(.previewAppeared, appID: app.id)
                    }
                    .onDisappear {
                        applyDragDim(
                            .previewDisappeared, appID: app.id
                        )
                    }
            }
            // 蒙版清除主路：松手 / 菜单呈现取消手势都清，
            // 不等拖动预览 onDisappear（菜单胜出时可能
            // 永不触发，蒙版会卡住，见 HomeDragDimState）。
            .modifier(HomeCardPressEndTracker(
                onPressBegin: { pressingCardID = app.id },
                onPressEnd: {
                    if pressingCardID == app.id {
                        pressingCardID = nil
                    }
                    applyDragDim(
                        .pressEndedOrCancelled, appID: app.id
                    )
                }
            ))
            .onDisappear {
                applyDragDim(.cardDisappeared, appID: app.id)
            }
            .dropDestination(for: String.self) { items, _ in
                guard let draggedID = items.first else { return false }
                let accepted = viewModel.moveApp(
                    draggedID: draggedID, toTargetID: app.id
                )
                applyDragDim(.dropCompleted, appID: draggedID)
                return accepted
            } isTargeted: { targeted in
                guard targeted, let draggingID, draggingID != app.id
                else { return }
                _ = viewModel.moveApp(
                    draggedID: draggingID, toTargetID: app.id
                )
            }
    }

    /// 拖动预览：与原卡同形、带阴影，宽度按布局定
    /// （图标网格卡本身占满格宽，预览给固定宽防拉伸）。
    private func dragPreview(
        _ app: InstalledAppListItem,
        layout: AppCard.Layout
    ) -> some View {
        AppCard(
            name: app.name,
            subtitle: app.subtitle,
            daysRemaining: app.daysRemaining,
            iconGradient: Self.iconGradient(
                for: app.name, dynamicColors: configuration.dynamicColors
            ),
            iconData: app.iconData,
            layout: layout,
            iconSize: viewModel.iconSize,
            isRunning: viewModel.isRunning(app),
            iconGridScale: viewModel.iconGridScale
        )
        .frame(width: dragPreviewWidth(layout: layout))
        .shadow(color: Color.black.opacity(0.25), radius: 12, x: 0, y: 6)
    }

    private func dragPreviewWidth(layout: AppCard.Layout) -> CGFloat {
        switch layout {
        case .list: return 280
        case .grid: return 160
        case .icons: return viewModel.iconSize.fixedIconSide + 16
        }
    }

    /// 卡本体 + 无障碍语义（三模式共用）：关闭角标只在
    /// 非拖动、非重新排序时注入（拖动中不响应）；拖动
    /// 原位半透明占位。无障碍：可拖时给前移 / 后移
    /// 自定义动作（区内相邻，与拖动同口径），提示文案
    /// 随搜索 / 重新排序状态切换。
    private func cardContent(
        _ app: InstalledAppListItem,
        layout: AppCard.Layout
    ) -> some View {
        let badgeActive = !isReordering && draggingID == nil
        let closeAction: (() -> Void)? = badgeActive ? {
            Task {
                await viewModel.closeRunningGuest(
                    app, runtimeService: runtimeService
                )
            }
        } : nil
        // 可更新客人（与源页同一共享 updates，按客人
        // Bundle ID 匹配且只认客人目标条目）：图标下方
        // 中间更新箭头，点按直达容器内覆盖更新，不弹
        // 选择安装位置（更新直达原目标；源内首次安装
        // 恒直达侧载，P8-050 固定分流）；侧载版 / 目标
        // 未知的更新不在客人卡显箭头。更新中同位置进度条
        // （真实下载进度口径见 SourceUpdateBadge）。拖动 / 重新排序时与
        // 关闭角标同口径不传状态，箭头不渲染不误触。
        let update = badgeActive
            ? sourceManager.update(
                forBundleIdentifier: app.id, target: .guest
            )
            : nil
        let updateState: SourceUpdateBadgeState? = update.map {
            SourceUpdateBadge.state(
                isUpdating: sourceManager.isInstalling(
                    bundleIdentifier: $0.bundleIdentifier
                ),
                downloadProgressByTask: appState.downloadProgressByTask
            )
        }
        let updateAction: (() -> Void)? = update.map { update in
            {
                didInitiateSourceUpdate = true
                sourceManager.installUpdate(update)
            }
        }
        return AppCard(
            name: app.name,
            subtitle: app.subtitle,
            daysRemaining: app.daysRemaining,
            iconGradient: Self.iconGradient(
                for: app.name, dynamicColors: configuration.dynamicColors
            ),
            iconData: app.iconData,
            layout: layout,
            iconSize: viewModel.iconSize,
            // 运行中角标（srv 2026-12-10，2026-12-11 去
            // 左侧呼吸灯）：仅关闭角标在图标右上角
            // （AppCard 内渲染，三布局 / 隐藏分区共用）；
            // 最小化后仍可见，点按卡片恢复窗口，点角标
            // 只关闭。拖动中 / 重新排序时不注入关闭
            // 动作，角标不渲染、不响应。
            isRunning: viewModel.isRunning(app),
            isClosingRunningApp: viewModel.closingGuestIDs
                .contains(app.id),
            onCloseRunningApp: closeAction,
            updateState: updateState,
            onUpdate: updateAction,
            updateAccessibilityLabel: update.map {
                String(
                    format: LS("home.update.accessibility"),
                    app.name,
                    $0.latestVersion
                )
            },
            iconGridScale: viewModel.iconGridScale
        )
        .opacity(app.isHidden ? 0.55 : 1)
        .opacity(draggingID == app.id ? 0.35 : 1)
        .contentShape(Rectangle())
        .accessibilityLabel(app.name)
        .accessibilityValue(
            viewModel.isRunning(app) ? String(localized: "Running") : ""
        )
        .accessibilityHint(cardAccessibilityHint)
        .accessibilityActions {
            if viewModel.canReorder {
                Button(LS("home.reorder.move.earlier")) {
                    viewModel.moveAppByOffset(id: app.id, offset: -1)
                }
                Button(LS("home.reorder.move.later")) {
                    viewModel.moveAppByOffset(id: app.id, offset: 1)
                }
            }
        }
    }

    /// 首页发起的源更新已结束（无安装中、无待呈现错误）
    /// 时复位发起标记，之后源页动作的错误不再误入首页弹窗。
    private func resetSourceUpdateInitiationIfFinished() {
        guard didInitiateSourceUpdate,
              sourceManager.installingBundleIdentifiers.isEmpty,
              sourceManager.errorMessage == nil
        else { return }
        didInitiateSourceUpdate = false
    }

    /// 卡无障碍提示随状态：重新排序只拖、搜索中拖动
    /// 禁用、普通模式点按 / 长按 / 长按拖动三说清。
    private var cardAccessibilityHint: String {
        if isReordering {
            return LS("home.reorder.hint")
        }
        if !viewModel.canReorder {
            return LS("home.card.launch.hint") + " "
                + LS("home.reorder.search.disabled")
        }
        return LS("home.card.launch.hint") + " "
            + LS("home.card.reorder.hint")
    }

    /// 占位图标渐变：「应用列表动态颜色」开时按应用名稳定派生
    /// 双色渐变（同一应用恒同色），关时统一强调色。
    static func iconGradient(for name: String, dynamicColors: Bool) -> [Color] {
        guard dynamicColors else { return [AppColors.accent] }
        let palette: [[Color]] = [
            [Color(red: 0.039, green: 0.518, blue: 1.0), Color(red: 0.369, green: 0.361, blue: 0.902)],
            [Color(red: 0.204, green: 0.780, blue: 0.349), Color(red: 0.000, green: 0.698, blue: 0.671)],
            [Color(red: 1.000, green: 0.584, blue: 0.000), Color(red: 1.000, green: 0.231, blue: 0.188)],
            [Color(red: 0.686, green: 0.322, blue: 0.871), Color(red: 1.000, green: 0.176, blue: 0.333)],
            [Color(red: 0.000, green: 0.698, blue: 0.671), Color(red: 0.039, green: 0.518, blue: 1.0)],
            [Color(red: 1.000, green: 0.800, blue: 0.000), Color(red: 1.000, green: 0.584, blue: 0.000)],
        ]
        var hash = 5381
        for scalar in name.unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ Int(scalar.value)
        }
        return palette[abs(hash) % palette.count]
    }

    /// 客人长按菜单显隐（构建时按加载快照判定，见
    /// GuestMenuVisibility；对齐原版 makeContextMenu）。
    private func menuVisibility(
        for app: InstalledAppListItem
    ) -> GuestMenuVisibility {
        GuestMenuVisibility(
            info: viewModel.guestMenuInfo[app.id],
            canLaunch: runtimeService != nil,
            canModify: database != nil,
            canManageContainers: containerService != nil
        )
    }

    /// 客人长按菜单（对齐原版 fork 顺序）：容器单选组
    /// （>1 时）→ 打开数据文件夹 → 单任务 / 多任务 /
    /// 小窗口启动 → 添加到主屏幕子菜单 → 设置 →
    /// 卸载（红色，共享 / 私有都出现；隐藏开关只在客人设置页）。
    @ViewBuilder
    private func guestContextMenu(
        _ app: InstalledAppListItem
    ) -> some View {
        let visibility = menuVisibility(for: app)
        let info = viewModel.guestMenuInfo[app.id]
        if visibility.showsContainerPicker, let info {
            Picker(
                selection: containerSelectionBinding(app, info: info)
            ) {
                ForEach(info.containers) { container in
                    Text(container.name).tag(container.id)
                }
            } label: {
                Text(LS("home.menu.containers"))
            }
            .pickerStyle(.inline)
        }
        if visibility.showsOpenDataFolder {
            Button(action: {
                Task {
                    await viewModel.openDataFolder(
                        app, containerService: containerService
                    )
                }
            }) {
                Label(
                    LS("container.sheet.open.data.folder"),
                    systemImage: "folder"
                )
            }
        }
        if visibility.showsLaunchModes {
            Button(action: {
                Task {
                    await viewModel.launch(
                        app, mode: .single,
                        runtimeService: runtimeService
                    )
                }
            }) {
                Label(
                    String(localized: "Launch in Single Task"),
                    systemImage: "play.fill"
                )
            }
            Button(action: {
                Task {
                    await viewModel.launch(
                        app, mode: .multitask,
                        runtimeService: runtimeService
                    )
                }
            }) {
                Label(
                    String(localized: "Launch in Multitask"),
                    systemImage: "macwindow.badge.plus"
                )
            }
            Button(action: {
                Task {
                    await viewModel.launch(
                        app, mode: .smallWindow,
                        runtimeService: runtimeService
                    )
                }
            }) {
                Label(
                    String(localized: "Launch in Small Window"),
                    systemImage: "macwindow"
                )
            }
        }
        if visibility.showsAddToHomeScreen {
            Menu {
                Button(action: {
                    Task { await viewModel.copyLaunchURL(app) }
                }) {
                    Label(
                        LS("home.menu.copy.launch.url"),
                        systemImage: "link"
                    )
                }
                Button(action: {
                    viewModel.requestIconStyle(
                        app, purpose: .saveIcon
                    )
                }) {
                    Label(
                        String(localized: "Save App Icon"),
                        systemImage: "square.and.arrow.down"
                    )
                }
                Button(action: {
                    viewModel.requestIconStyle(
                        app, purpose: .createAppClip
                    )
                }) {
                    Label(
                        String(localized: "Create App Clip"),
                        systemImage: "appclip"
                    )
                }
            } label: {
                Label(
                    String(localized: "Add to Home Screen"),
                    systemImage: "plus.app"
                )
            }
        }
        if visibility.showsSettings {
            Button(action: {
                viewModel.openGuestSettings(app)
            }) {
                Label(LS("settings.title"), systemImage: "gearshape")
            }
        }
        if visibility.showsDelete {
            Button(role: .destructive, action: {
                viewModel.pendingDelete = app
            }) {
                Label(LS("home.menu.uninstall"), systemImage: "trash")
            }
        }
    }

    /// 容器单选组绑定：当前容器打勾，改选即切换
    /// （重排 LCContainers 置首，见 ViewModel）。
    private func containerSelectionBinding(
        _ app: InstalledAppListItem,
        info: GuestAppMenuInfo
    ) -> Binding<String> {
        Binding(
            get: { info.currentContainer?.id ?? "" },
            set: { folderName in
                Task {
                    await viewModel.selectContainer(
                        app, folderName: folderName
                    )
                }
            }
        )
    }

}

/// 首页拖动蒙版状态（纯逻辑，单测钉死）：draggingID
/// 决定原位半透明灰蒙版与角标隐藏。置位只有拖动预览
/// 出现一处；清除必须多路冗余——长按同时挂 draggable
/// 与 contextMenu 时系统可能让菜单胜出，拖动预览被
/// 撤下却不触发 onDisappear（srv 2026-12-11：长按后
/// 灰蒙版松手不消失，长按另一图标前一个才恢复），
/// 只靠预览消失清除必然卡住。故按压结束 / 取消、落点
/// 完成、卡消失、模式 / 页面上下文重置都清；带 appID
/// 的清除只清自己，不误清后来长按的另一张卡。
enum HomeDragDimState {
    enum Event {
        case previewAppeared
        case previewDisappeared
        /// 手指抬起，或手势被菜单呈现 / 滚动 / 系统取消
        /// （GestureState 自动复位，两者同路到达）。
        case pressEndedOrCancelled
        case dropCompleted
        case cardDisappeared
        /// 重新排序模式切换 / 首页消失：无条件清。
        case contextReset
    }

    static func next(
        current: String?,
        event: Event,
        appID: String?,
        isPressing: Bool = true
    ) -> String? {
        switch event {
        case .previewAppeared:
            // 预览迟到（松手 / 菜单呈现后才 onAppear）不
            // 置位：已无按压结束事件来清除，置位即卡住。
            return isPressing ? appID : current
        case .previewDisappeared:
            return current == appID ? nil : current
        case .pressEndedOrCancelled:
            return current == appID ? nil : current
        case .dropCompleted:
            return current == appID ? nil : current
        case .cardDisappeared:
            return current == appID ? nil : current
        case .contextReset:
            return nil
        }
    }
}

/// 按压结束 / 取消追踪：simultaneous DragGesture 只观察
/// 不拦截（点按启动、长按菜单、拖动重排、页面滚动照
/// 常），@GestureState 在手指抬起与手势被取消（菜单
/// 呈现、滚动接管、系统打断）时都会自动复位——这是
/// onEnded 拿不到的取消信号，也是蒙版清除的主路。
/// 真拖动全程手指不离屏，状态保持，不会中途误清。
private struct HomeCardPressEndTracker: ViewModifier {
    let onPressBegin: () -> Void
    let onPressEnd: () -> Void

    @GestureState private var isPressing = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressing) { _, state, _ in
                        state = true
                    }
            )
            .onChange(of: isPressing) { _, pressing in
                if pressing {
                    onPressBegin()
                } else {
                    onPressEnd()
                }
            }
    }
}

/// 重新排序模式的图标抖动（iOS 主屏幕同语义）：
/// 小角度往复旋转，相位按客人 ID 错开；被拖卡
/// （active == false）与系统「减弱动态效果」时静止。
private struct ReorderJiggle: ViewModifier {
    let seed: Int
    let active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(
                active && !reduceMotion ? (phase ? 1.1 : -1.1) : 0
            ))
            .onAppear { restart() }
            .onChange(of: active) { _, _ in restart() }
            .onChange(of: reduceMotion) { _, _ in restart() }
    }

    private func restart() {
        guard active, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.15)) { phase = false }
            return
        }
        phase = seed % 2 == 0
        withAnimation(
            .easeInOut(duration: 0.16)
                .repeatForever(autoreverses: true)
                .delay(Double(abs(seed % 5)) * 0.03)
        ) {
            phase.toggle()
        }
    }
}

/// 首页居中「ID签」药丸（srv 2026-12-10）：整个药丸呼吸，
/// 不是单独一个点——背景色晕、描边、光晕阴影与轻微缩放
/// 一起明暗缓动，颜色随健康结论四色（unknown 灰，不假绿）。
/// 圆点只作静态色标；检查中以转圈替代圆点，药丸照常呼吸
/// （保留旧结论颜色不闪烁，P8-017）。系统「减弱动态效果」
/// 开启时静止显示。ID 签页顶部健康药丸仍用
/// HealthStatusPill，本药丸只用于首页。
///
/// 自动续签蜂窝提醒（剩余天数单条件）：整丸改黄色（覆盖
/// 健康色）并左右抖动，与整丸呼吸叠加（呼吸管缩放/明暗，
/// 抖动管横向位移，互不抢属性）；减弱动态效果时不抖、
/// 只变色。提醒解除即回健康色并停抖。
struct HomeIDSignPill: View {
    let title: String
    let verdict: HealthVerdict
    let isChecking: Bool
    /// 自动续签蜂窝待确认提醒（黄色抖动）。
    var isRenewalReminder: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBreathing = false
    @State private var isShaking = false

    /// 整丸颜色：提醒时黄色，否则健康结论色。
    private var pillColor: Color {
        isRenewalReminder ? AppColors.renewalReminder : verdict.dotColor
    }

    var body: some View {
        HStack(spacing: 6) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .tint(pillColor)
                    .frame(width: 8, height: 8)
            } else {
                Circle()
                    .fill(pillColor)
                    .frame(width: 8, height: 8)
            }
            Text(title)
                .font(AppFont.pill())
                .foregroundStyle(AppColors.label)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                // 色晕随呼吸明暗：整丸一起亮 / 暗。提醒时
                // 黄色更实，确保一眼可辨而非淡淡一层。
                Capsule().fill(
                    pillColor.opacity(
                        isBreathing
                            ? (isRenewalReminder ? 0.55 : 0.28)
                            : (isRenewalReminder ? 0.35 : 0.10)
                    )
                )
            }
        }
        .overlay(
            Capsule().stroke(
                pillColor.opacity(isBreathing ? 0.9 : 0.35),
                lineWidth: 1
            )
        )
        .shadow(
            color: pillColor.opacity(isBreathing ? 0.45 : 0.15),
            radius: isBreathing ? 12 : 6,
            x: 0,
            y: 4
        )
        .scaleEffect(isBreathing ? 1.04 : 1)
        // 抖动只动横向位移，与呼吸的缩放/明暗叠加不冲突。
        .offset(x: isRenewalReminder ? (isShaking ? 2 : -2) : 0)
        .animation(.easeInOut(duration: 0.3), value: verdict)
        .animation(.easeInOut(duration: 0.3), value: isRenewalReminder)
        .onAppear {
            if !reduceMotion {
                withAnimation(
                    .easeInOut(duration: 1.6).repeatForever(autoreverses: true)
                ) {
                    isBreathing = true
                }
            }
            updateShake(pending: isRenewalReminder)
        }
        .onChange(of: isRenewalReminder) { _, pending in
            updateShake(pending: pending)
        }
        .onChange(of: reduceMotion) { _, _ in
            updateShake(pending: isRenewalReminder)
        }
    }

    /// 提醒抖动开关：提醒且未减弱动态时快速往复；否则
    /// 平滑回中停抖（只保留黄色）。
    private func updateShake(pending: Bool) {
        guard pending, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.15)) {
                isShaking = false
            }
            return
        }
        isShaking = false
        withAnimation(
            .easeInOut(duration: 0.07).repeatForever(autoreverses: true)
        ) {
            isShaking = true
        }
    }
}

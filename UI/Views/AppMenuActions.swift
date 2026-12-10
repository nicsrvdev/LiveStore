import Foundation

// MARK: - AppMenuActions（长按菜单动作可用性判定）
//
// 首页客人卡长按菜单对齐原版 fork
// （LCAppBannerViewController.makeContextMenu / 网格
// buildMenu），顺序与显隐条件一致：
// 容器单选组（>1 个容器时，内联单选、打勾当前）、
// 打开数据文件夹（非共享且有当前容器）、单任务启动、
// 多任务启动、小窗口启动（RuntimeService
// launchGuest(bundleID:mode:)）、添加到主屏幕子菜单
// （复制启动链接 / 保存应用图标 / 创建 App Clip）、
// 设置（GuestAppSettingsView sheet；隐藏开关只在
// 设置页，长按菜单不重复提供，srv 2026-12-10）、卸载
// （红色；两段确认，第二段问是否删数据）。卸载对共享 /
// 私有 bundle 都出现：LiveStore 自装客人一律落在 App
// Group 共享根（InstallationServiceImpl.appsDirectory =
// lcGroupBundlePath），沿原版「共享无卸载」会让自装客人
// 全部没有卸载入口（srv 2026-12-10 真机看不到删除项的
// 根因）；删包后端 deleteGuestBundles 本就扫两根。
// 客人无「刷新」：原版客人无刷新概念，刷新是侧载续签
// 链路（P8-019）。
// 菜单构建时按 GuestMenuVisibility 显隐（数据来自首页
// 加载时扫描的 GuestAppMenuInfo，不在菜单构建时做 IO）；
// AppMenuAvailability 保留给 My Apps 侧载行与既有单测
// 矩阵。判定是纯函数，视图只渲染判定结果。

/// 长按菜单的一个动作。
enum AppMenuAction: String, Equatable, CaseIterable {
    case launch
    case refresh
    /// 容器管理（客人专属，P8-016）：打开容器管理 sheet，
    /// 指定 / 新建 / 切换 / 删除容器数据。对应 LC 原版
    /// 长按菜单的 Containers 内联选择 + 打开数据文件夹，
    /// 本实现收进一个 sheet，且 0 / 1 个容器时也能指定
    /// （原版多于 1 个才出现选择，启动报无容器时无处指定）。
    case containers
    /// 打开数据文件夹（客人专属，P8-019）：当前指定私有
    /// 容器的 shareddocuments:// 跳转，与容器管理 sheet
    /// 内同款（ContainerAssignment.dataFolderURL）；共享
    /// 容器 / 无当前容器时如实报错（原版此时不出现该项，
    /// 本菜单同步构建拿不到容器状态，改为点击时判定）。
    case openDataFolder
    /// 复制启动链接（客人专属，P8-019）：原版
    /// copyLaunchUrl 的 livestore://livestore-launch
    /// 深链（自动化服务真处理），写剪贴板。
    case copyLaunchURL
    case deactivate
    case activate
    case deleteGuest
    case deleteRecord
}

enum AppMenuAvailability {

    /// - Parameters:
    ///   - target: 应用安装目标（guest / sideloaded）。
    ///   - isHidden: 当前是否隐藏（客人）。
    ///   - isActive: 当前是否活动（侧载）。
    ///   - canLaunch: 运行时服务是否接线（客人启动）。
    ///   - canRefresh: 刷新服务是否接线且空闲（仅侧载；
    ///     客人恒无刷新，传 true 也不出现，P8-019）。
    ///   - canModify: 数据库是否接线（停用 / 删除记录）。
    ///   - canManageContainers: 容器服务是否接线（客人容器
    ///     管理与打开数据文件夹；侧载无容器概念，恒不出现）。
    ///   - canCopyLaunchURL: 是否提供复制启动链接（客人；
    ///     只需客人记录扫描 + 剪贴板，无服务依赖）。
    static func actions(
        target: InstallationTarget,
        isHidden: Bool,
        isActive: Bool,
        canLaunch: Bool,
        canRefresh: Bool,
        canModify: Bool,
        canManageContainers: Bool = false,
        canCopyLaunchURL: Bool = false
    ) -> [AppMenuAction] {
        switch target {
        case .guest:
            var actions: [AppMenuAction] = []
            if canLaunch { actions.append(.launch) }
            if canManageContainers {
                actions.append(.containers)
                actions.append(.openDataFolder)
            }
            if canCopyLaunchURL { actions.append(.copyLaunchURL) }
            if canModify {
                actions.append(.deleteGuest)
            }
            return actions
        case .sideloaded:
            var actions: [AppMenuAction] = []
            if canRefresh { actions.append(.refresh) }
            if canModify {
                actions.append(isActive ? .deactivate : .activate)
                actions.append(.deleteRecord)
            }
            return actions
        }
    }
}

/// 客人菜单的一个容器（LCContainers 顺序，首个为当前）。
struct GuestMenuContainer: Sendable, Equatable, Identifiable {
    /// 容器文件夹名（Data/Application 下的标识）。
    var id: String
    /// 显示名称。
    var name: String
    /// 是否共享容器。
    var isShared: Bool
}

/// 首页加载时扫描到的客人 bundle 菜单数据（GuestAppRecord
/// 投影）。菜单构建只读这份快照做显隐与单选打勾，不做 IO；
/// 列表重载时刷新。数据库有记录但 bundle 已不在磁盘时
/// 无此快照（info 为 nil），菜单只留不依赖 bundle 的项。
struct GuestAppMenuInfo: Sendable, Equatable {
    /// bundle 文件夹路径（保存图标 / App Clip 生成用）。
    var bundlePath: URL
    /// 共享 bundle（App Group 下）：原版无数据文件夹；
    /// 卸载不按此隐藏（自装客人都在共享根，见文件头）。
    var isShared: Bool
    /// 该应用的容器（LCContainers 顺序，首个为当前）。
    var containers: [GuestMenuContainer]

    /// 当前容器（首个）；无容器时 nil。
    var currentContainer: GuestMenuContainer? { containers.first }
}

/// 客人长按菜单各段的显隐判定（纯逻辑，对齐原版
/// makeContextMenu / buildMenu 的条件）。
struct GuestMenuVisibility: Equatable {
    /// 容器单选组：多于 1 个容器才出现（原版同）。
    var showsContainerPicker: Bool
    /// 打开数据文件夹：非共享且有当前容器（原版同），
    /// 且容器服务接线（跳转经其判定当前容器）。
    var showsOpenDataFolder: Bool
    /// 单任务 / 多任务 / 小窗口启动：运行时服务接线。
    var showsLaunchModes: Bool
    /// 添加到主屏幕子菜单：bundle 在磁盘上（复制链接 /
    /// 保存图标 / App Clip 都依赖 bundle 记录）。
    var showsAddToHomeScreen: Bool
    /// 设置：恒出现（原版同；sheet 内按服务接线呈现）。
    var showsSettings: Bool
    /// 卸载（红色）：数据库接线即出现，共享 / 私有
    /// bundle 同等对待（自装客人在共享根）；bundle 已
    /// 不在磁盘时仍可删记录。
    var showsDelete: Bool
    /// 删除第二段「是否删数据」确认：有容器数据且容器
    /// 服务可达（deleteContainer）；否则一段确认直接删
    /// bundle + 记录、数据保留（与原版无容器时同）。
    var showsDeleteDataPrompt: Bool

    init(
        info: GuestAppMenuInfo?,
        canLaunch: Bool,
        canModify: Bool,
        canManageContainers: Bool
    ) {
        let isShared = info?.isShared ?? false
        let containers = info?.containers ?? []
        showsContainerPicker = containers.count > 1
        showsOpenDataFolder = canManageContainers
            && !isShared
            && info?.currentContainer != nil
        showsLaunchModes = canLaunch
        showsAddToHomeScreen = info != nil
        showsSettings = true
        showsDelete = canModify
        showsDeleteDataPrompt = canManageContainers
            && !containers.isEmpty
    }
}

/// 客人卸载计划（纯逻辑，单测钉死）。
enum GuestUninstallPlan {

    /// 卸载时要停 / 删数据的容器 folderName 全集：菜单
    /// 快照与删包前实扫记录合并去重、保序。快照只取
    /// 私有优先的一份 bundle 记录，共享 / 私有同 Bundle
    /// ID 并存时另一份的容器不在快照里，只按快照删会漏
    /// 数据、漏停运行中容器。
    static func containerIDs(
        snapshot: [String],
        scanned: [String]
    ) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for id in snapshot + scanned
        where !id.isEmpty && seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }
}

/// 客人启动深链拼接（P8-019，纯逻辑，单测钉死）。
///
/// 与原版 copyLaunchUrl 同形态，scheme / host 换本应用的
/// `livestore://livestore-launch`（自动化服务真处理：
/// bundle-name 为 bundle 文件夹名即 relativeBundlePath，
/// container-folder-name 为当前容器 folderName，可选）。
/// 查询值逐字百分号编码（只留 RFC 3986 unreserved），
/// bundle 名含空格 / & 时不拼坏链接（原版未编码，此处
/// 只严不松；不用 URLComponents，其查询编码对 & / +
/// 的处理不保证）。
enum GuestLaunchURL {

    static func string(
        relativeBundlePath: String,
        containerFolderName: String?
    ) -> String? {
        guard !relativeBundlePath.isEmpty else { return nil }
        var link = "livestore://livestore-launch?bundle-name="
            + encode(relativeBundlePath)
        if let containerFolderName, !containerFolderName.isEmpty {
            link += "&container-folder-name=" + encode(containerFolderName)
        }
        return link
    }

    private static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(
            withAllowedCharacters: allowed
        ) ?? value
    }
}

/// 首页隐藏应用过滤与计数（纯逻辑，单测钉死）。
///
/// 计数口径：底部计数只计当前可见/已解锁应用，未解锁
/// 隐藏应用不计（搜索过滤不影响计数），不单独呈现隐藏数。
/// 列表默认隐藏隐藏应用，三击底部计数
/// 显示、再三击隐藏；搜索只过滤当前可见集。
///
/// 分区口径（srv 2026-12-10）：隐藏应用显示出来时另起
/// 一行专门显示，不混在未隐藏应用中，也不用任何标签——
/// 普通应用在前、隐藏应用在后，各区内保持名称排序方向
/// （升 / 降序只作用区内），搜索结果同样分区。视图按
/// `sections` 切分断行，隐藏区从整行起始。
enum HomeAppListFilter {

    static func visibleApps(
        _ apps: [InstalledAppListItem],
        searchText: String,
        showHidden: Bool,
        sortAscending: Bool
    ) -> [InstalledAppListItem] {
        let sorted = apps.sorted {
            sortAscending
                ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending
        }
        let shown = showHidden ? sorted : sorted.filter { !$0.isHidden }
        let matched = searchText.isEmpty ? shown : shown.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.id.localizedCaseInsensitiveContains(searchText)
        }
        // 分区：普通在前、隐藏在后，区内保持上面的排序。
        let parts = sections(matched)
        return parts.regular + parts.hidden
    }

    /// 把已过滤 / 已排序的可见集切成普通区与隐藏区，
    /// 各区内保持传入顺序。视图据此断行：grid / icons
    /// 两区各一个网格上下排列，区为空不渲染。
    static func sections(
        _ apps: [InstalledAppListItem]
    ) -> (regular: [InstalledAppListItem], hidden: [InstalledAppListItem]) {
        (
            regular: apps.filter { !$0.isHidden },
            hidden: apps.filter(\.isHidden)
        )
    }

    static func hiddenCount(_ apps: [InstalledAppListItem]) -> Int {
        apps.filter(\.isHidden).count
    }
}

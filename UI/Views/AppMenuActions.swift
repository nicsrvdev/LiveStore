import Foundation

// MARK: - AppMenuActions（长按菜单动作可用性判定）
//
// 首页客人卡与 My Apps 侧载行共用的长按菜单动作集。只放
// 真能执行的动作（Phase 7 Wave 3 核实，P8-019 对照原版
// LCAppBannerViewController.makeContextMenu / 网格
// buildMenu 逐项复核）：
// - 客人：启动（RuntimeService.launchGuest，启动时以证书
//   签名，原版 signApp(force: false) 同口径）、容器管理
//   （ContainerService，P8-016，原版 Containers 内联选择
//   收进 sheet）、打开数据文件夹（原版 openDataFolder，
//   shareddocuments:// 跳 Files）、复制启动链接（原版
//   添加到主屏幕子菜单的 copyLaunchUrl）、隐藏 / 取消
//   隐藏（数据库 + plist 同步；原版在应用设置页，本应用
//   无客人设置页，保留在菜单否则隐藏无入口）、删除
//   （bundle + 记录，原版 uninstall）；
// - 客人无「刷新」：原版客人无刷新概念，刷新是侧载续签
//   链路（需内置描述文件），客人点它必报错（P8-019
//   移除）。原版强制重新签名在应用设置页不在长按菜单，
//   且本应用无公开的客人强制签名入口（启动签名为
//   RuntimeServiceImpl 私有实现），不假装添加；原版
//   多任务 / 小窗口启动、保存图标、创建 App Clip、
//   应用设置同样无对应后端入口，未接（见 P8-019 汇报）；
// - 侧载：刷新、停用 / 启用（数据库 isActive，影响刷新与
//   D-11 计数）、删除记录（无设备卸载命令，只删记录，
//   文案如实说明）。
// 可用性是纯函数，单测钉死矩阵；视图只渲染判定结果。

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
    case hide
    case unhide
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
    ///   - canModify: 数据库是否接线（隐藏 / 停用 / 删除记录）。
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
                actions.append(isHidden ? .unhide : .hide)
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
/// 计数口径：总数 = 全部客人应用（搜索过滤不影响计数）；
/// 隐藏数单独呈现。列表默认隐藏隐藏应用，三击底部计数
/// 显示、再三击隐藏；搜索只过滤当前可见集。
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
        guard !searchText.isEmpty else { return shown }
        return shown.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.id.localizedCaseInsensitiveContains(searchText)
        }
    }

    static func hiddenCount(_ apps: [InstalledAppListItem]) -> Int {
        apps.filter(\.isHidden).count
    }
}

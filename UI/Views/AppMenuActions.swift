import Foundation

// MARK: - AppMenuActions（长按菜单动作可用性判定）
//
// 首页客人卡与 My Apps 侧载行共用的长按菜单动作集。只放
// 真能执行的动作（Phase 7 Wave 3 核实）：
// - 客人：启动（RuntimeService.launchGuest）、刷新
//   （刷新中心单刷）、隐藏 / 取消隐藏（数据库 + plist 同步）、
//   删除（bundle + 记录）；
// - 侧载：刷新、停用 / 启用（数据库 isActive，影响刷新与
//   D-11 计数）、删除记录（无设备卸载命令，只删记录，
//   文案如实说明）。
// 可用性是纯函数，单测钉死矩阵；视图只渲染判定结果。

/// 长按菜单的一个动作。
enum AppMenuAction: String, Equatable, CaseIterable {
    case launch
    case refresh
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
    ///   - canRefresh: 刷新服务是否接线且空闲。
    ///   - canModify: 数据库是否接线（隐藏 / 停用 / 删除记录）。
    static func actions(
        target: InstallationTarget,
        isHidden: Bool,
        isActive: Bool,
        canLaunch: Bool,
        canRefresh: Bool,
        canModify: Bool
    ) -> [AppMenuAction] {
        switch target {
        case .guest:
            var actions: [AppMenuAction] = []
            if canLaunch { actions.append(.launch) }
            if canRefresh { actions.append(.refresh) }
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

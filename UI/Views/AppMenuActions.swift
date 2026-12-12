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
    /// 启用 JIT（侧载专属，P8-053）：运行时管理服务的 enableJIT
    /// 已接线，活动应用出现；工具传 .unspecified，由设置页的
    /// 当前 JIT 方式决定（JITTool 文档）。非活动不出现
    /// （官方同；JIT 只对正在运行的应用有意义）。
    case enableJIT
    /// 从源重新安装（侧载专属，P8-053）：源内有该应用的待更新
    /// 时出现，走 SourceManagerViewModel.installUpdate（与更新
    /// 区点按同一入口）；无待更新时不出现，不放假项（官方
    /// From Source 只在 storeApp 存在时出现，同条件）。
    case reinstallFromSource
    /// 导入更新（侧载专属，P8-067）：选一个 .ipa 覆盖更新
    /// 该应用。侧载满 3 个时导入/源按钮变灰，但更新已装应用
    /// 不占新名额，长按菜单留此入口；所选包 Bundle ID 须与
    /// 该应用匹配（精确或剥团队后缀），不匹配诚实拒绝，
    /// 不能借此绕过满额门控装新应用。
    case importUpdate
    /// 信息（侧载专属，P8-053）：恒出现，展示行内已有数据
    /// （名称 / Bundle ID / 版本 / 到期日），无新后端。
    case info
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
    ///   - canEnableJIT: JIT 服务是否接线（仅侧载活动应用；
    ///     客人恒无 JIT 项，传 true 也不出现）。
    ///   - canReinstallFromSource: 源内是否有该应用的待更新
    ///     （仅侧载；无待更新时不出现从源重新安装）。
    ///   - canImportUpdate: 安装服务是否接线（仅侧载；
    ///     导入更新入口，P8-067）。
    static func actions(
        target: InstallationTarget,
        isHidden: Bool,
        isActive: Bool,
        canLaunch: Bool,
        canRefresh: Bool,
        canModify: Bool,
        canManageContainers: Bool = false,
        canCopyLaunchURL: Bool = false,
        canEnableJIT: Bool = false,
        canReinstallFromSource: Bool = false,
        canImportUpdate: Bool = false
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
            // 顺序对齐官方 orderedActions：刷新 / 重新安装 /
            // 启用 JIT / 信息 / 停用·启用 / 删除记录（官方
            // 的打开 / 重新签名 / 描述文件 / 换图标 / 备份 /
            // 删除应用在 LiveStore 无底层能力，不放假项）。
            var actions: [AppMenuAction] = []
            if canRefresh { actions.append(.refresh) }
            if canReinstallFromSource { actions.append(.reinstallFromSource) }
            if canImportUpdate { actions.append(.importUpdate) }
            if isActive {
                if canEnableJIT { actions.append(.enableJIT) }
            } else if canModify {
                actions.append(.activate)
            }
            actions.append(.info)
            if canModify {
                if isActive { actions.append(.deactivate) }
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

/// 首页排序模式（srv 2026-12-10 长按拖动排序）：名称
/// 升序 / 降序（既有能力）与手动顺序三选，与布局 /
/// 图标尺寸同在顶栏合并菜单的排序 Picker 里，当前项
/// 打勾、选择即持久化（Configuration.homeSortMode，
/// 旧 homeSortAscending 同步回写 / 推导兼容）。
/// 规则：升 / 降序只是显示口径，不改写已存手动序，
/// 切回手动即恢复原手动序；在名称模式下直接拖动则以
/// 当前显示序为种子切到手动（图标不跳位），此后拖动
/// 只改手动序。手动序为空时切到手动同样以当前显示序
/// 为种子（见 HomeViewModel）。
enum HomeSortMode: String, CaseIterable, Equatable {
    case nameAscending
    case nameDescending
    case manual

    /// 由持久化原始值还原；未设置（旧版本只有
    /// homeSortAscending）或未知值按旧升 / 降序推导，
    /// 不崩、不丢用户原有排序方向。
    init(storageValue: String?, legacyAscending: Bool) {
        if let storageValue,
           let mode = HomeSortMode(rawValue: storageValue) {
            self = mode
        } else {
            self = legacyAscending ? .nameAscending : .nameDescending
        }
    }

    /// 是否名称排序（升 / 降）；手动为 false。
    var isNameSort: Bool { self != .manual }
}

/// 首页手动顺序的纯逻辑（单测钉死）：一条 Bundle ID
/// 数组承载普通 / 隐藏两区，区内显示序即相对序。
/// 拖动只在区内重排：另一区的相对序与在数组中的
/// 占位不动；跨区拖动不接受（返回 nil，视图回弹）。
/// 新装客人追加末尾（其所在区末尾），卸载 / 对账
/// 清理已不存在的残留序。
enum HomeManualOrder {

    /// 持久化编解码清洗：去空串、去重（保留首次出现
    /// 的位置）。读回 Configuration.homeManualOrder 后
    /// 一律过此清洗，脏数据不进显示序。
    static func sanitized(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        return raw.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 与当前已安装集对账：已卸载的残留序移除，
    /// 新装（不在序中）按传入顺序追加末尾；既有相对
    /// 序不动。`installedIDs` 传名称升序（数据库取序），
    /// 多个新装客人之间即名称升序追加。
    static func reconciled(
        stored: [String],
        installedIDs: [String]
    ) -> [String] {
        let installed = Set(installedIDs)
        var result = sanitized(stored).filter { installed.contains($0) }
        let known = Set(result)
        result += installedIDs.filter { !known.contains($0) }
        return result
    }

    /// 区内移动：把 `draggedID` 移到 `targetID` 当前
    /// 所在位置（拖动悬停实时重排口径，落点即目标位）。
    /// `sectionIDs` 为该区当前显示序；被拖与目标必须
    /// 都在区内，否则返回 nil（跨区 / 搜索子集不接受）。
    /// 另一区成员在全序中的占位与相对序保持不变：
    /// 只把区内新序按原占位逐个填回。无实际变化时
    /// 返回原序（调用方据此免写盘）。
    static func applyingMove(
        order: [String],
        draggedID: String,
        targetID: String,
        sectionIDs: [String]
    ) -> [String]? {
        guard draggedID != targetID,
              let from = sectionIDs.firstIndex(of: draggedID),
              let to = sectionIDs.firstIndex(of: targetID)
        else {
            return draggedID == targetID
                && sectionIDs.contains(draggedID) ? order : nil
        }
        var section = sectionIDs
        section.remove(at: from)
        section.insert(draggedID, at: min(to, section.count))
        let sectionSet = Set(sectionIDs)
        var iterator = section.makeIterator()
        return order.map { id in
            sectionSet.contains(id) ? (iterator.next() ?? id) : id
        }
    }

    /// 无障碍前移 / 后移的目标位：区内相邻一位，
    /// 已在区首 / 区尾或不在区内返回 nil（不跨区）。
    static func adjacentTarget(
        sectionIDs: [String],
        id: String,
        offset: Int
    ) -> String? {
        guard offset != 0,
              let index = sectionIDs.firstIndex(of: id)
        else { return nil }
        let target = index + offset
        guard sectionIDs.indices.contains(target) else { return nil }
        return sectionIDs[target]
    }

    /// 卸载清理：移除该客人的残留序，其余相对序不动。
    static func removing(_ order: [String], id: String) -> [String] {
        order.filter { $0 != id }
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
/// 普通应用在前、隐藏应用在后，各区内保持当前排序
/// 模式（名称升 / 降序或手动序，只作用区内），搜索
/// 结果同样分区。视图按 `sections` 切分断行，隐藏区
/// 从整行起始。
enum HomeAppListFilter {

    /// 既有签名（名称升 / 降序），既有单测与调用兼容。
    static func visibleApps(
        _ apps: [InstalledAppListItem],
        searchText: String,
        showHidden: Bool,
        sortAscending: Bool
    ) -> [InstalledAppListItem] {
        visibleApps(
            apps,
            searchText: searchText,
            showHidden: showHidden,
            sortMode: sortAscending ? .nameAscending : .nameDescending,
            manualOrder: []
        )
    }

    static func visibleApps(
        _ apps: [InstalledAppListItem],
        searchText: String,
        showHidden: Bool,
        sortMode: HomeSortMode,
        manualOrder: [String]
    ) -> [InstalledAppListItem] {
        let sorted: [InstalledAppListItem]
        switch sortMode {
        case .nameAscending, .nameDescending:
            let ascending = sortMode == .nameAscending
            sorted = apps.sorted {
                ascending
                    ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending
            }
        case .manual:
            // 手动序：按序中位置排；不在序中的（新装
            // 未对账）排在已排序之后、彼此名称升序，
            // 与对账追加末尾口径一致，不跳到前面。
            let rank = Dictionary(
                uniqueKeysWithValues: HomeManualOrder
                    .sanitized(manualOrder)
                    .enumerated()
                    .map { ($0.element, $0.offset) }
            )
            sorted = apps.sorted { lhs, rhs in
                switch (rank[lhs.id], rank[rhs.id]) {
                case let (left?, right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil):
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                        == .orderedAscending
                }
            }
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

    /// 全集当前显示序的 ID 序列（普通区 + 隐藏区，
    /// 含未解锁隐藏应用）：名称模式下拖动 / 切手动
    /// 时以此为种子，保证图标不跳位、隐藏区序一并
    /// 种下（解锁后即为种子时的区内序）。
    static func seedOrder(
        _ apps: [InstalledAppListItem],
        sortMode: HomeSortMode,
        manualOrder: [String]
    ) -> [String] {
        visibleApps(
            apps,
            searchText: "",
            showHidden: true,
            sortMode: sortMode,
            manualOrder: manualOrder
        ).map(\.id)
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

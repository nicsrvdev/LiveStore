import Darwin
import Foundation
import Security

/// 类型化配置：读写 App Group suite 与标准 suite 的唯一入口。
///
/// 键名冻结：与 base（5620f55 / bba2709）完全一致——含 `betaUdpatesTrack` 的
/// 拼写错误。D-12：不做旧数据迁移，不读旧设置；新 App 从默认值启动，用户
/// 重新配置。键名保持冻结只是为了与 base 行为一致，避免无故改名。
/// 本文件只做键值读写，不做业务解释；未注明的默认值以 base 代码的
/// `registerDefaults` 为准，未给默认值的用可选值表示。
///
/// 两套 suite 的分工（与 base 一致）：
/// - 标准 suite（`UserDefaults.standard`）：SS 侧全部设置键。
/// - App Group suite（`appGroupIdentifier` 解析值，见下）：LC 侧全部设置键。
///
/// 安全缺口（S2）：`LCCertificateData` / `LCCertificatePassword`（明文证书与
/// 密码）故意不在这里提供访问器——D-12 取消迁移后，旧明文证书不再导入；
/// 证书只存在于宿主专属 Keychain，配置层不得再读写明文副本。
public final class Configuration: @unchecked Sendable {

    /// 裸 App Group 标识（entitlements / xcconfig 里的写法）。
    public static let baseAppGroupIdentifier = "group.com.nicsrvdev.livestore"

    /// 实际生效的 App Group 标识，进程内只解析一次（`static let`）。
    ///
    /// 不能写死裸值：用 SideStore 以个人 ID 重签安装时，重签会给
    /// App Group 加 team 后缀，实际 group 是
    /// `group.com.nicsrvdev.livestore.<TEAMID>`，裸值不是授权
    /// group。上一轮（f8f2eb1）按「裸值 containerURL 非 nil 就用、
    /// 否则 keychain 取 team ID 探后缀形」解析，真机 1.0 (5) 数据库
    /// 横幅仍在——该链有三处可失效且无从截图区分：裸值
    /// containerURL 可能非 nil 但容器不可写（误报可用）、
    /// bundleSeedID 查询可能失败或取不到 team 首段、DatabaseStack
    /// 抛错也可能与 group 无关。本轮解析顺序（新信息）：
    /// 1. 先读实际签名 entitlements 的
    ///    `com.apple.security.application-groups`（与 ObjC 侧
    ///    `LCSharedUtils.appGroupID` 兜底同源的 SecTask 路径；
    ///    Swift 侧无桥接声明，经 dlsym 调用，Widget 副本同法）——
    ///    这是重签后真实授权 group 的权威来源，不靠猜后缀。
    /// 2. 探活加强为容器可写性验证：containerURL 非 nil 且能
    ///    在容器内写探针文件才算可用，裸值误报不再胜出。
    /// 3. entitlements 读不到时才回落旧链（裸值 → team 后缀形，
    ///    同样过可写探活）；都不可用回落裸值（未签名 CI 行为
    ///    不变，调用方照旧收到 nil 容器并诚实报错）。
    /// Widget 侧 `WidgetDataStore.appGroupIdentifier` 是同一逻辑
    /// 的副本（Widget target 不含 Core），两处须一致。
    public static let appGroupIdentifier: String = appGroupResolution.identifier

    /// 解析诊断（语言中立的技术串）：解析到的 group、entitlements
    /// 里的全部 application-groups、容器路径有无与可写性。
    /// DatabaseStack 抛错时附在错误描述后，横幅第二行原样显示，
    /// 截图即可区分「group 解析错 / 容器不可写 / 与 group 无关
    /// 的打开失败」。不含任何凭据。
    public static var appGroupDiagnostic: String {
        let resolution = appGroupResolution
        let entitled = resolution.entitledIdentifiers.isEmpty
            ? "none"
            : resolution.entitledIdentifiers.joined(separator: ",")
        let container = resolution.containerPath ?? "none"
        let writable = resolution.isContainerWritable ? "yes" : "no"
        return "group=\(resolution.identifier) entitled=[\(entitled)] "
            + "container=\(container) writable=\(writable)"
    }

    private struct AppGroupResolution {
        let identifier: String
        let entitledIdentifiers: [String]
        let containerPath: String?
        let isContainerWritable: Bool
    }

    private static let appGroupResolution: AppGroupResolution = {
        let entitled = entitledAppGroupIdentifiers()
        let identifier = resolveAppGroupIdentifier(
            baseIdentifier: baseAppGroupIdentifier,
            entitledIdentifiers: entitled,
            teamIdentifierProvider: { keychainTeamIdentifier() },
            isContainerUsable: { isContainerUsable($0) }
        )
        let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: identifier
        )
        return AppGroupResolution(
            identifier: identifier,
            entitledIdentifiers: entitled,
            containerPath: containerURL?.path,
            isContainerWritable: containerURL.map { isWritableContainer(at: $0) } ?? false
        )
    }()

    // MARK: - App Group 解析（纯函数，可测）

    /// 候选顺序：裸值在前，team 后缀形在后。team ID 缺失 / 为空时
    /// 只有裸值一个候选（未签名时不拼后缀，避免空后缀候选）。
    static func appGroupCandidates(
        baseIdentifier: String,
        teamIdentifier: String?
    ) -> [String] {
        guard let teamIdentifier, !teamIdentifier.isEmpty else {
            return [baseIdentifier]
        }
        return [baseIdentifier, baseIdentifier + "." + teamIdentifier]
    }

    /// 选择逻辑（纯函数）：
    /// - entitlements 里有本 App 的 group（裸值或裸值 + 后缀）时
    ///   以它为准：按 entitlements 顺序选第一个容器可用的；都
    ///   不可用也返回第一个授权 group——非授权 group 在真机上
    ///   不可能有可用容器，改猜别的标识只会掩盖真实错误，且
    ///   诊断串需要报出真实授权值。此时不查 team ID。
    /// - entitlements 读不到 / 不含本 App 的 group 时回落旧链：
    ///   裸值可用用裸值，否则探 team 后缀形，都不可用回落裸值。
    ///   裸值可用时不调用 `teamIdentifierProvider`。
    /// `isContainerUsable` 必须是可写探活（见下），不是只查
    /// containerURL 非 nil。
    static func resolveAppGroupIdentifier(
        baseIdentifier: String,
        entitledIdentifiers: [String],
        teamIdentifierProvider: () -> String?,
        isContainerUsable: (String) -> Bool
    ) -> String {
        let entitled = entitledIdentifiers.filter {
            $0 == baseIdentifier || $0.hasPrefix(baseIdentifier + ".")
        }
        if let firstEntitled = entitled.first {
            for candidate in entitled where isContainerUsable(candidate) {
                return candidate
            }
            return firstEntitled
        }
        if isContainerUsable(baseIdentifier) {
            return baseIdentifier
        }
        let suffixedCandidates = appGroupCandidates(
            baseIdentifier: baseIdentifier,
            teamIdentifier: teamIdentifierProvider()
        ).dropFirst()
        for candidate in suffixedCandidates where isContainerUsable(candidate) {
            return candidate
        }
        return baseIdentifier
    }

    /// 容器可写探活：能在容器根写探针文件（随即删除）才算可用。
    /// 只查 containerURL 非 nil 会被未授权 group 的误报路径骗过：
    /// URL 非 nil 但目录不存在 / 不可写，DatabaseStack 建目录或
    /// 开 store 时才失败。探针名带 pid，避免多进程同名竞态；
    /// 删除失败不影响判定（写成功即证明可写）。
    static func isWritableContainer(
        at url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let probe = url.appendingPathComponent(
            ".livestore-write-probe-\(ProcessInfo.processInfo.processIdentifier)"
        )
        do {
            try Data().write(to: probe)
        } catch {
            return false
        }
        try? fileManager.removeItem(at: probe)
        return true
    }

    private static func isContainerUsable(_ identifier: String) -> Bool {
        guard let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: identifier
        ) else {
            return false
        }
        return isWritableContainer(at: url)
    }

    /// 从实际签名 entitlements 读 application-groups。SecTask 是
    /// 私有 API（ObjC 侧 `LCSharedUtils` 经 FoundationPrivate.h
    /// 声明后直调）；Swift 侧无声明、Widget target 也无桥接头，
    /// 故两处都经 dlsym 解析符号（与 DockSupport 探
    /// `_UISolariumEnabled` 同法）。符号缺失 / 读取失败返回空
    /// 数组，解析回落旧链，不崩溃。
    private static func entitledAppGroupIdentifiers() -> [String] {
        typealias CreateFromSelf =
            @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
        typealias CopyValueForEntitlement =
            @convention(c) (
                UnsafeMutableRawPointer, CFString, UnsafeMutableRawPointer?
            ) -> Unmanaged<AnyObject>?
        typealias CFReleaseFunction =
            @convention(c) (UnsafeMutableRawPointer) -> Void
        // RTLD_DEFAULT
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(handle, "SecTaskCopyValueForEntitlement")
        else {
            return []
        }
        let createFromSelf = unsafeBitCast(createSymbol, to: CreateFromSelf.self)
        let copyValue = unsafeBitCast(copySymbol, to: CopyValueForEntitlement.self)
        guard let task = createFromSelf(nil) else { return [] }
        defer {
            if let releaseSymbol = dlsym(handle, "CFRelease") {
                unsafeBitCast(releaseSymbol, to: CFReleaseFunction.self)(task)
            }
        }
        guard let value = copyValue(
            task,
            "com.apple.security.application-groups" as CFString,
            nil
        )?.takeRetainedValue() else {
            return []
        }
        return value as? [String] ?? []
    }

    /// 从 Keychain access group（`<TEAMID>.<bundleID>`）取首段
    /// team ID；缺失 / 首段为空返回 nil。
    static func teamIdentifier(fromAccessGroup accessGroup: String?) -> String? {
        guard let accessGroup else { return nil }
        let first = accessGroup.components(separatedBy: ".").first ?? ""
        return first.isEmpty ? nil : first
    }

    /// 公开 API 取 team ID：bundleSeedID 技巧（与 ObjC 侧
    /// `LCSharedUtils.teamIdentifier` 的 SecItem 兜底同写法）——
    /// 查 / 建一条临时 generic password，读其 access group 首段，
    /// 随即删掉临时条目。任何一步失败返回 nil，解析回落裸值。
    /// 注意 entitlements 的 keychain-access-groups 首项是
    /// `$(AppIdentifierPrefix)com.nicsrvdev.livestore.shared`，
    /// 无显式 access group 的条目落入首项，首段仍是 team ID；
    /// 但重签后该列表由描述文件决定，本路径只作兜底。
    private static func keychainTeamIdentifier() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "bundleSeedID",
            kSecAttrService as String: "",
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            status = SecItemAdd(query as CFDictionary, &result)
        }
        guard status == errSecSuccess else { return nil }
        _ = SecItemDelete(query as CFDictionary)
        guard let attributes = result as? NSDictionary,
              let accessGroup = attributes[kSecAttrAccessGroup as String] as? String
        else { return nil }
        return teamIdentifier(fromAccessGroup: accessGroup)
    }

    /// 键名常量：与 base 逐字一致。
    public enum Keys {
        // MARK: - 标准 suite：网络 / 回环（ConnectionConfig）
        public static let tunnelOverridePeerIp = "TunnelOverridePeerIp"
        public static let excludedPeerIPs = "ExcludedPeerIPs"
        public static let remoteServerIp = "RemoteServerIp"
        /// 上次自动发现推导出的隧道对端（P8-068 持久化，
        /// 冷启动 intent 进程注入前钉端点用）。
        public static let lastDerivedTunnelPeerIp =
            "LastDerivedTunnelPeerIp"
        /// 回环自动发现开关（srv 2026-12-10：默认自动发现，
        /// 自定义地址/端口为手动覆盖）。
        public static let isLoopbackAutoDiscoveryEnabled = "isLoopbackAutoDiscoveryEnabled"
        /// 自定义回环端口（手动覆盖值；自动发现时保留不丢，
        /// 关闭自动发现后重新生效）。
        public static let customLoopbackPort = "customLoopbackPort"
        public static let wireGuardServerHost = "WireGuardServerHost"
        public static let wireGuardServerPort = "WireGuardServerPort"
        public static let useLocalVPN = "useLocalVPN"
        public static let enableEMPforWireguard = "enableEMPforWireguard"
        public static let minimuxerGatewayBackend = "minimuxerGatewayBackend"
        public static let acceptIPv6ConnectionConfig = "acceptIPv6ConnectionConfig"

        // MARK: - 标准 suite：蜂窝续签
        public static let isCellularRefreshEnabled = "isCellularRefreshEnabled"
        public static let cellularRefreshDataTurnedOff = "cellularRefreshDataTurnedOff"
        public static let turnOffDataShortcutName = "turnOffDataShortcutName"
        public static let turnOnDataShortcutName = "turnOnDataShortcutName"
        public static let isAutoLoopbackEnabled = "isAutoLoopbackEnabled"
        public static let loopbackOnShortcutName = "loopbackOnShortcutName"
        public static let loopbackOffShortcutName = "loopbackOffShortcutName"
        public static let proxyOnShortcutName = "proxyOnShortcutName"
        public static let autoLoopbackFinishAction = "autoLoopbackFinishAction"

        // MARK: - 标准 suite：续签通知 / 后台
        public static let isRenewalNotificationEnabled = "isRenewalNotificationEnabled"
        public static let renewalNotificationMode = "renewalNotificationMode"
        public static let isInstallSuccessNotificationEnabled = "isInstallSuccessNotificationEnabled"
        public static let isBackgroundRefreshEnabled = "isBackgroundRefreshEnabled"
        public static let isBackgroundServiceEnabled = "isBackgroundServiceEnabled"
        public static let backgroundServiceMode = "backgroundServiceMode"

        // MARK: - 标准 suite：配对
        public static let activePairingProtocol = "activePairingProtocol"
        public static let preferredPairingProtocol = "preferredPairingProtocol"
        public static let remotePairingPortOverride = "remotePairingPortOverride"
        public static let lastDiscoveredRemotePairingPort = "lastDiscoveredRemotePairingPort"
        public static let isAutoRetryRemotePairingPortEnabled = "isAutoRetryRemotePairingPortEnabled"
        public static let pairingFileEditSuppressedSHAs = "pairingFileEditSuppressedSHAs"
        public static let isPairingReset = "isPairingReset"

        // MARK: - 标准 suite：账户 / Anisette
        public static let isDeviceRegistered = "isDeviceRegistered"
        public static let keepSigningCertsAfterLogout = "keepSigningCertsAfterLogout"
        public static let keepAnisetteDataAfterLogout = "keepAnisetteDataAfterLogout"
        public static let keepAnisetteHeadersAfterLogout = "keepAnisetteHeadersAfterLogout"
        public static let keepSideSignHeadersAfterLogout = "keepSideSignHeadersAfterLogout"
        public static let customAnisetteURL = "customAnisetteURL"
        public static let useOnDeviceAnisette = "useOnDeviceAnisette"
        public static let isAnisetteOfflineMode = "isAnisetteOfflineMode"
        public static let disableAnisetteRotation = "disableAnisetteRotation"
        // Anisette 客户端配置覆盖（Phase 8 P8-009；与 SideStore
        // AnisetteConfig 字段一一对应，空 = 回落 SideSign 默认值）。
        public static let anisetteClientInfoOverride = "anisetteClientInfoOverride"
        public static let anisetteUserAgentOverride = "anisetteUserAgentOverride"
        public static let anisetteDeviceIDOverride = "anisetteDeviceIDOverride"
        public static let anisetteLocalUserIDOverride = "anisetteLocalUserIDOverride"
        public static let anisetteLocaleOverride = "anisetteLocaleOverride"
        public static let anisetteTimeZoneOverride = "anisetteTimeZoneOverride"
        public static let anisetteXcodeVersionOverride = "anisetteXcodeVersionOverride"
        public static let anisetteSerialNumberOverride = "anisetteSerialNumberOverride"
        public static let anisetteRoutingInfoOverride = "anisetteRoutingInfoOverride"
        // 账号非敏感元数据（Phase 7 Wave 1b 新增；会话本体只在 Keychain）。
        public static let accountDisplayName = "accountDisplayName"
        public static let accountEmail = "accountEmail"
        public static let accountTeamID = "accountTeamID"
        /// 当前选中团队是否免费（P8-046；nil = 未知）。
        public static let accountTeamIsFree = "accountTeamIsFree"

        // MARK: - 标准 suite：Beta / 调试
        public static let isBetaUpdatesEnabled = "isBetaUpdatesEnabled"
        /// 注意：键名拼写错误 `Udpates` 是 base 的原样，迁移时必须保留。
        public static let betaUdpatesTrack = "betaUdpatesTrack"
        public static let isDebugModeEnabled = "isDebugModeEnabled"
        /// 最低日志级别（P8-023，标准 suite；存 `LogLevel` rawValue）。
        public static let logMinimumLevel = "logMinimumLevel"

        // MARK: - App Group suite：自动刷新
        public static let lcAutoRefreshEnabled = "LCAutoRefreshEnabled"
        /// 应用剩余天数阈值（唯一触发条件，srv 2026-12-10 简化，
        /// 已取消续签间隔）：打开 App 时任一应用剩余严格小于
        /// 本值才执行续签。
        public static let lcAutoRefreshRemainingThresholdDays = "LCAutoRefreshRemainingThresholdDays"
        public static let lcAutoRefreshLastSuccess = "LCAutoRefreshLastSuccess"
        public static let lcAutoRefreshLastAttempt = "LCAutoRefreshLastAttempt"
        /// 已成功续签的轮次标识（触发应用的最早到期日）：同一
        /// 到期日仍小于阈值时不重复执行，到期日变化照常触发。
        public static let lcAutoRefreshHandledExpiration = "LCAutoRefreshHandledExpiration"
        /// 蜂窝确认弹窗已为哪一轮（最早到期日）取消过：本轮不
        /// 反复弹窗，药丸保留黄色提醒，切回 Wi-Fi 自动执行。
        public static let lcAutoRefreshPromptDismissedForExpiration = "LCAutoRefreshPromptDismissedForExpiration"

        // MARK: - App Group suite：JIT / 保活 / 多任务
        public static let lcJITEnablerType = "LCJITEnablerType"
        public static let lcSideJITServerAddress = "LCSideJITServerAddress"
        public static let lcDeviceUDID = "LCDeviceUDID"
        public static let lcKeepAliveEnabled = "LCKeepAliveEnabled"
        public static let lcKeepAliveWatchdogEnabled = "LCKeepAliveWatchdogEnabled"
        public static let lcKeepAliveLimitMinutes = "LCKeepAliveLimitMinutes"
        public static let lcKeepAliveLogEnabled = "LCKeepAliveLogEnabled"
        public static let lcMultitaskMode = "LCMultitaskMode"
        /// 全局“在多任务舞台启动”开关（标准 suite；base `LCAppModel.shouldLaunchInMultitaskMode`）。
        /// Phase 1 的键表漏了它，Phase 3 补上。
        public static let lcLaunchInMultitaskMode = "LCLaunchInMultitaskMode"
        /// 启动时忽略 JIT 检查（标准 suite；base `LCBootstrap.checkJITEnabled`）。
        public static let lcIgnoreJITOnLaunch = "LCIgnoreJITOnLaunch"

        // MARK: - App Group suite：证书元数据（非敏感部分）
        public static let lcCertificateTeamId = "LCCertificateTeamId"
        public static let lcCertificateUpdateDate = "LCCertificateUpdateDate"

        // MARK: - App Group suite：其他

        // MARK: - 标准 suite：首页偏好（Phase 7 Wave 3 新增）
        public static let homeAppLayout = "homeAppLayout"
        /// 首页客人应用图标尺寸档位（"small" / "medium" /
        /// "large"）；默认中档（原有尺寸）。
        public static let homeIconSize = "homeIconSize"
        /// 首页图标网格列数（3–7 的整数）；默认 5 列
        /// （P8-063：与图标尺寸档位解耦）。
        public static let homeIconGridColumns = "homeIconGridColumns"
        /// 首页图标网格图标缩放（0.7–1.0 的小数）；默认 1.0
        /// 即现尺寸（P8-063：排列菜单滑块手动调）。
        public static let homeIconGridScale = "homeIconGridScale"
        public static let homeSortAscending = "homeSortAscending"
        /// 首页排序模式（"nameAscending" / "nameDescending" /
        /// "manual"）；未设置时由旧 homeSortAscending 推导。
        public static let homeSortMode = "homeSortMode"
        /// 首页手动排序的客人 Bundle ID 顺序（字符串数组，
        /// 普通 / 隐藏两区共用一条序，区内相对序即显示序）。
        public static let homeManualOrder = "homeManualOrder"
        public static let homeHiddenAppsHintDismissed = "homeHiddenAppsHintDismissed"
        /// 首页证书到期横幅开关（Phase 8 P8-007 新增）；默认开。
        public static let showCertificateExpiryBanner = "showCertificateExpiryBanner"
        /// 软件源更新上次自动检查尝试时间（Date，标准 suite）；
        /// 回前台 12 小时节流判定读它，重启保留。
        public static let sourceUpdateLastCheckAt = "sourceUpdateLastCheckAt"

        // MARK: - 标准 suite：设置真开关（Phase 7 Wave 4a 新增 / 补齐）
        /// 诊断分类解锁态（三指上滑三次切换，持久化）。
        public static let diagnosticsUnlocked = "diagnosticsUnlocked"
        /// 刷新 / 安装期间禁用空闲超时（阻止自动休眠）。
        public static let disableIdleTimeoutDuringRefresh = "disableIdleTimeoutDuringRefresh"
        /// 向 LiveStore 自身加载模块（base `LCLoadTweaksToSelf`，标准 suite；
        /// 消费点 LCBootstrap 启动期读标准 suite 同键）。
        public static let lcLoadTweaksToSelf = "LCLoadTweaksToSelf"
        /// 启动时忽略 JIT（已有访问器，键在此登记完整性）。
        // （lcIgnoreJITOnLaunch 见上方 JIT 区）
        /// 退出时保留所选应用（base `LCKeepSelectedWhenQuit`，标准 suite）。
        public static let lcKeepSelectedWhenQuit = "LCKeepSelectedWhenQuit"
        /// 等待调试器（base `LCWaitForDebugger`，标准 suite；
        /// 消费点 LCBootstrap 读标准 suite 同键）。
        public static let lcWaitForDebugger = "LCWaitForDebugger"
        /// 允许 LiveProcess 访问私有数据（base 同键，标准 suite；
        /// 消费点 AppSceneViewController 读标准 suite 同键）。
        public static let lcSharePrivateDataWithLiveProcess = "LCSharePrivateDataWithLiveProcess"
        /// 禁用 LiveProcess 看门狗终止（base `BKNoWatchdogs`，标准 suite）。
        public static let bkNoWatchdogs = "BKNoWatchdogs"
        /// 静默切换应用（base `LCSwitchAppWithoutAsking`，标准 suite；
        /// 消费点 TweakLoader UIKit+GuestHooks 读 lcUserDefaults 同键）。
        public static let lcSwitchAppWithoutAsking = "LCSwitchAppWithoutAsking"
        /// 总是在当前应用打开链接（base `LCOpenWebPageWithoutAsking`，
        /// 标准 suite；消费点同上）。
        public static let lcOpenWebPageWithoutAsking = "LCOpenWebPageWithoutAsking"
        /// 桌面图标增加边框（base `LCFrameShortcutIcons`，标准 suite；
        /// 消费点 LCAppInfo 读标准 suite 同键）。
        public static let lcFrameShortcutIcons = "LCFrameShortcutIcons"
        /// 启动时最大化（base `LCLaunchMultitaskMaximized`，标准 suite；
        /// 消费点 DecoratedAppSceneViewController 读 lcUserDefaults 同键）。
        public static let lcLaunchMultitaskMaximized = "LCLaunchMultitaskMaximized"
        /// 隐藏窗口栏（base `LCHideWindowBar`，标准 suite；
        /// 消费点 DecoratedAppSceneViewController 读 lcUserDefaults 同键）。
        public static let lcHideWindowBar = "LCHideWindowBar"

        // MARK: - App Group suite：设置真开关（Phase 7 Wave 4a 补齐）
        /// 不签名新应用（base `LCDontSignApp`，App Group suite）。
        public static let lcDontSignApp = "LCDontSignApp"
        /// 应用列表动态颜色（base `dynamicColors`，App Group suite）。
        public static let dynamicColors = "dynamicColors"
        /// 深色模式应用图标（base `darkModeIcon`，App Group suite；
        /// 消费点 MultitaskDockView / LCFanQuickSwitch 读 App Group 同键）。
        public static let darkModeIcon = "darkModeIcon"
        /// 底部窗口栏（base `LCMultitaskBottomWindowBar`，App Group；
        /// 消费点 DecoratedAppSceneViewController 读 lcSharedDefaults 同键）。
        public static let lcMultitaskBottomWindowBar = "LCMultitaskBottomWindowBar"
        /// 自动结束画中画（base `LCAutoEndPiP`，App Group；
        /// 消费点 PiPManager 读 lcSharedDefaults 同键）。
        public static let lcAutoEndPiP = "LCAutoEndPiP"
        /// 跳过已终止界面（base `LCSkipTerminatedScreen`，App Group；
        /// 消费点 DockSupport / DecoratedAppSceneViewController 同键）。
        public static let lcSkipTerminatedScreen = "LCSkipTerminatedScreen"
        /// 重新启动已终止应用（base `LCRestartTerminatedApp`，App Group；
        /// 消费点 DockSupport 读 App Group 同键）。
        public static let lcRestartTerminatedApp = "LCRestartTerminatedApp"
        /// 仅舞台一个应用（base `LCMaxOneAppOnStage`，App Group；
        /// 消费点 MultitaskDockView 读 App Group 同键）。
        public static let lcMaxOneAppOnStage = "LCMaxOneAppOnStage"
        /// 重定向 URL 到宿主（base `LCRedirectURLToHost`，App Group；
        /// 消费点 TweakLoader UIKit+GuestHooks 读 lcSharedDefaults 同键）。
        public static let lcRedirectURLToHost = "LCRedirectURLToHost"
        /// Dock 宽度 pt（base `LCDockWidth`，App Group；
        /// 消费点 MultitaskDockView 读 App Group 同键，缺省 90）。
        public static let lcDockWidth = "LCDockWidth"
        /// 呼吸灯颜色预设 rawValue（base `LCBreathingLightColor`，
        /// App Group；消费点 MultitaskDockView 同键）。
        public static let lcBreathingLightColor = "LCBreathingLightColor"
        /// 多实例启动优先级 scheme 列表（base `LCMultiLaunchPriority`，
        /// App Group；消费点 LCSharedUtils.lcUrlSchemes 同键）。
        public static let lcMultiLaunchPriority = "LCMultiLaunchPriority"
        /// 默认 32 位模拟器 bundle 文件夹名（base
        /// `LCSelected32BitEmulator`，App Group；消费点 LCBootstrap
        /// 读 lcSharedDefaults 同键，空 = 未选）。
        public static let lcSelected32BitEmulator = "LCSelected32BitEmulator"
    }

    private let standard: UserDefaults
    private let appGroup: UserDefaults

    /// App Group suite 是否可用。不可用时 App Group 侧键回落到标准 suite
    /// （base 的 fail-open 行为）；调用方可用本标志显性提示，而不是静默降级。
    ///
    /// 调用点防护核查（审计 P2-7，2026-12-08）：生产代码 5 处构造均为默认
    /// 参数；App Group 侧键只是容器侧偏好（自动刷新、安装历史等），不含
    /// 证书或密钥（证书只走统一 Keychain，D-10）；数据库与任务持久化在
    /// App Group 不可用时各自抛错（`DatabaseStack` / `PersistentTaskManager`），
    /// 不依赖本回落。故回落的最坏后果是容器侧偏好写进标准 suite，无敏感
    /// 读取受影响。
    public let isAppGroupSuiteAvailable: Bool

    /// - Parameters:
    ///   - standard: 标准 suite，默认 `UserDefaults.standard`。
    ///   - appGroup: App Group suite；打不开时（无 entitlement）回落到标准
    ///     suite，并以 `isAppGroupSuiteAvailable == false` 显性暴露。
    public init(
        standard: UserDefaults = .standard,
        appGroup: UserDefaults? = UserDefaults(suiteName: appGroupIdentifier)
    ) {
        self.standard = standard
        self.appGroup = appGroup ?? standard
        self.isAppGroupSuiteAvailable = appGroup != nil
    }

    // MARK: - 网络 / 回环（标准 suite）

    /// 对端 IP 覆盖；为空时按远端服务器 IP 推导端点。用户按自己的回环工具
    /// 配置（D-01，工具可替换，不写死地址）。这是回环端点（连接）配置，
    /// 保留不变；srv 2026-12-08 决定后刷新模式不再据其可达性直刷。
    public var tunnelOverridePeerIp: String {
        get { string(Keys.tunnelOverridePeerIp, in: standard, default: "") }
        set { standard.set(newValue, forKey: Keys.tunnelOverridePeerIp) }
    }

    /// 排除的对端 IP 列表（单 IP 与 CIDR，IPv4）；默认空。
    public var excludedPeerIPs: [String] {
        get { standard.stringArray(forKey: Keys.excludedPeerIPs) ?? [] }
        set { standard.set(newValue, forKey: Keys.excludedPeerIPs) }
    }

    /// 远端服务器 IP，默认 `10.7.0.1`。
    public var remoteServerIp: String {
        get { string(Keys.remoteServerIp, in: standard, default: "10.7.0.1") }
        set { standard.set(newValue, forKey: Keys.remoteServerIp) }
    }

    /// 上次自动发现推导出的隧道对端 IP（P8-068）：推导在
    /// 前台成功时持久化，锁屏/冷启动 intent 进程推导探针
    /// 失败清端点时，注入前以此钉住 gateway 端点。空串表示
    /// 从未推导成功过。
    public var lastDerivedTunnelPeerIp: String {
        get {
            string(Keys.lastDerivedTunnelPeerIp, in: standard,
                   default: "")
        }
        set { standard.set(newValue, forKey: Keys.lastDerivedTunnelPeerIp) }
    }

    /// 回环自动发现是否开启，默认开启（srv 2026-12-10）。
    /// 开启时生效端点来自自动发现（对端推导 + Bonjour 端口发现）；
    /// 保存自定义地址/端口即切换为手动覆盖并关闭本开关。
    public var isLoopbackAutoDiscoveryEnabled: Bool {
        get { bool(Keys.isLoopbackAutoDiscoveryEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isLoopbackAutoDiscoveryEnabled) }
    }

    /// 自定义回环端口（手动覆盖）；nil 表示从未保存过自定义端口，
    /// 展示与生效回落到已解析端口（覆盖 > 上次发现 > 默认）。
    public var customLoopbackPort: Int? {
        get { optionalInteger(Keys.customLoopbackPort, in: standard) }
        set { setOptionalInteger(newValue, forKey: Keys.customLoopbackPort, in: standard) }
    }

    /// WireGuard 后端描述（P2-4，Phase 4）：这四个键只是“可选后端”的
    /// 描述，不参与回环端点推导——回环端点只由 `remoteServerIp` /
    /// `tunnelOverridePeerIp` 决定（见 Network 层的回环 Provider）；
    /// `enableEMPforWireguard` 默认 false，不默认开启。回环只走
    /// minimuxer，不走 WireGuard 隧道本身。
    public var wireGuardServerHost: String {
        get { string(Keys.wireGuardServerHost, in: standard, default: "127.0.0.1") }
        set { standard.set(newValue, forKey: Keys.wireGuardServerHost) }
    }

    public var wireGuardServerPort: Int {
        get { integer(Keys.wireGuardServerPort, in: standard, default: 51820) }
        set { standard.set(newValue, forKey: Keys.wireGuardServerPort) }
    }

    public var useLocalVPN: Bool {
        get { bool(Keys.useLocalVPN, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.useLocalVPN) }
    }

    public var enableEMPforWireguard: Bool {
        get { bool(Keys.enableEMPforWireguard, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.enableEMPforWireguard) }
    }

    /// minimuxer 网关后端，默认 `idevice`。
    public var minimuxerGatewayBackend: String {
        get { string(Keys.minimuxerGatewayBackend, in: standard, default: "idevice") }
        set { standard.set(newValue, forKey: Keys.minimuxerGatewayBackend) }
    }

    public var acceptIPv6ConnectionConfig: Bool {
        get { bool(Keys.acceptIPv6ConnectionConfig, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.acceptIPv6ConnectionConfig) }
    }

    // MARK: - 蜂窝续签（标准 suite）

    /// 蜂窝转跳刷新总开关（Phase 7 Wave 4a 定语义）：srv 2026-12-08
    /// 决定应用内蜂窝刷新走 TurnOffData / TurnOnData 转跳；本开关
    /// 默认开（保持决定后的现行行为），关时应用内蜂窝刷新在管线
    /// 入口明确失败并提示，不执行转跳、更不恢复直刷。Wi-Fi 直刷
    /// 与四步工作流会话（快捷指令开关数据）不受本开关影响。
    /// 消费点：`RefreshServiceImpl` 批次入口（mode == .shortcutJumps）。
    public var isCellularRefreshEnabled: Bool {
        get { bool(Keys.isCellularRefreshEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isCellularRefreshEnabled) }
    }

    // Silent 直刷开关已移除（srv 2026-12-08 22:45 决定：LiveStore
    // 先不做蜂窝数据直接刷新，应用内蜂窝刷新走转跳）。键与访问器
    // 一并删除，旧值即使残留在 defaults 里也无人读取、无 UI 入口，
    // 不存在被误开的可能。

    /// 数据开关崩溃恢复用的持久化镜像。
    public var cellularRefreshDataTurnedOff: Bool {
        get { bool(Keys.cellularRefreshDataTurnedOff, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.cellularRefreshDataTurnedOff) }
    }

    public var turnOffDataShortcutName: String {
        get { string(Keys.turnOffDataShortcutName, in: standard, default: "TurnOffData") }
        set { standard.set(newValue, forKey: Keys.turnOffDataShortcutName) }
    }

    public var turnOnDataShortcutName: String {
        get { string(Keys.turnOnDataShortcutName, in: standard, default: "TurnOnData") }
        set { standard.set(newValue, forKey: Keys.turnOnDataShortcutName) }
    }

    /// 自动开启回环总开关，默认关：开启后刷新/安装前回环未就绪时，
    /// 提示跳转「开启回环」快捷指令，返回后继续；完成后按
    /// `autoLoopbackFinishAction` 执行收尾快捷指令。
    public var isAutoLoopbackEnabled: Bool {
        get { bool(Keys.isAutoLoopbackEnabled, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.isAutoLoopbackEnabled) }
    }

    /// 开启回环快捷指令名，默认空（未填写时跳转前明确提示）。
    public var loopbackOnShortcutName: String {
        get { string(Keys.loopbackOnShortcutName, in: standard, default: "") }
        set { standard.set(newValue, forKey: Keys.loopbackOnShortcutName) }
    }

    /// 关闭回环快捷指令名（收尾动作为关闭回环时用），默认空。
    public var loopbackOffShortcutName: String {
        get { string(Keys.loopbackOffShortcutName, in: standard, default: "") }
        set { standard.set(newValue, forKey: Keys.loopbackOffShortcutName) }
    }

    /// 开启代理快捷指令名（收尾动作为开启代理时用），默认空。
    public var proxyOnShortcutName: String {
        get { string(Keys.proxyOnShortcutName, in: standard, default: "") }
        set { standard.set(newValue, forKey: Keys.proxyOnShortcutName) }
    }

    /// 自动开启回环的收尾动作：`closeLoopback`（默认，关闭回环）
    /// 或 `openProxy`（开启代理）。
    public var autoLoopbackFinishAction: String {
        get { string(Keys.autoLoopbackFinishAction, in: standard, default: "closeLoopback") }
        set { standard.set(newValue, forKey: Keys.autoLoopbackFinishAction) }
    }

    // MARK: - 续签通知 / 后台（标准 suite）

    public var isRenewalNotificationEnabled: Bool {
        get { bool(Keys.isRenewalNotificationEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isRenewalNotificationEnabled) }
    }

    /// 通知方式，默认 `all`。
    public var renewalNotificationMode: String {
        get { string(Keys.renewalNotificationMode, in: standard, default: "all") }
        set { standard.set(newValue, forKey: Keys.renewalNotificationMode) }
    }

    /// 安装成功通知开关，默认开（P8-047）。只管安装成功
    /// 通知；安装失败通知不受它影响（仍走总开关与方式）。
    public var isInstallSuccessNotificationEnabled: Bool {
        get { bool(Keys.isInstallSuccessNotificationEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isInstallSuccessNotificationEnabled) }
    }

    public var isBackgroundRefreshEnabled: Bool {
        get { bool(Keys.isBackgroundRefreshEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isBackgroundRefreshEnabled) }
    }

    public var isBackgroundServiceEnabled: Bool {
        get { bool(Keys.isBackgroundServiceEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isBackgroundServiceEnabled) }
    }

    /// 后台服务模式，默认 `audio`。
    public var backgroundServiceMode: String {
        get { string(Keys.backgroundServiceMode, in: standard, default: "audio") }
        set { standard.set(newValue, forKey: Keys.backgroundServiceMode) }
    }

    // MARK: - 配对（标准 suite）

    public var activePairingProtocol: String? {
        get { standard.string(forKey: Keys.activePairingProtocol) }
        set { standard.set(newValue, forKey: Keys.activePairingProtocol) }
    }

    public var preferredPairingProtocol: String? {
        get { standard.string(forKey: Keys.preferredPairingProtocol) }
        set { standard.set(newValue, forKey: Keys.preferredPairingProtocol) }
    }

    public var remotePairingPortOverride: Int? {
        get { optionalInteger(Keys.remotePairingPortOverride, in: standard) }
        set { setOptionalInteger(newValue, forKey: Keys.remotePairingPortOverride, in: standard) }
    }

    public var lastDiscoveredRemotePairingPort: Int? {
        get { optionalInteger(Keys.lastDiscoveredRemotePairingPort, in: standard) }
        set { setOptionalInteger(newValue, forKey: Keys.lastDiscoveredRemotePairingPort, in: standard) }
    }

    public var isAutoRetryRemotePairingPortEnabled: Bool {
        get { bool(Keys.isAutoRetryRemotePairingPortEnabled, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isAutoRetryRemotePairingPortEnabled) }
    }

    public var pairingFileEditSuppressedSHAs: [String: Bool] {
        get { standard.dictionary(forKey: Keys.pairingFileEditSuppressedSHAs) as? [String: Bool] ?? [:] }
        set { standard.set(newValue, forKey: Keys.pairingFileEditSuppressedSHAs) }
    }

    public var isPairingReset: Bool {
        get { bool(Keys.isPairingReset, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.isPairingReset) }
    }

    // MARK: - 账户 / Anisette（标准 suite）

    public var isDeviceRegistered: Bool {
        get { bool(Keys.isDeviceRegistered, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.isDeviceRegistered) }
    }

    public var keepSigningCertsAfterLogout: Bool {
        get { bool(Keys.keepSigningCertsAfterLogout, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.keepSigningCertsAfterLogout) }
    }

    public var keepAnisetteDataAfterLogout: Bool {
        get { bool(Keys.keepAnisetteDataAfterLogout, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.keepAnisetteDataAfterLogout) }
    }

    public var keepAnisetteHeadersAfterLogout: Bool {
        get { bool(Keys.keepAnisetteHeadersAfterLogout, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.keepAnisetteHeadersAfterLogout) }
    }

    public var keepSideSignHeadersAfterLogout: Bool {
        get { bool(Keys.keepSideSignHeadersAfterLogout, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.keepSideSignHeadersAfterLogout) }
    }

    public var customAnisetteURL: String? {
        get { standard.string(forKey: Keys.customAnisetteURL) }
        set { standard.set(newValue, forKey: Keys.customAnisetteURL) }
    }

    public var useOnDeviceAnisette: Bool {
        get { bool(Keys.useOnDeviceAnisette, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.useOnDeviceAnisette) }
    }

    public var isAnisetteOfflineMode: Bool {
        get { bool(Keys.isAnisetteOfflineMode, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.isAnisetteOfflineMode) }
    }

    public var disableAnisetteRotation: Bool {
        get { bool(Keys.disableAnisetteRotation, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.disableAnisetteRotation) }
    }

    /// Anisette 客户端配置覆盖：clientInfo（空回落默认）。
    public var anisetteClientInfoOverride: String? {
        get { standard.string(forKey: Keys.anisetteClientInfoOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteClientInfoOverride) }
    }

    /// Anisette 客户端配置覆盖：userAgent（空回落默认）。
    public var anisetteUserAgentOverride: String? {
        get { standard.string(forKey: Keys.anisetteUserAgentOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteUserAgentOverride) }
    }

    /// Anisette 客户端配置覆盖：deviceID。
    public var anisetteDeviceIDOverride: String? {
        get { standard.string(forKey: Keys.anisetteDeviceIDOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteDeviceIDOverride) }
    }

    /// Anisette 客户端配置覆盖：localUserID。
    public var anisetteLocalUserIDOverride: String? {
        get { standard.string(forKey: Keys.anisetteLocalUserIDOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteLocalUserIDOverride) }
    }

    /// Anisette 客户端配置覆盖：locale。
    public var anisetteLocaleOverride: String? {
        get { standard.string(forKey: Keys.anisetteLocaleOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteLocaleOverride) }
    }

    /// Anisette 客户端配置覆盖：timeZone。
    public var anisetteTimeZoneOverride: String? {
        get { standard.string(forKey: Keys.anisetteTimeZoneOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteTimeZoneOverride) }
    }

    /// Anisette 客户端配置覆盖：Xcode 版本头（空回落默认）。
    public var anisetteXcodeVersionOverride: String? {
        get { standard.string(forKey: Keys.anisetteXcodeVersionOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteXcodeVersionOverride) }
    }

    /// Anisette 客户端配置覆盖：serialNumber。
    public var anisetteSerialNumberOverride: String? {
        get { standard.string(forKey: Keys.anisetteSerialNumberOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteSerialNumberOverride) }
    }

    /// Anisette 客户端配置覆盖：routingInfo。
    public var anisetteRoutingInfoOverride: String? {
        get { standard.string(forKey: Keys.anisetteRoutingInfoOverride) }
        set { standard.set(newValue, forKey: Keys.anisetteRoutingInfoOverride) }
    }


    /// 已登录账号显示名（非敏感元数据；会话本体只在 Keychain）。
    public var accountDisplayName: String? {
        get { standard.string(forKey: Keys.accountDisplayName) }
        set { standard.set(newValue, forKey: Keys.accountDisplayName) }
    }

    /// 已登录账号邮箱 / Apple ID（非敏感元数据）。
    public var accountEmail: String? {
        get { standard.string(forKey: Keys.accountEmail) }
        set { standard.set(newValue, forKey: Keys.accountEmail) }
    }

    /// 当前选中团队 ID（非敏感元数据）。
    public var accountTeamID: String? {
        get { standard.string(forKey: Keys.accountTeamID) }
        set { standard.set(newValue, forKey: Keys.accountTeamID) }
    }

    /// 当前选中团队是否免费（P8-046；非敏感元数据，源自登录时
    /// 门户团队列表 `Team.type == .free`）。nil = 未知（未登录
    /// 或无选中团队），判定层保守按免费处理。用
    /// `object(forKey:) as? Bool` 取值以保留 nil——
    /// `bool(forKey:)` 缺省返回 false，会把「未知」误读成「付费」。
    public var accountTeamIsFree: Bool? {
        get { standard.object(forKey: Keys.accountTeamIsFree) as? Bool }
        set { standard.set(newValue, forKey: Keys.accountTeamIsFree) }
    }

    // MARK: - Beta / 调试（标准 suite）

    public var isBetaUpdatesEnabled: Bool {
        get { bool(Keys.isBetaUpdatesEnabled, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.isBetaUpdatesEnabled) }
    }

    /// Beta 通道，默认 `nightly`。键名拼写错误是 base 原样，不得“修正”。
    public var betaUdpatesTrack: String {
        get { string(Keys.betaUdpatesTrack, in: standard, default: "nightly") }
        set { standard.set(newValue, forKey: Keys.betaUdpatesTrack) }
    }

    public var isDebugModeEnabled: Bool {
        get { bool(Keys.isDebugModeEnabled, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.isDebugModeEnabled) }
    }

    /// 最低日志级别（P8-023）：低于此级别的日志不记录，
    /// 方便排查时调低（debug 看全量）或调高（只留问题）。
    /// 默认 `.info`——与现行行为一致（debug 本就不进
    /// OSLogStore 的持久化读取范围，默认开 debug 只会刷屏
    /// 并挤掉有用条目）；排查时由用户在日志页临时调低。
    /// 设置 UI 只提供 debug / info / warning / error 四档；
    /// 存量 / 备份里出现 notice / fault 等合法 rawValue 时
    /// 原样保留读取，不静默改写，非法值回落 `.info`。
    /// 记录侧消费：UnifiedLogger 需提供可注入的同名
    /// `logMinimumLevel`（工人 E1 在 Logging 层补），启动与
    /// 设置变更时由调用方把本值注入；本层只做持久化。
    public var logMinimumLevel: LogLevel {
        get {
            LogLevel(
                rawValue: string(
                    Keys.logMinimumLevel, in: standard,
                    default: LogLevel.info.rawValue
                )
            ) ?? .info
        }
        set { standard.set(newValue.rawValue, forKey: Keys.logMinimumLevel) }
    }

    // MARK: - 自动刷新（App Group suite）

    public var lcAutoRefreshEnabled: Bool {
        get { bool(Keys.lcAutoRefreshEnabled, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshEnabled) }
    }

    /// 上次自动刷新成功时间。D-12 全新安装时为空，首次打开按全新安装语义
    /// 处理（无上次成功记录），不依赖任何旧数据保留。
    public var lcAutoRefreshLastSuccess: Date? {
        get { appGroup.object(forKey: Keys.lcAutoRefreshLastSuccess) as? Date }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshLastSuccess) }
    }

    public var lcAutoRefreshLastAttempt: Date? {
        get { appGroup.object(forKey: Keys.lcAutoRefreshLastAttempt) as? Date }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshLastAttempt) }
    }

    /// 应用剩余天数阈值，默认 3 天（范围 1–6，生效值夹取见
    /// `AutoRenewService.remainingThresholdDays`）。唯一触发
    /// 条件：打开 App 时任一应用剩余严格小于本值才续签
    /// （srv 2026-12-10 简化，已取消续签间隔）。
    public var lcAutoRefreshRemainingThresholdDays: Int {
        get { integer(Keys.lcAutoRefreshRemainingThresholdDays, in: appGroup, default: 3) }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshRemainingThresholdDays) }
    }

    /// 已成功续签的轮次最早到期日；nil = 尚未成功过。
    public var lcAutoRefreshHandledExpiration: Date? {
        get { appGroup.object(forKey: Keys.lcAutoRefreshHandledExpiration) as? Date }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshHandledExpiration) }
    }

    /// 蜂窝确认已取消的轮次最早到期日；nil = 本轮未取消过。
    public var lcAutoRefreshPromptDismissedForExpiration: Date? {
        get { appGroup.object(forKey: Keys.lcAutoRefreshPromptDismissedForExpiration) as? Date }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshPromptDismissedForExpiration) }
    }

    // MARK: - JIT / 保活 / 多任务（App Group suite）

    /// JIT 方式（Int，见 base `LCJITEnablerType`）；默认 `.SideJITServer`（0）。
    /// 已取消的 `.sideStore`（4，新架构无内置 SideStore 应用可跳转，D-10 衍生）：
    /// 读到时一次性迁移为默认值并写回；设置页不再提供该选项。
    public var lcJITEnablerType: Int {
        get {
            let stored = integer(Keys.lcJITEnablerType, in: appGroup, default: 0)
            guard stored == 4 else { return stored }
            appGroup.set(0, forKey: Keys.lcJITEnablerType)
            return 0
        }
        set { appGroup.set(newValue, forKey: Keys.lcJITEnablerType) }
    }

    public var lcSideJITServerAddress: String {
        get { string(Keys.lcSideJITServerAddress, in: appGroup, default: "") }
        set { appGroup.set(newValue, forKey: Keys.lcSideJITServerAddress) }
    }

    /// 设备 UDID（App Group suite；配对时写入，SideJITServer 请求路径用）。
    public var lcDeviceUDID: String {
        get { string(Keys.lcDeviceUDID, in: appGroup, default: "") }
        set { appGroup.set(newValue, forKey: Keys.lcDeviceUDID) }
    }

    /// 启动时忽略 JIT 检查（标准 suite）；默认关。
    public var lcIgnoreJITOnLaunch: Bool {
        get { bool(Keys.lcIgnoreJITOnLaunch, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcIgnoreJITOnLaunch) }
    }

    /// 保活开关，base 默认开（S8）；新架构是否沿用默认开，由用户定。
    public var lcKeepAliveEnabled: Bool {
        get { bool(Keys.lcKeepAliveEnabled, in: appGroup, default: true) }
        set { appGroup.set(newValue, forKey: Keys.lcKeepAliveEnabled) }
    }

    public var lcKeepAliveWatchdogEnabled: Bool {
        // base 的 watchdogEnabled 是“键缺省 = 开”；Phase 1 的 false 默认值是错的，Wave 6 改回 true。
        get { bool(Keys.lcKeepAliveWatchdogEnabled, in: appGroup, default: true) }
        set { appGroup.set(newValue, forKey: Keys.lcKeepAliveWatchdogEnabled) }
    }

    /// 保活日志开关，默认开。
    public var lcKeepAliveLogEnabled: Bool {
        get { bool(Keys.lcKeepAliveLogEnabled, in: appGroup, default: true) }
        set { appGroup.set(newValue, forKey: Keys.lcKeepAliveLogEnabled) }
    }

    /// 保活上限分钟数，0 = 无上限。
    public var lcKeepAliveLimitMinutes: Int {
        get { integer(Keys.lcKeepAliveLimitMinutes, in: appGroup, default: 0) }
        set { appGroup.set(newValue, forKey: Keys.lcKeepAliveLimitMinutes) }
    }

    /// 多任务模式（`LCMultitaskMode`）；未设置时为 nil，由调用方用代码默认值。
    public var lcMultitaskMode: Int? {
        get { optionalInteger(Keys.lcMultitaskMode, in: appGroup) }
        set { setOptionalInteger(newValue, forKey: Keys.lcMultitaskMode, in: appGroup) }
    }

    /// 全局“在多任务舞台启动”开关（标准 suite）；默认关。
    public var lcLaunchInMultitaskMode: Bool {
        get { bool(Keys.lcLaunchInMultitaskMode, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcLaunchInMultitaskMode) }
    }

    // MARK: - 证书元数据（App Group suite，非敏感部分）

    public var lcCertificateTeamId: String? {
        get { appGroup.string(forKey: Keys.lcCertificateTeamId) }
        set { appGroup.set(newValue, forKey: Keys.lcCertificateTeamId) }
    }

    public var lcCertificateUpdateDate: Date? {
        get { appGroup.object(forKey: Keys.lcCertificateUpdateDate) as? Date }
        set { appGroup.set(newValue, forKey: Keys.lcCertificateUpdateDate) }
    }

    // MARK: - 首页偏好（标准 suite）

    /// 首页应用布局（"list" / "grid"）；默认列表。
    public var homeAppLayout: String {
        get { string(Keys.homeAppLayout, in: standard, default: "list") }
        set { standard.set(newValue, forKey: Keys.homeAppLayout) }
    }

    /// 首页客人应用图标尺寸档位（"small" / "medium" /
    /// "large"）；默认中档，未知值由消费方回退中档。
    public var homeIconSize: String {
        get { string(Keys.homeIconSize, in: standard, default: "medium") }
        set { standard.set(newValue, forKey: Keys.homeIconSize) }
    }

    /// 首页图标网格列数（3–7）；默认 5 列。列数与图标
    /// 尺寸档位解耦（P8-063）：图标网格列数由本键决定，
    /// 档位只管图标 / 字号 / 间距；越界旧值由消费方
    /// 回退默认 5 列。
    public var homeIconGridColumns: Int {
        get { integer(Keys.homeIconGridColumns, in: standard, default: 5) }
        set { standard.set(newValue, forKey: Keys.homeIconGridColumns) }
    }

    /// 图标网格图标缩放（相对格宽的比例）；默认 1.0（现
    /// 尺寸）。滑块 0.7–1.0，越界旧值由消费方回退默认 1.0。
    public var homeIconGridScale: Double {
        get { double(Keys.homeIconGridScale, in: standard, default: 1.0) }
        set { standard.set(newValue, forKey: Keys.homeIconGridScale) }
    }

    /// 首页按名称升序排序；默认升序。
    public var homeSortAscending: Bool {
        get { bool(Keys.homeSortAscending, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.homeSortAscending) }
    }

    /// 首页排序模式原始值；未设置（旧版本升级）为 nil，
    /// 由调用方按 homeSortAscending 推导升 / 降序。
    /// 选手动模式不改 homeSortAscending，升 / 降序选择
    /// 同步回写旧键，两键口径始终一致。
    public var homeSortMode: String? {
        get { standard.string(forKey: Keys.homeSortMode) }
        set { standard.set(newValue, forKey: Keys.homeSortMode) }
    }

    /// 首页手动排序顺序（客人 Bundle ID 数组，重启保留）。
    /// 普通 / 隐藏两区共用一条序：区内显示序即其在数组
    /// 中的相对序；新装客人追加末尾，卸载移除残留
    /// （对账 / 清理口径见 HomeManualOrder）。未设置为空。
    public var homeManualOrder: [String] {
        get { standard.stringArray(forKey: Keys.homeManualOrder) ?? [] }
        set { standard.set(newValue, forKey: Keys.homeManualOrder) }
    }

    /// 首页「三击显示隐藏应用」提示行是否已被关闭；默认未关闭。
    public var homeHiddenAppsHintDismissed: Bool {
        get { bool(Keys.homeHiddenAppsHintDismissed, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.homeHiddenAppsHintDismissed) }
    }

    /// 首页证书到期横幅是否显示（P8-007）；默认开。关时首页不
    /// 渲染证书到期 / 已过期横幅（到期通知不受影响）。
    public var showCertificateExpiryBanner: Bool {
        get { bool(Keys.showCertificateExpiryBanner, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.showCertificateExpiryBanner) }
    }

    /// 软件源更新上次检查尝试时间（自动检查 / 手动刷新全部
    /// 源都写入，成败都算一次尝试）；从未检查为 nil。
    /// 回前台自动再查的 12 小时节流据此判定。
    public var sourceUpdateLastCheckAt: Date? {
        get { standard.object(forKey: Keys.sourceUpdateLastCheckAt) as? Date }
        set { standard.set(newValue, forKey: Keys.sourceUpdateLastCheckAt) }
    }

    // MARK: - 其他（App Group suite）

    /// 缓存的 App Group ID；换 App Group 时必须清除重探，不可照搬。

    // MARK: - 设置真开关（Phase 7 Wave 4a）

    /// 诊断分类是否已解锁（三指上滑三次切换）；默认未解锁，
    /// 设置总览默认隐藏诊断行。
    public var diagnosticsUnlocked: Bool {
        get { bool(Keys.diagnosticsUnlocked, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.diagnosticsUnlocked) }
    }

    /// 刷新 / 安装期间禁用空闲超时；默认开（与原型脚注一致）。
    /// 消费点：刷新与安装管线运行期间置
    /// `UIApplication.isIdleTimerDisabled`（见 IdleTimeoutGuard）。
    public var disableIdleTimeoutDuringRefresh: Bool {
        get { bool(Keys.disableIdleTimeoutDuringRefresh, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.disableIdleTimeoutDuringRefresh) }
    }

    /// 向 LiveStore 自身加载模块；默认关，下次启动生效
    /// （LCBootstrap 启动期读标准 suite 同键）。
    public var lcLoadTweaksToSelf: Bool {
        get { bool(Keys.lcLoadTweaksToSelf, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcLoadTweaksToSelf) }
    }

    /// 退出时保留所选应用；默认关。消费点：GuestLaunchEntry
    /// 写入选择时保留 / 清除 `selected` 交接键（见该类型）。
    public var lcKeepSelectedWhenQuit: Bool {
        get { bool(Keys.lcKeepSelectedWhenQuit, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcKeepSelectedWhenQuit) }
    }

    /// 等待调试器；默认关，下次启动客人时生效
    /// （LCBootstrap 读标准 suite 同键）。
    public var lcWaitForDebugger: Bool {
        get { bool(Keys.lcWaitForDebugger, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcWaitForDebugger) }
    }

    /// 允许 LiveProcess 访问私有数据；默认关
    /// （AppSceneViewController 读标准 suite 同键）。
    public var lcSharePrivateDataWithLiveProcess: Bool {
        get { bool(Keys.lcSharePrivateDataWithLiveProcess, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcSharePrivateDataWithLiveProcess) }
    }

    /// 禁用 LiveProcess 看门狗终止；默认关。消费点：
    /// CZFHostKeepAlive 看门狗判定读本键（与保活看门狗开关叠加：
    /// 任一要求禁用即不终止）。
    public var bkNoWatchdogs: Bool {
        get { bool(Keys.bkNoWatchdogs, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.bkNoWatchdogs) }
    }

    /// 静默切换应用；默认关（TweakLoader 读标准 suite 同键）。
    public var lcSwitchAppWithoutAsking: Bool {
        get { bool(Keys.lcSwitchAppWithoutAsking, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcSwitchAppWithoutAsking) }
    }

    /// 总是在当前应用打开链接；默认关（TweakLoader 同键）。
    public var lcOpenWebPageWithoutAsking: Bool {
        get { bool(Keys.lcOpenWebPageWithoutAsking, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcOpenWebPageWithoutAsking) }
    }

    /// 桌面图标增加边框；默认关（LCAppInfo 读标准 suite 同键，
    /// 下次生成快捷图标时生效）。
    public var lcFrameShortcutIcons: Bool {
        get { bool(Keys.lcFrameShortcutIcons, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcFrameShortcutIcons) }
    }

    /// 启动时最大化；默认关（DecoratedAppSceneViewController 同键）。
    public var lcLaunchMultitaskMaximized: Bool {
        get { bool(Keys.lcLaunchMultitaskMaximized, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcLaunchMultitaskMaximized) }
    }

    /// 隐藏窗口栏；默认关（DecoratedAppSceneViewController 同键）。
    public var lcHideWindowBar: Bool {
        get { bool(Keys.lcHideWindowBar, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.lcHideWindowBar) }
    }

    /// 不签名新应用；默认关。消费点：容器应用启动签名门
    /// （RuntimeServiceImpl）与客人刷新（RefreshServiceImpl）——
    /// 开时跳过签名（与单应用 dontSign 同语义，任一为真即不签）。
    public var lcDontSignApp: Bool {
        get { bool(Keys.lcDontSignApp, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcDontSignApp) }
    }

    /// 应用列表动态颜色；默认开（base 默认）。消费点：首页
    /// 应用卡占位图标渐变（关时用统一强调色）。
    public var dynamicColors: Bool {
        get { bool(Keys.dynamicColors, in: appGroup, default: true) }
        set { appGroup.set(newValue, forKey: Keys.dynamicColors) }
    }

    /// 深色模式应用图标；默认关（dock / 扇形读 App Group 同键）。
    public var darkModeIcon: Bool {
        get { bool(Keys.darkModeIcon, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.darkModeIcon) }
    }

    /// 底部窗口栏；默认关（DecoratedAppSceneViewController 同键）。
    public var lcMultitaskBottomWindowBar: Bool {
        get { bool(Keys.lcMultitaskBottomWindowBar, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcMultitaskBottomWindowBar) }
    }

    /// 自动结束画中画；默认关（PiPManager 读 App Group 同键）。
    public var lcAutoEndPiP: Bool {
        get { bool(Keys.lcAutoEndPiP, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcAutoEndPiP) }
    }

    /// 跳过已终止界面；默认关（DockSupport 等读 App Group 同键）。
    public var lcSkipTerminatedScreen: Bool {
        get { bool(Keys.lcSkipTerminatedScreen, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcSkipTerminatedScreen) }
    }

    /// 重新启动已终止应用；默认关（DockSupport 同键）。
    public var lcRestartTerminatedApp: Bool {
        get { bool(Keys.lcRestartTerminatedApp, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcRestartTerminatedApp) }
    }

    /// 仅舞台一个应用；默认关（MultitaskDockView 同键）。
    public var lcMaxOneAppOnStage: Bool {
        get { bool(Keys.lcMaxOneAppOnStage, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcMaxOneAppOnStage) }
    }

    /// 重定向 URL 到宿主；默认关（TweakLoader 读 App Group 同键）。
    public var lcRedirectURLToHost: Bool {
        get { bool(Keys.lcRedirectURLToHost, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcRedirectURLToHost) }
    }

    /// Dock 宽度（pt）；默认 90（MultitaskDockView 缺省同值）。
    public var lcDockWidth: Double {
        get {
            let stored = appGroup.object(forKey: Keys.lcDockWidth) as? Double
            return stored.flatMap { $0 > 0 ? $0 : nil } ?? 90
        }
        set { appGroup.set(newValue, forKey: Keys.lcDockWidth) }
    }

    /// 呼吸灯颜色预设 rawValue；默认 standard
    /// （MultitaskDockView 同键，非法值回落 standard）。
    public var lcBreathingLightColor: String {
        get { string(Keys.lcBreathingLightColor, in: appGroup, default: "standard") }
        set { appGroup.set(newValue, forKey: Keys.lcBreathingLightColor) }
    }

    /// 多实例启动优先级；默认 livestore / 2 / 3
    /// （LCSharedUtils.lcUrlSchemes 读 App Group 同键并过滤非法值）。
    public var lcMultiLaunchPriority: [String] {
        get {
            appGroup.stringArray(forKey: Keys.lcMultiLaunchPriority)
                ?? ["livestore", "livestore2", "livestore3"]
        }
        set { appGroup.set(newValue, forKey: Keys.lcMultiLaunchPriority) }
    }

    /// 默认 32 位模拟器文件夹名；空 = 未选（LCBootstrap 同键）。
    public var lcSelected32BitEmulator: String {
        get { string(Keys.lcSelected32BitEmulator, in: appGroup, default: "") }
        set { appGroup.set(newValue, forKey: Keys.lcSelected32BitEmulator) }
    }

    // MARK: - 私有读写辅助（带默认值的读取必须区分“未设置”与“显式设置”）

    private func bool(_ key: String, in defaults: UserDefaults, default defaultValue: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }

    private func integer(_ key: String, in defaults: UserDefaults, default defaultValue: Int) -> Int {
        defaults.object(forKey: key) as? Int ?? defaultValue
    }

    private func double(_ key: String, in defaults: UserDefaults, default defaultValue: Double) -> Double {
        defaults.object(forKey: key) as? Double ?? defaultValue
    }

    private func string(_ key: String, in defaults: UserDefaults, default defaultValue: String) -> String {
        defaults.string(forKey: key) ?? defaultValue
    }

    private func optionalInteger(_ key: String, in defaults: UserDefaults) -> Int? {
        defaults.object(forKey: key) as? Int
    }

    private func setOptionalInteger(_ value: Int?, forKey key: String, in defaults: UserDefaults) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

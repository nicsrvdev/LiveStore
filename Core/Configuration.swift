import Foundation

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
/// - App Group suite（`group.com.nicsrvdev.livestore`）：LC 侧全部设置键。
///
/// 安全缺口（S2）：`LCCertificateData` / `LCCertificatePassword`（明文证书与
/// 密码）故意不在这里提供访问器——D-12 取消迁移后，旧明文证书不再导入；
/// 证书只存在于宿主专属 Keychain，配置层不得再读写明文副本。
public final class Configuration: @unchecked Sendable {

    public static let appGroupIdentifier = "group.com.nicsrvdev.livestore"

    /// 键名常量：与 base 逐字一致。
    public enum Keys {
        // MARK: - 标准 suite：网络 / 回环（ConnectionConfig）
        public static let tunnelOverridePeerIp = "TunnelOverridePeerIp"
        public static let excludedPeerIPs = "ExcludedPeerIPs"
        public static let remoteServerIp = "RemoteServerIp"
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

        // MARK: - 标准 suite：续签通知 / 后台
        public static let isRenewalNotificationEnabled = "isRenewalNotificationEnabled"
        public static let renewalNotificationMode = "renewalNotificationMode"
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
        // 账号非敏感元数据（Phase 7 Wave 1b 新增；会话本体只在 Keychain）。
        public static let accountDisplayName = "accountDisplayName"
        public static let accountEmail = "accountEmail"
        public static let accountTeamID = "accountTeamID"

        // MARK: - 标准 suite：Beta / 调试
        public static let isBetaUpdatesEnabled = "isBetaUpdatesEnabled"
        /// 注意：键名拼写错误 `Udpates` 是 base 的原样，迁移时必须保留。
        public static let betaUdpatesTrack = "betaUdpatesTrack"
        public static let isDebugModeEnabled = "isDebugModeEnabled"

        // MARK: - App Group suite：自动刷新
        public static let lcAutoRefreshEnabled = "LCAutoRefreshEnabled"
        public static let lcAutoRefreshIntervalDays = "LCAutoRefreshIntervalDays"
        public static let lcAutoRefreshLastSuccess = "LCAutoRefreshLastSuccess"
        public static let lcAutoRefreshLastAttempt = "LCAutoRefreshLastAttempt"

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
        public static let lcInstallURLHistory = "LCInstallURLHistory"

        // MARK: - 标准 suite：安装目标选择（D-11，Phase 7 Wave 3 新增）
        /// 安装时是否询问目标（侧载 / 容器）；默认开。关时一律装进容器。
        public static let promptInstallTarget = "promptInstallTarget"

        // MARK: - 标准 suite：首页偏好（Phase 7 Wave 3 新增）
        public static let homeAppLayout = "homeAppLayout"
        public static let homeSortAscending = "homeSortAscending"
        public static let homeHiddenAppsHintDismissed = "homeHiddenAppsHintDismissed"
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

    /// 蜂窝刷新总开关的存储。srv 2026-12-08 决定后模式判定不再以
    /// 它为门：非 Wi-Fi 应用内刷新一律转跳（关掉它不得恢复直刷）。
    /// Wave 4 绑定设置 UI 前须先定它的语义（例如关=蜂窝不刷新），
    /// 不得绑成无效果的假开关。
    public var isCellularRefreshEnabled: Bool {
        get { bool(Keys.isCellularRefreshEnabled, in: standard, default: false) }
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

    // MARK: - 自动刷新（App Group suite）

    public var lcAutoRefreshEnabled: Bool {
        get { bool(Keys.lcAutoRefreshEnabled, in: appGroup, default: false) }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshEnabled) }
    }

    /// 自动刷新间隔天数，默认 6 天。
    public var lcAutoRefreshIntervalDays: Int {
        get { integer(Keys.lcAutoRefreshIntervalDays, in: appGroup, default: 6) }
        set { appGroup.set(newValue, forKey: Keys.lcAutoRefreshIntervalDays) }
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

    // MARK: - JIT / 保活 / 多任务（App Group suite）

    /// JIT 方式（Int，见 base `LCJITEnablerType`）；默认 `.SideJITServer`（0）。
    public var lcJITEnablerType: Int {
        get { integer(Keys.lcJITEnablerType, in: appGroup, default: 0) }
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

    // MARK: - 安装目标选择（D-11，标准 suite）

    /// 安装时是否询问目标（ID 签名侧载 / 装进容器）；默认开。
    /// 关时文件 / 链接 / 源内 / 深链安装一律直达容器，不弹选择；
    /// 开且活动侧载应用已达 3 个时同样直达容器（见判定助手）。
    public var promptInstallTarget: Bool {
        get { bool(Keys.promptInstallTarget, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.promptInstallTarget) }
    }

    // MARK: - 首页偏好（标准 suite）

    /// 首页应用布局（"list" / "grid"）；默认列表。
    public var homeAppLayout: String {
        get { string(Keys.homeAppLayout, in: standard, default: "list") }
        set { standard.set(newValue, forKey: Keys.homeAppLayout) }
    }

    /// 首页按名称升序排序；默认升序。
    public var homeSortAscending: Bool {
        get { bool(Keys.homeSortAscending, in: standard, default: true) }
        set { standard.set(newValue, forKey: Keys.homeSortAscending) }
    }

    /// 首页「三击显示隐藏应用」提示行是否已被关闭；默认未关闭。
    public var homeHiddenAppsHintDismissed: Bool {
        get { bool(Keys.homeHiddenAppsHintDismissed, in: standard, default: false) }
        set { standard.set(newValue, forKey: Keys.homeHiddenAppsHintDismissed) }
    }

    // MARK: - 其他（App Group suite）

    /// 缓存的 App Group ID；换 App Group 时必须清除重探，不可照搬。

    // MARK: - 私有读写辅助（带默认值的读取必须区分“未设置”与“显式设置”）

    private func bool(_ key: String, in defaults: UserDefaults, default defaultValue: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }

    private func integer(_ key: String, in defaults: UserDefaults, default defaultValue: Int) -> Int {
        defaults.object(forKey: key) as? Int ?? defaultValue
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

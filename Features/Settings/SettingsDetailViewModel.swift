// SettingsDetailViewModel.swift — LiveStore Phase 7 Wave 4a
//
// 设置详情子页的 ViewModel（UI 经本类型访问服务，不直接引用
// Features Store 协议，与 AccountViewModel / LoopbackConfigViewModel
// 同款分层）：配对文件管理、Anisette 服务器、描述文件、开发者
// 门户、备份与恢复、网络发现、存储 / 数据管理、错误日志、
// 存储浏览器、免 JIT 诊断的真实数据与动作都在这里。
// 失败一律进 errorMessage 如实呈现，不填假数据、不假装成功。

import Combine
import CryptoKit
import Foundation
import Network
import OSLog
import SideSign
import UserNotifications

/// Anisette 当前生效模式（与 AccountSessionService.resolveAnisetteMode
/// 同一判定顺序：离线 > 自定义 > 本机 ODA > 默认远程）。
public enum AnisetteEffectiveMode: Equatable, Sendable {
    case offline
    case custom(URL)
    case onDevice
    case defaultRemote

    /// 按 Configuration 判定（纯函数，可单测；与登录侧一致性
    /// 由测试钉死同一组输入的结论）。
    public static func resolve(configuration: Configuration) -> AnisetteEffectiveMode {
        if configuration.isAnisetteOfflineMode {
            return .offline
        }
        if let custom = configuration.customAnisetteURL?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty,
            let url = URL(string: custom), url.scheme != nil, url.host != nil
        {
            return .custom(url)
        }
        if configuration.useOnDeviceAnisette {
            return .onDevice
        }
        return .defaultRemote
    }
}

/// 存储占用行（目录名 + 字节数）。
public struct StorageUsageEntry: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    public var bytes: Int64
    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

/// 客人应用存储行（bundle + 容器占用）。
public struct GuestStorageEntry: Identifiable, Equatable, Sendable {
    public var id: String { bundleID }
    public var bundleID: String
    public var name: String
    public var bundleBytes: Int64
    public var containerBytes: Int64
    public var containerURLs: [URL]
    public init(
        bundleID: String,
        name: String,
        bundleBytes: Int64,
        containerBytes: Int64,
        containerURLs: [URL]
    ) {
        self.bundleID = bundleID
        self.name = name
        self.bundleBytes = bundleBytes
        self.containerBytes = containerBytes
        self.containerURLs = containerURLs
    }
}

/// mDNS 发现的服务行。
public struct MDNSServiceEntry: Identifiable, Equatable, Sendable {
    public var id: String { "\(type)/\(name)/\(domain)" }
    public var name: String
    public var type: String
    public var domain: String
    public init(name: String, type: String, domain: String) {
        self.name = name
        self.type = type
        self.domain = domain
    }
}

/// 存储浏览器条目（只读）。
public struct StorageBrowserEntry: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public var name: String
    public var url: URL
    public var isDirectory: Bool
    public var bytes: Int64
    public init(name: String, url: URL, isDirectory: Bool, bytes: Int64) {
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.bytes = bytes
    }
}

/// 错误日志单条（P8-023）：OSLogStore 条目的结构化形态。
/// `level` 优先解析 UnifiedLogger 写入的 `[分类] [级别] 消息`
/// 前缀——os_log 本身分不清 warning 与 error（两者同为
/// error 类型），只有前缀能还原真实级别；无前缀时回落
/// OSLogEntryLog.level，仍未知为 nil（只在「全部」筛选下出现）。
public struct ErrorLogEntry: Equatable, Sendable {
    public var date: Date
    public var category: String
    public var level: LogLevel?
    /// 去掉 `[分类] [级别] ` 前缀后的消息本体（无前缀时为原文）。
    public var message: String
    public init(date: Date, category: String, level: LogLevel?, message: String) {
        self.date = date
        self.category = category
        self.level = level
        self.message = message
    }

    /// 删除墓碑键（srv 2026-12-10 日志支持删除）：时间 +
    /// 分类 + 级别 + 消息的 SHA-256。只存哈希、不把日志
    /// 原文再抄一份进持久化；同文案之后新产生的条目时间
    /// 不同、键不同，删除后仍会正常出现，不会被误杀。
    public var deletionKey: String {
        let material = "\(date.timeIntervalSinceReferenceDate.bitPattern)"
            + "|\(category)|\(level?.rawValue ?? "-")|\(message)"
        return SHA256.hash(data: Data(material.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// 解析 composedMessage 的级别前缀并剥离（纯函数，可单测）。
    /// 形如 `[signing] [warning] 正文`；分类段与条目 category
    /// 不要求一致（以消息自带为准），级别段必须是合法 rawValue。
    public static func parse(
        date: Date, category: String, composedMessage: String,
        osLogLevel: LogLevel?
    ) -> ErrorLogEntry {
        if composedMessage.hasPrefix("["),
           let firstClose = composedMessage.firstIndex(of: "]") {
            let rest = composedMessage[composedMessage.index(after: firstClose)...]
            if rest.hasPrefix(" ["),
               let secondClose = rest.firstIndex(of: "]") {
                let levelRaw = String(
                    rest[rest.index(rest.startIndex, offsetBy: 2)..<secondClose]
                )
                if let level = LogLevel(rawValue: levelRaw) {
                    var message = String(rest[rest.index(after: secondClose)...])
                    if message.hasPrefix(" ") { message.removeFirst() }
                    return ErrorLogEntry(
                        date: date, category: category,
                        level: level, message: message
                    )
                }
            }
        }
        return ErrorLogEntry(
            date: date, category: category,
            level: osLogLevel, message: composedMessage
        )
    }
}

/// 去重折叠后的日志组（P8-023）：同分类 + 同级别 + 同消息
/// 合并为一行，保留最近一次时间与总次数，重复刷屏不再占满整页。
public struct ErrorLogGroup: Identifiable, Equatable, Sendable {
    public var latestDate: Date
    public var category: String
    public var level: LogLevel?
    public var message: String
    public var count: Int
    public var id: String {
        "\(category)|\(level?.rawValue ?? "-")|\(message)"
    }
    public init(
        latestDate: Date, category: String,
        level: LogLevel?, message: String, count: Int
    ) {
        self.latestDate = latestDate
        self.category = category
        self.level = level
        self.message = message
        self.count = count
    }
}

/// 日志页级别筛选（P8-023）：全部，或只看某一级别（精确匹配）。
/// notice / fault 虽不在最低级别设置四档内，日志里真实存在，
/// 筛选项一并提供，避免这两级只能混在「全部」里找。
public enum ErrorLogLevelFilter: String, CaseIterable, Equatable, Sendable {
    case all
    case debug
    case info
    case notice
    case warning
    case error
    case fault

    /// 本筛选项对应的级别（`.all` 为 nil，表示不过滤）。
    public var level: LogLevel? {
        LogLevel(rawValue: rawValue)
    }

    public func matches(_ entryLevel: LogLevel?) -> Bool {
        guard let level else { return true }
        return entryLevel == level
    }
}

/// 日志导出范围（srv 2026-12-10 整份导出）：整份 = 已读取
/// 的全部原始条目，不去重、不筛选；筛选后 = 页面所见的
/// 当前级别筛选 + 去重折叠内容。默认整份。
public enum ErrorLogExportScope: String, Equatable, Sendable {
    case full
    case filtered
}

/// 日志删除状态（srv 2026-12-10：日志页支持删除）。
///
/// 日志数据源是系统统一日志（OSLogStore），App 无权抹除
/// 系统日志本身；删除因此以持久化墓碑实现：单条（组）删除
/// 记条目墓碑键，清除全部记水位线时刻。加载与导出统一经
/// `visible(from:)` 过滤，删除刷新 / 重进页面后仍生效，
/// 导出不含已删；水位线之后新产生的日志正常出现。
/// 状态 JSON 存 UserDefaults（见 ViewModel 的
/// `errorLogDeletionStateKey`），只含哈希键与时刻。
public struct ErrorLogDeletionState: Codable, Equatable, Sendable {
    /// 清除全部水位线：不晚于此时刻的条目视为已删除。
    public var clearedThrough: Date?
    /// 单条删除墓碑键集合（`ErrorLogEntry.deletionKey`）。
    public var deletedKeys: Set<String>

    public init(
        clearedThrough: Date? = nil, deletedKeys: Set<String> = []
    ) {
        self.clearedThrough = clearedThrough
        self.deletedKeys = deletedKeys
    }

    public func isDeleted(_ entry: ErrorLogEntry) -> Bool {
        if let clearedThrough, entry.date <= clearedThrough {
            return true
        }
        return deletedKeys.contains(entry.deletionKey)
    }

    /// 过滤出未删除条目（加载 / 导出共用口径，纯函数）。
    public func visible(
        from entries: [ErrorLogEntry]
    ) -> [ErrorLogEntry] {
        entries.filter { !isDeleted($0) }
    }

    /// 删除给定条目（左划删一组时传入该组全部条目）；
    /// 返回本次新删条数（已删 / 水位线内的不重复计数）。
    @discardableResult
    public mutating func delete(
        entries: [ErrorLogEntry]
    ) -> Int {
        var newlyDeleted = 0
        for entry in entries where !isDeleted(entry) {
            deletedKeys.insert(entry.deletionKey)
            newlyDeleted += 1
        }
        return newlyDeleted
    }

    /// 清除全部：水位线推进到 `date`（只进不退，避免时钟
    /// 回拨把已清日志放回来）；水位线内的墓碑键随之冗余，
    /// 但键本身不带时间、无法在此判别，靠加载时 `prune`
    /// 回收。此后新产生的条目（晚于水位线）不受影响。
    public mutating func clearAll(through date: Date) {
        if let clearedThrough, clearedThrough >= date { return }
        clearedThrough = date
    }

    /// 回收无用墓碑键：只保留仍对应本次已读取条目的键。
    /// 不在读取窗口（24 h / 2000 条 / 本进程）内的条目
    /// 之后也不会再被读到，删其键不会让它复活；防键集合
    /// 无界增长。返回是否发生了回收（需回写持久化）。
    @discardableResult
    public mutating func prune(
        keepingKeysFor entries: [ErrorLogEntry]
    ) -> Bool {
        let liveKeys = Set(entries.map(\.deletionKey))
        let before = deletedKeys.count
        deletedKeys.formIntersection(liveKeys)
        return deletedKeys.count != before
    }
}

/// 备份文件格式（配置 + 配对文件；证书不进备份——.p12 带密码
/// 单独导出，见备份页说明）。
public struct SettingsBackup: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var values: [String: BackupValue]
    public var pairingFileContent: String?

    public init(
        version: Int = 1,
        exportedAt: Date = Date(),
        values: [String: BackupValue] = [:],
        pairingFileContent: String? = nil
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.values = values
        self.pairingFileContent = pairingFileContent
    }
}

/// 备份里的配置值（只备份非敏感设置键）。
public enum BackupValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case string(String)
    case int(Int)
    case double(Double)
    case stringArray([String])

    private enum CodingKeys: String, CodingKey { case type, value }
    private enum Kind: String, Codable { case bool, string, int, double, stringArray }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .bool: self = .bool(try container.decode(Bool.self, forKey: .value))
        case .string: self = .string(try container.decode(String.self, forKey: .value))
        case .int: self = .int(try container.decode(Int.self, forKey: .value))
        case .double: self = .double(try container.decode(Double.self, forKey: .value))
        case .stringArray: self = .stringArray(try container.decode([String].self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value):
            try container.encode(Kind.bool, forKey: .type)
            try container.encode(value, forKey: .value)
        case .string(let value):
            try container.encode(Kind.string, forKey: .type)
            try container.encode(value, forKey: .value)
        case .int(let value):
            try container.encode(Kind.int, forKey: .type)
            try container.encode(value, forKey: .value)
        case .double(let value):
            try container.encode(Kind.double, forKey: .type)
            try container.encode(value, forKey: .value)
        case .stringArray(let value):
            try container.encode(Kind.stringArray, forKey: .type)
            try container.encode(value, forKey: .value)
        }
    }
}

/// Anisette 服务器延迟（打开服务器页时测一次，见
/// `measureAnisetteLatencies`）：测量中 / 毫秒 / 超时 / 不可达。
public enum AnisetteServerLatency: Equatable, Sendable {
    case measuring
    case milliseconds(Int)
    case timeout
    case unreachable
}

/// 设置动作标识（P8-013）：每个保存 / 确认动作一个 ID，
/// 视图按 ID 把进行中 spinner 与完成 / 失败状态显示在
/// 动作所在卡片旁，而不是只在页底脚注。
public enum SettingsActionID: String, Equatable, Sendable {
    case pairingImport
    case pairingDelete
    case anisetteSaveCustom
    case anisetteRestoreDefault
    case anisetteLoadServers
    case anisetteSelectServer
    case anisetteFetch
    case anisetteSaveOverrides
    case anisetteResetOverrides
    case anisetteResetAdi
    case profilesRefresh
    case profileDelete
    case portalLoad
    case backupExport
    case backupImport
    case backupExportCert
    case mdnsSearch
    case clearCache
    case guestDataDelete
    case errorLogRefresh
    case errorLogExport
    case errorLogDelete
    case logMinimumLevel
    case clearNotifications
}

/// 最近一次设置动作的完成 / 失败反馈（就近显示用）。
public struct SettingsActionFeedback: Equatable, Sendable {
    public var id: SettingsActionID
    public var message: String
    public var isError: Bool
    public init(id: SettingsActionID, message: String, isError: Bool = false) {
        self.id = id
        self.message = message
        self.isError = isError
    }
}

@MainActor
public final class SettingsDetailViewModel: ObservableObject {

    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isBusy = false
    /// 正在执行的动作（行内 spinner 用，P8-013）。
    @Published public private(set) var busyActionID: SettingsActionID?
    /// 最近一次动作的完成 / 失败反馈（卡片旁就近显示，P8-013）。
    @Published public private(set) var actionFeedback: SettingsActionFeedback?

    // 配对文件
    @Published public private(set) var hasPairingFile: Bool
    /// 配对文件是否已应用到 core（P8-011；回环页不再显示配对项后，
    /// 已应用/未应用状态在高级 → 配对文件管理页显示）。
    @Published public private(set) var isPairingFileApplied: Bool

    // Anisette
    @Published public private(set) var anisetteServers: [AnisetteServerItem] = []
    /// 各服务器延迟（键为 address）；打开服务器页时测一次，
    /// 不轮询。静默刷新后新出现的服务器无条目（显示占位），
    /// 不在本页生命周期内补测。
    @Published public private(set) var anisetteLatencies:
        [String: AnisetteServerLatency] = [:]
    @Published public var customAnisetteURLText: String
    /// Remote Server Sync 最近一次 Fetch 到的服务器配置（未保存为覆盖）。
    @Published public private(set) var fetchedAnisetteHeaders: [String: String] = [:]
    /// 最近一次 Anisette 配置动作的结果提示（成功文案，错误走 errorMessage）。
    @Published public private(set) var anisetteStatusMessage: String?

    // 描述文件 / 门户 / 已装应用
    @Published public private(set) var profiles: [ProvisioningProfileInfo] = []
    @Published public private(set) var profilesLoaded = false
    @Published public private(set) var portalOverview: PortalOverview?
    @Published public private(set) var installedApps: [InstalledAppRecord] = []

    // 存储
    @Published public private(set) var storageUsage: [StorageUsageEntry] = []
    @Published public private(set) var guestStorage: [GuestStorageEntry] = []
    @Published public private(set) var lastCacheClearedBytes: Int64?

    // mDNS
    @Published public private(set) var mdnsServices: [MDNSServiceEntry] = []
    @Published public private(set) var mdnsSearched = false

    // 错误日志
    @Published public private(set) var errorLogText: String = ""
    @Published public private(set) var errorLogLoaded = false
    /// 结构化原始条目（最新在前，未筛选未去重）。
    @Published public private(set) var errorLogEntries: [ErrorLogEntry] = []
    /// 日志页级别筛选（P8-023，精确匹配；默认全部）。
    @Published public var errorLogLevelFilter: ErrorLogLevelFilter = .all
    /// 当前最低日志级别（P8-023，与 Configuration 同步）。
    @Published public private(set) var logMinimumLevel: LogLevel

    public let configuration: Configuration
    private let pairingFileStore: PairingFileStore
    private let loopbackProvider: MinimuxerLoopbackProvider
    private let database: DatabaseStack?
    private let accountSessionService: AccountSessionService?
    private let certificateService: (any CertificateService)?
    private let paths: RuntimePaths
    private let anisetteServerListDefaults: UserDefaults
    /// 日志删除状态的持久化来源（可注入供测试隔离）。
    private let errorLogDefaults: UserDefaults
    /// 当前日志删除状态（墓碑键 + 清除水位线，落盘见
    /// `persistErrorLogDeletionState`）。
    private var errorLogDeletionState: ErrorLogDeletionState
    private var isSilentlyRefreshingAnisetteServers = false
    private let logger = UnifiedLogger.shared

    /// Anisette 服务器列表源（与登录侧 remoteODA 同源）。
    public static let anisetteServerListURL = URL(
        string: "https://servers.sidestore.io/servers.json"
    )!

    /// 服务器列表缓存键（UserDefaults，JSON 信封含拉取时间）。
    public static let anisetteServerListCacheKey =
        "anisetteServerListCache.v1"

    private struct CachedAnisetteServerList: Codable {
        var servers: [AnisetteServerItem]
        var fetchedAt: Date
    }

    /// 读缓存列表（无缓存 / 损坏返回空，不抛错阻塞显示）。
    public static func cachedAnisetteServers(
        defaults: UserDefaults = .standard
    ) -> [AnisetteServerItem] {
        guard let data = defaults.data(
            forKey: anisetteServerListCacheKey
        ), let cached = try? JSONDecoder().decode(
            CachedAnisetteServerList.self, from: data
        ) else { return [] }
        return cached.servers.filter {
            !$0.isHidden && !$0.address.isEmpty
        }
    }

    private func cacheAnisetteServers(_ servers: [AnisetteServerItem]) {
        let cached = CachedAnisetteServerList(
            servers: servers, fetchedAt: Date()
        )
        if let data = try? JSONEncoder().encode(cached) {
            anisetteServerListDefaults.set(
                data, forKey: Self.anisetteServerListCacheKey
            )
        }
    }

    public init(
        configuration: Configuration,
        pairingFileStore: PairingFileStore,
        loopbackProvider: MinimuxerLoopbackProvider,
        database: DatabaseStack? = nil,
        accountSessionService: AccountSessionService? = nil,
        certificateService: (any CertificateService)? = nil,
        paths: RuntimePaths = .standard,
        anisetteServerListDefaults: UserDefaults = .standard,
        errorLogDefaults: UserDefaults = .standard
    ) {
        self.configuration = configuration
        self.pairingFileStore = pairingFileStore
        self.loopbackProvider = loopbackProvider
        self.database = database
        self.accountSessionService = accountSessionService
        self.certificateService = certificateService
        self.paths = paths
        self.anisetteServerListDefaults = anisetteServerListDefaults
        self.errorLogDefaults = errorLogDefaults
        self.errorLogDeletionState = Self.loadErrorLogDeletionState(
            defaults: errorLogDefaults
        )
        // 打开页面直接显示缓存列表，不等网络、不需手动加载；
        // 无缓存时为空，由 prepareAnisetteServers 首次自动拉取。
        self.anisetteServers = Self.cachedAnisetteServers(
            defaults: anisetteServerListDefaults
        )
        self.hasPairingFile = pairingFileStore.hasPairingFile
        self.isPairingFileApplied = loopbackProvider.isPairingFileLoaded
        self.customAnisetteURLText = configuration.customAnisetteURL ?? ""
        self.logMinimumLevel = configuration.logMinimumLevel
    }

    public func clearError() { errorMessage = nil }

    /// 视图层失败（如文件选择器本身出错）的就近反馈入口（P8-013）。
    public func reportActionFailure(_ id: SettingsActionID, message: String) {
        report(id, message, isError: true)
    }

    /// 同步动作（保存自定义地址等）的完成 / 失败反馈（P8-013）：
    /// 立即写入 actionFeedback，视图在该卡片旁显示，不等页底。
    private func report(
        _ id: SettingsActionID, _ message: String, isError: Bool = false
    ) {
        // 设置动作错误统一出口：就近呈现的同时记 error 日志
        // （P8-023；此前设置页失败只进界面不进日志页）。
        if isError {
            logger.error(
                presentedMessage: message,
                context: "设置操作失败（\(id.rawValue)）",
                category: .ui
            )
        }
        actionFeedback = SettingsActionFeedback(
            id: id, message: message, isError: isError
        )
        if !isError { errorMessage = nil }
        // Anisette 旧状态字段保持同步（既有读取方不回潮）。
        switch id {
        case .anisetteFetch, .anisetteSaveOverrides,
             .anisetteResetOverrides, .anisetteResetAdi:
            if !isError { anisetteStatusMessage = message }
        default:
            break
        }
    }

    /// 异步动作统一入口（P8-013）：带 action 时记录进行中动作
    /// （行内 spinner），成功写完成反馈、失败写失败反馈到
    /// actionFeedback 就近显示；无 action 时维持旧 errorMessage。
    /// successMessage 在 work 完成后求值（可读刚写入的结果）。
    private func run(
        action: SettingsActionID? = nil,
        successMessage: (() -> String?)? = nil,
        _ work: () async throws -> Void
    ) async {
        guard !isBusy else { return }
        isBusy = true
        busyActionID = action
        if action != nil { actionFeedback = nil }
        defer {
            isBusy = false
            busyActionID = nil
        }
        do {
            try await work()
            errorMessage = nil
            if let action, let message = successMessage?() {
                report(action, message)
            }
        } catch {
            if let action {
                report(action, error.localizedDescription, isError: true)
            } else {
                logger.error(error, context: "设置操作失败", category: .ui)
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 配对文件管理

    /// 已存配对文件 URL（导出分享用；无文件 nil）。
    public var pairingFileURL: URL? {
        pairingFileStore.hasPairingFile ? pairingFileStore.fileURL : nil
    }

    public func refreshPairingState() {
        hasPairingFile = pairingFileStore.hasPairingFile
        isPairingFileApplied = loopbackProvider.isPairingFileLoaded
    }

    public func importPairingFile(from url: URL) async {
        await run(action: .pairingImport, successMessage: {
            NSLocalizedString("settings.pairing.import.done", comment: "")
        }) {
            try await loopbackProvider.importPairingFile(from: url)
        }
        refreshPairingState()
    }

    public func deletePairingFile() async {
        await run(action: .pairingDelete, successMessage: {
            NSLocalizedString("settings.pairing.delete.done", comment: "")
        }) {
            try await loopbackProvider.deletePairingFile()
        }
        refreshPairingState()
    }

    // MARK: - Anisette 服务器

    public var anisetteEffectiveMode: AnisetteEffectiveMode {
        AnisetteEffectiveMode.resolve(configuration: configuration)
    }

    /// 拉取服务器列表（vendored AnisetteDataManager.fetchServerList）。
    public func loadAnisetteServers() async {
        await run(action: .anisetteLoadServers, successMessage: {
            NSLocalizedString(
                "settings.anisette.servers.loaded", comment: ""
            ).replacingOccurrences(
                of: "%lld", with: "\(self.anisetteServers.count)"
            )
        }) {
            let data = try await AnisetteDataManager.shared.fetchServerList(
                from: Self.anisetteServerListURL
            )
            anisetteServers = data.servers.filter { !$0.isHidden && !$0.address.isEmpty }
            cacheAnisetteServers(anisetteServers)
        }
    }

    /// 打开 Anisette 服务器页时调用（页面生命周期内一次）：
    /// 有缓存直接显示并后台静默更新（不阻塞显示、失败保留
    /// 缓存且不弹错误）；无缓存自动加载一次并落缓存。
    /// 随后对当前列表测一次延迟。
    public func prepareAnisetteServers() async {
        if anisetteServers.isEmpty {
            await loadAnisetteServers()
        } else {
            Task { await self.refreshAnisetteServersSilently() }
        }
        await measureAnisetteLatencies()
    }

    /// 后台静默更新列表：成功且非空才替换并落缓存；
    /// 失败 / 空结果保留缓存，只记日志不打扰用户。
    private func refreshAnisetteServersSilently() async {
        guard !isSilentlyRefreshingAnisetteServers else { return }
        isSilentlyRefreshingAnisetteServers = true
        defer { isSilentlyRefreshingAnisetteServers = false }
        do {
            let data = try await AnisetteDataManager.shared
                .fetchServerList(from: Self.anisetteServerListURL)
            let servers = data.servers.filter {
                !$0.isHidden && !$0.address.isEmpty
            }
            guard !servers.isEmpty else { return }
            anisetteServers = servers
            cacheAnisetteServers(servers)
        } catch {
            logger.warning(
                "Anisette 服务器列表静默更新失败，保留缓存："
                    + error.localizedDescription,
                category: .network
            )
        }
    }

    /// 对当前列表每台服务器测一次延迟（并发 HEAD，5 秒超时；
    /// 任何 HTTP 响应都算可达）。只由页面首次打开（及首次
    /// 加载失败后手动重试成功）触发，不轮询、不重复测。
    public func measureAnisetteLatencies() async {
        let addresses = Array(Set(anisetteServers.map(\.address)))
        guard !addresses.isEmpty else { return }
        anisetteLatencies = Dictionary(
            addresses.map { ($0, AnisetteServerLatency.measuring) },
            uniquingKeysWith: { first, _ in first }
        )
        await withTaskGroup(
            of: (String, AnisetteServerLatency).self
        ) { group in
            for address in addresses {
                group.addTask {
                    (address, await Self.pingAnisetteServer(address))
                }
            }
            for await (address, latency) in group {
                anisetteLatencies[address] = latency
            }
        }
    }

    private static func pingAnisetteServer(
        _ address: String
    ) async -> AnisetteServerLatency {
        guard let url = URL(string: address),
              url.scheme != nil, url.host != nil
        else { return .unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        do {
            _ = try await session.data(for: request)
            let elapsed = ContinuousClock.now - start
            let milliseconds = Int(
                elapsed.components.seconds * 1000
                    + elapsed.components.attoseconds / 1_000_000_000_000_000
            )
            return .milliseconds(max(0, milliseconds))
        } catch let error as URLError where error.code == .timedOut {
            return .timeout
        } catch {
            return .unreachable
        }
    }

    /// 选一台服务器：写自定义 URL 并关离线（判定顺序下立即生效）。
    public func selectAnisetteServer(_ server: AnisetteServerItem) {
        configuration.customAnisetteURL = server.address
        configuration.isAnisetteOfflineMode = false
        customAnisetteURLText = server.address
        report(.anisetteSelectServer, NSLocalizedString("settings.anisette.server.selected", comment: ""))
        objectWillChange.send()
    }

    /// 保存手填自定义 URL（空 = 清除，回落本机 / 默认远程）。
    public func saveCustomAnisetteURL() {
        let trimmed = customAnisetteURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            configuration.customAnisetteURL = nil
            report(.anisetteSaveCustom, NSLocalizedString("settings.anisette.custom.cleared", comment: ""))
            objectWillChange.send()
            return
        }
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            report(
                .anisetteSaveCustom,
                NSLocalizedString("settings.anisette.invalid.url", comment: ""),
                isError: true
            )
            return
        }
        configuration.customAnisetteURL = trimmed
        configuration.isAnisetteOfflineMode = false
        report(.anisetteSaveCustom, NSLocalizedString("settings.anisette.custom.saved", comment: ""))
        objectWillChange.send()
    }

    // MARK: - Anisette 客户端配置（P8-009）

    /// 当前生效的客户端配置覆盖。
    public var anisetteClientConfiguration: AnisetteClientConfiguration {
        AnisetteClientConfiguration(configuration: configuration)
    }

    /// Remote Server Sync · Fetch：对当前自定义/所选服务器
    /// GET v3/client_info。无服务器地址时明确报错，不静默回落。
    public func fetchAnisetteClientConfiguration() async {
        await run(action: .anisetteFetch, successMessage: {
            NSLocalizedString(
                "settings.anisette.clientconfig.fetched", comment: ""
            )
        }) {
            guard let base = self.configuration.customAnisetteURL?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !base.isEmpty,
                let serverURL = URL(string: base), serverURL.host != nil
            else {
                throw AppError.validation(
                    reason: NSLocalizedString("settings.anisette.clientconfig.no.server", comment: "")
                )
            }
            let url = serverURL
                .appendingPathComponent("v3")
                .appendingPathComponent("client_info")
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw AppError.network(
                    reason: String(
                        format: NSLocalizedString("settings.anisette.clientconfig.fetch.failed", comment: ""),
                        http.statusCode
                    )
                )
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  !json.isEmpty
            else {
                throw AppError.network(
                    reason: NSLocalizedString("settings.anisette.clientconfig.invalid.response", comment: "")
                )
            }
            self.fetchedAnisetteHeaders = json
        }
    }

    /// Remote Server Sync · Save as Overrides：把 Fetch 到的配置
    /// 按别名键映射保存为覆盖（未 Fetch 时明确报错）。
    public func saveFetchedAnisetteOverrides() {
        guard !fetchedAnisetteHeaders.isEmpty else {
            report(
                .anisetteSaveOverrides,
                NSLocalizedString(
                    "settings.anisette.clientconfig.nothing.fetched", comment: ""
                ),
                isError: true
            )
            return
        }
        anisetteClientConfiguration
            .merging(serverHeaders: fetchedAnisetteHeaders)
            .apply(to: configuration)
        report(
            .anisetteSaveOverrides,
            NSLocalizedString("settings.anisette.clientconfig.saved", comment: "")
        )
        objectWillChange.send()
    }

    /// 客户端配置恢复默认（清全部覆盖）。
    public func resetAnisetteClientConfiguration() {
        AnisetteClientConfiguration().apply(to: configuration)
        fetchedAnisetteHeaders = [:]
        report(
            .anisetteResetOverrides,
            NSLocalizedString(
                "settings.anisette.clientconfig.reset.done", comment: ""
            )
        )
        objectWillChange.send()
    }

    /// Reset adi.pb：清 provisioning 数据并登出，保留证书。
    public func resetAdiPb() async {
        guard let accountSessionService else {
            report(
                .anisetteResetAdi,
                NSLocalizedString("settings.portal.not.wired", comment: ""),
                isError: true
            )
            return
        }
        await run(action: .anisetteResetAdi, successMessage: {
            NSLocalizedString("settings.anisette.reset.adi.done", comment: "")
        }) {
            try await accountSessionService.resetAnisetteProvisioning()
        }
    }

    /// 恢复默认：清自定义、关离线、本机 ODA 开（base 默认）。
    public func restoreDefaultAnisette() {
        configuration.customAnisetteURL = nil
        configuration.isAnisetteOfflineMode = false
        configuration.useOnDeviceAnisette = true
        customAnisetteURLText = ""
        report(.anisetteRestoreDefault, NSLocalizedString("settings.anisette.restore.done", comment: ""))
        objectWillChange.send()
    }

    // MARK: - 描述文件管理

    public func loadProfiles() async {
        await run(action: .profilesRefresh, successMessage: {
            NSLocalizedString("settings.profiles.refreshed", comment: "")
        }) {
            profiles = try await loopbackProvider.listProvisioningProfiles()
            profilesLoaded = true
        }
        await loadInstalledApps()
    }

    public func removeProfile(id: String) async {
        await run(action: .profileDelete, successMessage: {
            NSLocalizedString("settings.profiles.deleted", comment: "")
        }) {
            try await loopbackProvider.removeProvisioningProfile(id: id)
            profiles.removeAll { $0.uuid == id }
        }
    }

    public func loadInstalledApps() async {
        guard let database else { return }
        if let apps = try? await database.allInstalledApps() {
            installedApps = apps
        }
    }

    // MARK: - 开发者门户（只读）

    public func loadPortalOverview() async {
        guard let accountSessionService else {
            report(
                .portalLoad,
                NSLocalizedString("settings.portal.not.wired", comment: ""),
                isError: true
            )
            return
        }
        await run(action: .portalLoad, successMessage: {
            NSLocalizedString("settings.portal.loaded", comment: "")
        }) {
            portalOverview = try await accountSessionService.fetchPortalOverview()
        }
    }

    // MARK: - 备份与恢复

    /// 可备份的配置键（非敏感设置；证书 / 会话 / 密码永不进备份）。
    static let backupKeys: [(key: String, read: (Configuration) -> BackupValue, write: (Configuration, BackupValue) -> Void)] = [
        ("isCellularRefreshEnabled", { .bool($0.isCellularRefreshEnabled) }, { c, v in if case .bool(let b) = v { c.isCellularRefreshEnabled = b } }),
        ("turnOffDataShortcutName", { .string($0.turnOffDataShortcutName) }, { c, v in if case .string(let s) = v { c.turnOffDataShortcutName = s } }),
        ("turnOnDataShortcutName", { .string($0.turnOnDataShortcutName) }, { c, v in if case .string(let s) = v { c.turnOnDataShortcutName = s } }),
        ("isRenewalNotificationEnabled", { .bool($0.isRenewalNotificationEnabled) }, { c, v in if case .bool(let b) = v { c.isRenewalNotificationEnabled = b } }),
        ("renewalNotificationMode", { .string($0.renewalNotificationMode) }, { c, v in if case .string(let s) = v { c.renewalNotificationMode = s } }),
        ("isBackgroundRefreshEnabled", { .bool($0.isBackgroundRefreshEnabled) }, { c, v in if case .bool(let b) = v { c.isBackgroundRefreshEnabled = b } }),
        ("isBackgroundServiceEnabled", { .bool($0.isBackgroundServiceEnabled) }, { c, v in if case .bool(let b) = v { c.isBackgroundServiceEnabled = b } }),
        ("backgroundServiceMode", { .string($0.backgroundServiceMode) }, { c, v in if case .string(let s) = v { c.backgroundServiceMode = s } }),
        ("customAnisetteURL", { .string($0.customAnisetteURL ?? "") }, { c, v in if case .string(let s) = v { c.customAnisetteURL = s.isEmpty ? nil : s } }),
        ("useOnDeviceAnisette", { .bool($0.useOnDeviceAnisette) }, { c, v in if case .bool(let b) = v { c.useOnDeviceAnisette = b } }),
        ("isAnisetteOfflineMode", { .bool($0.isAnisetteOfflineMode) }, { c, v in if case .bool(let b) = v { c.isAnisetteOfflineMode = b } }),
        ("anisetteClientInfoOverride", { .string($0.anisetteClientInfoOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteClientInfoOverride = s.isEmpty ? nil : s } }),
        ("anisetteUserAgentOverride", { .string($0.anisetteUserAgentOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteUserAgentOverride = s.isEmpty ? nil : s } }),
        ("anisetteDeviceIDOverride", { .string($0.anisetteDeviceIDOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteDeviceIDOverride = s.isEmpty ? nil : s } }),
        ("anisetteLocalUserIDOverride", { .string($0.anisetteLocalUserIDOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteLocalUserIDOverride = s.isEmpty ? nil : s } }),
        ("anisetteLocaleOverride", { .string($0.anisetteLocaleOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteLocaleOverride = s.isEmpty ? nil : s } }),
        ("anisetteTimeZoneOverride", { .string($0.anisetteTimeZoneOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteTimeZoneOverride = s.isEmpty ? nil : s } }),
        ("anisetteXcodeVersionOverride", { .string($0.anisetteXcodeVersionOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteXcodeVersionOverride = s.isEmpty ? nil : s } }),
        ("anisetteSerialNumberOverride", { .string($0.anisetteSerialNumberOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteSerialNumberOverride = s.isEmpty ? nil : s } }),
        ("anisetteRoutingInfoOverride", { .string($0.anisetteRoutingInfoOverride ?? "") }, { c, v in if case .string(let s) = v { c.anisetteRoutingInfoOverride = s.isEmpty ? nil : s } }),
        ("isBetaUpdatesEnabled", { .bool($0.isBetaUpdatesEnabled) }, { c, v in if case .bool(let b) = v { c.isBetaUpdatesEnabled = b } }),
        ("betaUdpatesTrack", { .string($0.betaUdpatesTrack) }, { c, v in if case .string(let s) = v { c.betaUdpatesTrack = s } }),
        ("remoteServerIp", { .string($0.remoteServerIp) }, { c, v in if case .string(let s) = v { c.remoteServerIp = s } }),
        ("tunnelOverridePeerIp", { .string($0.tunnelOverridePeerIp) }, { c, v in if case .string(let s) = v { c.tunnelOverridePeerIp = s } }),
        ("excludedPeerIPs", { .stringArray($0.excludedPeerIPs) }, { c, v in if case .stringArray(let a) = v { c.excludedPeerIPs = a } }),
        ("promptInstallTarget", { .bool($0.promptInstallTarget) }, { c, v in if case .bool(let b) = v { c.promptInstallTarget = b } }),
        ("showCertificateExpiryBanner", { .bool($0.showCertificateExpiryBanner) }, { c, v in if case .bool(let b) = v { c.showCertificateExpiryBanner = b } }),
        ("disableIdleTimeoutDuringRefresh", { .bool($0.disableIdleTimeoutDuringRefresh) }, { c, v in if case .bool(let b) = v { c.disableIdleTimeoutDuringRefresh = b } }),
        ("lcAutoRefreshEnabled", { .bool($0.lcAutoRefreshEnabled) }, { c, v in if case .bool(let b) = v { c.lcAutoRefreshEnabled = b } }),
        ("lcAutoRefreshRemainingThresholdDays", { .int($0.lcAutoRefreshRemainingThresholdDays) }, { c, v in if case .int(let i) = v { c.lcAutoRefreshRemainingThresholdDays = i } }),
        ("lcJITEnablerType", { .int($0.lcJITEnablerType) }, { c, v in if case .int(let i) = v { c.lcJITEnablerType = i } }),
        ("lcSideJITServerAddress", { .string($0.lcSideJITServerAddress) }, { c, v in if case .string(let s) = v { c.lcSideJITServerAddress = s } }),
        ("lcMultitaskMode", { .int($0.lcMultitaskMode ?? 0) }, { c, v in if case .int(let i) = v { c.lcMultitaskMode = i } }),
        ("lcDockWidth", { .double($0.lcDockWidth) }, { c, v in if case .double(let d) = v { c.lcDockWidth = d } }),
        ("lcBreathingLightColor", { .string($0.lcBreathingLightColor) }, { c, v in if case .string(let s) = v { c.lcBreathingLightColor = s } }),
        ("logMinimumLevel", { .string($0.logMinimumLevel.rawValue) }, { c, v in if case .string(let s) = v, let level = LogLevel(rawValue: s) { c.logMinimumLevel = level } }),
    ]

    /// 组装备份（纯组装，可单测往返）。
    public func makeBackup() -> SettingsBackup {
        var values: [String: BackupValue] = [:]
        for entry in Self.backupKeys {
            values[entry.key] = entry.read(configuration)
        }
        return SettingsBackup(
            values: values,
            pairingFileContent: pairingFileStore.load()
        )
    }

    /// 导出备份到临时文件（分享用）。
    public func exportBackupFile() async -> URL? {
        var result: URL?
        await run(action: .backupExport, successMessage: {
            NSLocalizedString("settings.backup.export.done", comment: "")
        }) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(makeBackup())
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("LiveStore-Backup.json")
            try data.write(to: url, options: .atomic)
            result = url
        }
        return result
    }

    /// 导入备份：只应用已知键（未知键忽略），配对文件经
    /// Provider 校验落盘 + core 生效。
    public func importBackup(from url: URL) async {
        await run(action: .backupImport, successMessage: {
            NSLocalizedString("settings.backup.import.done", comment: "")
        }) {
            let didStart = url.startAccessingSecurityScopedResource()
            defer { if didStart { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let backup = try decoder.decode(SettingsBackup.self, from: data)
            guard backup.version == 1 else {
                throw AppError.validation(reason: LocalizedText.string("settings.backup.error.unsupportedVersion", backup.version))
            }
            for entry in Self.backupKeys {
                if let value = backup.values[entry.key] {
                    entry.write(configuration, value)
                }
            }
            if let pairing = backup.pairingFileContent, !pairing.isEmpty {
                try await loopbackProvider.importPairingFile(content: pairing)
            }
            customAnisetteURLText = configuration.customAnisetteURL ?? ""
            logMinimumLevel = configuration.logMinimumLevel
            refreshPairingState()
            objectWillChange.send()
        }
    }

    /// 导出活动证书 .p12（分享用；无活动证书明确报错）。
    public func exportActiveCertificateFile() async -> URL? {
        guard let certificateService else {
            report(
                .backupExportCert,
                NSLocalizedString("settings.backup.cert.not.wired", comment: ""),
                isError: true
            )
            return nil
        }
        var result: URL?
        await run(action: .backupExportCert, successMessage: {
            NSLocalizedString("settings.backup.export.cert.done", comment: "")
        }) {
            let certificates = try await certificateService.listCertificates()
            guard let active = certificates.first(where: \.isActive) else {
                throw AppError.signing(reason: LocalizedText.string("settings.dev.no.active.cert"))
            }
            result = try await certificateService.exportCertificate(
                certificateID: active.id
            )
        }
        return result
    }

    // MARK: - 网络发现（mDNS）

    /// 浏览与设备配对相关的 Bonjour 服务（Info.plist 已声明）。
    public static let mdnsServiceTypes = [
        "_remotepairing._tcp",
        "_apple-mobdev2._tcp",
        "_companion-link._tcp",
        "_airplay._tcp",
    ]

    public func searchMDNS(timeout: TimeInterval = 5) async {
        await run(action: .mdnsSearch) {
            mdnsServices = await Self.browseMDNS(
                types: Self.mdnsServiceTypes, timeout: timeout
            )
            mdnsSearched = true
            // 与权限中心共用同一本地网络触发记录：此处浏览
            // 已触发系统本地网络授权，权限状态据此更新。
            PermissionRecordStore.shared.recordLocalNetworkTrigger(
                discoveredCount: mdnsServices.count
            )
        }
    }

    /// NWBrowser 并发浏览多个服务类型，超时后汇总去重。
    static func browseMDNS(types: [String], timeout: TimeInterval) async -> [MDNSServiceEntry] {
        let queue = DispatchQueue(label: "com.livestore.app.mdns-browse")
        let collector = MDNSCollector()
        var browsers: [NWBrowser] = []
        for type in types {
            let browser = NWBrowser(
                for: .bonjour(type: type, domain: nil), using: .tcp
            )
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .service(let name, let serviceType, let domain, _) = result.endpoint {
                        collector.add(MDNSServiceEntry(
                            name: name, type: serviceType, domain: domain
                        ))
                    }
                }
            }
            browser.start(queue: queue)
            browsers.append(browser)
        }
        try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
        for browser in browsers { browser.cancel() }
        return collector.entries.sorted {
            ($0.type, $0.name) < ($1.type, $1.name)
        }
    }

    // MARK: - 存储 / 数据管理

    /// 目录递归字节数（不存在为 0）。
    public nonisolated static func directoryBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Int64(size)
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey]
            )
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    public func loadStorageUsage() async {
        let paths = self.paths
        let usage = await Task.detached(priority: .utility) {
            let caches = FileManager.default.urls(
                for: .cachesDirectory, in: .userDomainMask
            ).first
            var entries: [StorageUsageEntry] = [
                StorageUsageEntry(
                    name: "Documents",
                    bytes: Self.directoryBytes(at: paths.docPath)
                ),
                StorageUsageEntry(
                    name: "App Group",
                    bytes: paths.groupRoot.map { Self.directoryBytes(at: $0) } ?? 0
                ),
            ]
            if let caches {
                entries.append(StorageUsageEntry(
                    name: "Caches", bytes: Self.directoryBytes(at: caches)
                ))
            }
            entries.append(StorageUsageEntry(
                name: "Temporary",
                bytes: Self.directoryBytes(at: FileManager.default.temporaryDirectory)
            ))
            let guests = GuestAppRecord.scanAll(paths: paths).map { record in
                GuestStorageEntry(
                    bundleID: record.id,
                    name: record.displayName ?? record.id,
                    bundleBytes: Self.directoryBytes(at: record.bundlePath),
                    containerBytes: record.containers.reduce(Int64(0)) {
                        $0 + Self.directoryBytes(at: $1.containerURL)
                    },
                    containerURLs: record.containers.map(\.containerURL)
                )
            }
            return (entries, guests)
        }.value
        storageUsage = usage.0
        guestStorage = usage.1
    }

    /// 清理缓存：删 Caches 与 Temporary 内容（不碰 Documents /
    /// App Group 业务数据），返回释放字节数。
    @discardableResult
    public func clearCache() async -> Int64 {
        var freed: Int64 = 0
        await run(action: .clearCache, successMessage: {
            guard let bytes = self.lastCacheClearedBytes else { return nil }
            return NSLocalizedString(
                "settings.storage.cleared", comment: ""
            ).replacingOccurrences(
                of: "%@", with: ByteCountFormatter.string(
                    fromByteCount: bytes, countStyle: .file
                )
            )
        }) {
            freed = try await Task.detached(priority: .utility) {
                var total: Int64 = 0
                let fm = FileManager.default
                var roots: [URL] = [fm.temporaryDirectory]
                if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
                    roots.append(caches)
                }
                for root in roots {
                    let children = (try? fm.contentsOfDirectory(
                        at: root, includingPropertiesForKeys: nil
                    )) ?? []
                    for child in children {
                        let bytes = Self.directoryBytes(at: child)
                        if (try? fm.removeItem(at: child)) != nil {
                            total += bytes
                        }
                    }
                }
                return total
            }.value
            lastCacheClearedBytes = freed
        }
        await loadStorageUsage()
        return freed
    }

    /// 删除一个客人应用的容器数据（bundle 本体保留）。
    public func deleteGuestContainerData(_ entry: GuestStorageEntry) async {
        await run(action: .guestDataDelete, successMessage: {
            NSLocalizedString("settings.storage.container.deleted", comment: "")
        }) {
            for url in entry.containerURLs {
                try FileManager.default.removeItem(at: url)
            }
            logger.info("已删除容器数据：\(entry.bundleID)", category: .ui)
        }
        await loadStorageUsage()
    }

    /// 存储浏览器根目录（App Group 优先，缺失回落 Documents）。
    public var storageBrowserRoot: URL {
        paths.groupRoot ?? paths.docPath
    }

    /// 列目录（只读，目录在前、名称排序）。
    public nonisolated static func listDirectory(at url: URL) -> [StorageBrowserEntry] {
        let fm = FileManager.default
        let children = (try? fm.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        )) ?? []
        return children.map { child in
            let values = try? child.resourceValues(
                forKeys: [.isDirectoryKey, .fileSizeKey]
            )
            let isDirectory = values?.isDirectory ?? false
            return StorageBrowserEntry(
                name: child.lastPathComponent,
                url: child,
                isDirectory: isDirectory,
                bytes: isDirectory
                    ? directoryBytes(at: child)
                    : Int64(values?.fileSize ?? 0)
            )
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - 错误日志（OSLogStore 本进程）

    /// 最低日志级别可选四档（P8-023）：debug / info /
    /// warning / error。notice 在 info 与 warning 之间、
    /// fault 在 error 之上，作为「最低」门槛无实际区分度，
    /// 不进设置选项（存量值仍可读，见 Configuration）。
    public static let logMinimumLevelOptions: [LogLevel] = [
        .debug, .info, .warning, .error,
    ]

    /// 设置最低日志级别（P8-023）：持久化到 Configuration
    /// 并就近反馈（P8-013）。
    ///
    /// 记录侧对接（接口需求，工人 E1 在 Logging 层补）：
    /// UnifiedLogger 需提供可注入的 `logMinimumLevel`
    /// （如 `UnifiedLogger.shared.logMinimumLevel = level`，
    /// 线程安全、低于该级别直接丢弃），并在 App 启动时
    /// 以 `configuration.logMinimumLevel` 初始化、本方法与
    /// 备份导入后同步更新。接口落地前本方法只持久化，
    /// 不假装已影响记录——反馈文案据此写「已保存」而非
    /// 「已生效」之外的承诺，协调者合入时在此补一行注入。
    public func setLogMinimumLevel(_ level: LogLevel) {
        configuration.logMinimumLevel = level
        logMinimumLevel = level
        report(
            .logMinimumLevel,
            NSLocalizedString("settings.tech.log.minimum.saved", comment: "")
                .replacingOccurrences(of: "%@", with: level.rawValue)
        )
    }

    /// 当前筛选 + 去重折叠后的日志组（最新在前，P8-023）。
    public var displayedErrorLogGroups: [ErrorLogGroup] {
        Self.groupedErrorLogEntries(
            errorLogEntries, filter: errorLogLevelFilter
        )
    }

    /// 筛选 + 去重（纯函数，可单测）：先按级别精确筛选，
    /// 再把同分类 / 同级别 / 同消息合并计数，保留最近
    /// 时间；结果按最近时间倒序，同刻按消息字典序定序。
    public nonisolated static func groupedErrorLogEntries(
        _ entries: [ErrorLogEntry], filter: ErrorLogLevelFilter
    ) -> [ErrorLogGroup] {
        var groups: [String: ErrorLogGroup] = [:]
        for entry in entries where filter.matches(entry.level) {
            let key = "\(entry.category)|\(entry.level?.rawValue ?? "-")|\(entry.message)"
            if var group = groups[key] {
                group.count += 1
                if entry.date > group.latestDate {
                    group.latestDate = entry.date
                }
                groups[key] = group
            } else {
                groups[key] = ErrorLogGroup(
                    latestDate: entry.date, category: entry.category,
                    level: entry.level, message: entry.message, count: 1
                )
            }
        }
        return groups.values.sorted {
            if $0.latestDate != $1.latestDate {
                return $0.latestDate > $1.latestDate
            }
            return $0.id < $1.id
        }
    }

    /// 日志组渲染为纯文本行（导出用，与页面所见一致）：
    /// `时间 [分类] [级别] 消息 ×N`，单次不带次数后缀。
    public nonisolated static func errorLogText(
        for groups: [ErrorLogGroup]
    ) -> String {
        let formatter = ISO8601DateFormatter()
        return groups.map { group in
            var line = "\(formatter.string(from: group.latestDate))"
                + " [\(group.category)]"
            if let level = group.level {
                line += " [\(level.rawValue)]"
            }
            line += " \(group.message)"
            if group.count > 1 {
                line += " ×\(group.count)"
            }
            return line
        }.joined(separator: "\n")
    }

    /// OSLogEntryLog.level → LogLevel（warning 在 os_log 里
    /// 与 error 同型，此处只能回落 error；真实 warning 靠
    /// 消息前缀还原，见 ErrorLogEntry.parse）。
    nonisolated static func logLevel(
        from osLogLevel: OSLogEntryLog.Level
    ) -> LogLevel? {
        switch osLogLevel {
        case .debug: return .debug
        case .info: return .info
        case .notice: return .notice
        case .error: return .error
        case .fault: return .fault
        case .undefined: return nil
        @unknown default: return nil
        }
    }

    /// 日志读取窗口（小时）与原始条目上限：读取侧限制，
    /// 导出文件头必须如实注明，不假装无限全量。
    public nonisolated static let errorLogWindowHours = 24
    public nonisolated static let errorLogEntryLimit = 2000

    /// 读本进程 os_log（UnifiedLogger 子系统），最新在前。
    /// 日志只走 os_log、无落盘文件（核实 Core/Logging.swift），
    /// 故从 OSLogStore 读。原始条目上限由 500 提到 2000：
    /// 去重折叠后展示行数远少于原始条数，重复刷屏不应把
    /// 更早的有用条目挤出窗口。
    public func loadErrorLog() async {
        await run(action: .errorLogRefresh, successMessage: {
            NSLocalizedString("settings.tech.log.refreshed", comment: "")
        }) {
            let loaded: [ErrorLogEntry] = try await Task.detached(
                priority: .utility
            ) {
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let position = store.position(
                    date: Date().addingTimeInterval(
                        -TimeInterval(Self.errorLogWindowHours) * 3600
                    )
                )
                let entries = try store.getEntries(
                    at: position,
                    matching: NSPredicate(
                        format: "subsystem == %@", "com.livestore.app"
                    )
                )
                var parsed: [ErrorLogEntry] = []
                for entry in entries {
                    guard let logEntry = entry as? OSLogEntryLog else {
                        continue
                    }
                    parsed.append(ErrorLogEntry.parse(
                        date: logEntry.date,
                        category: logEntry.category,
                        composedMessage: logEntry.composedMessage,
                        osLogLevel: Self.logLevel(from: logEntry.level)
                    ))
                }
                return Array(parsed.suffix(Self.errorLogEntryLimit).reversed())
            }.value
            // 删除口径在加载出口统一应用（srv 2026-12-10）：
            // 已删条目不进 errorLogEntries，页面汇总、筛选与
            // 两种导出随之都不含已删。墓碑键顺带按本次读取
            // 结果回收，回收失败不阻塞显示（下次加载再试）。
            if errorLogDeletionState.prune(keepingKeysFor: loaded) {
                _ = persistErrorLogDeletionState(errorLogDeletionState)
            }
            let visible = errorLogDeletionState.visible(from: loaded)
            errorLogEntries = visible
            errorLogText = Self.errorLogText(
                for: Self.groupedErrorLogEntries(visible, filter: .all)
            )
            errorLogLoaded = true
        }
    }

    /// 整份日志导出文本（纯函数，可单测）：全部原始条目
    /// 不去重、不筛选，按时间正序（旧→新，便于顺读判读；
    /// 页面列表仍是最新在前）。文件头注明导出时间、条数、
    /// 实际时间范围与读取窗口上限（最近 24 小时 / 最多
    /// 2000 条），不假装无限全量。
    public nonisolated static func fullErrorLogText(
        entries: [ErrorLogEntry], exportedAt: Date
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let ordered = entries.sorted { $0.date < $1.date }
        var lines = [
            NSLocalizedString(
                "settings.tech.log.export.header.title", comment: ""),
            String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.exportedAt", comment: ""),
                formatter.string(from: exportedAt)),
            String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.count", comment: ""),
                ordered.count),
        ]
        if let first = ordered.first, let last = ordered.last {
            lines.append(String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.range", comment: ""),
                formatter.string(from: first.date),
                formatter.string(from: last.date)))
        } else {
            lines.append(NSLocalizedString(
                "settings.tech.log.export.header.rangeEmpty", comment: ""))
        }
        lines.append(String(
            format: NSLocalizedString(
                "settings.tech.log.export.header.window", comment: ""),
            errorLogWindowHours, errorLogEntryLimit))
        lines.append("")
        lines.append(contentsOf: ordered.map { entry in
            var line = "\(formatter.string(from: entry.date))"
                + " [\(entry.category)]"
            if let level = entry.level {
                line += " [\(level.rawValue)]"
            }
            line += " \(entry.message)"
            return line
        })
        return lines.joined(separator: "\n")
    }

    /// 筛选后日志导出文本（纯函数，可单测）：文件头注明
    /// 筛选级别与去重口径，正文为页面所见折叠行。
    public nonisolated static func filteredErrorLogText(
        groups: [ErrorLogGroup], filter: ErrorLogLevelFilter,
        exportedAt: Date
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let header = [
            NSLocalizedString(
                "settings.tech.log.export.header.filteredTitle", comment: ""),
            String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.exportedAt", comment: ""),
                formatter.string(from: exportedAt)),
            String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.filteredCount",
                    comment: ""),
                groups.count, filter.rawValue),
            String(
                format: NSLocalizedString(
                    "settings.tech.log.export.header.window", comment: ""),
                errorLogWindowHours, errorLogEntryLimit),
            "",
        ]
        return (header + [errorLogText(for: groups)])
            .joined(separator: "\n")
    }

    /// 导出文件名（纯函数，可单测）：带本地日期时间，
    /// 如 LiveStore-Log-20261210-134100.txt；筛选后带
    /// Filtered 标记，两份同秒导出也不互相覆盖。
    public nonisolated static func errorLogExportFileName(
        scope: ErrorLogExportScope, date: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)
        switch scope {
        case .full:
            return "LiveStore-Log-\(stamp).txt"
        case .filtered:
            return "LiveStore-Log-Filtered-\(stamp).txt"
        }
    }

    /// 错误日志导出文件（分享用）：默认整份原始日志
    /// （不去重、不筛选、时间正序）；`.filtered` 导出
    /// 当前筛选 + 去重后页面所见内容。
    public func exportErrorLogFile(
        scope: ErrorLogExportScope = .full
    ) -> URL? {
        let exportedAt = Date()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.errorLogExportFileName(
                scope: scope, date: exportedAt))
        let text: String
        switch scope {
        case .full:
            text = Self.fullErrorLogText(
                entries: errorLogEntries, exportedAt: exportedAt)
        case .filtered:
            text = Self.filteredErrorLogText(
                groups: displayedErrorLogGroups,
                filter: errorLogLevelFilter, exportedAt: exportedAt)
        }
        do {
            try text
                .write(to: url, atomically: true, encoding: .utf8)
            report(
                .errorLogExport,
                NSLocalizedString("settings.tech.log.export.done", comment: "")
            )
            return url
        } catch {
            report(.errorLogExport, error.localizedDescription, isError: true)
            return nil
        }
    }

    /// 日志删除状态的 UserDefaults 键（JSON 信封：
    /// 水位线 + 墓碑哈希键，见 `ErrorLogDeletionState`）。
    public nonisolated static let errorLogDeletionStateKey =
        "errorLogDeletionState.v1"

    /// 读删除状态（无记录 / 损坏回落空状态，不阻塞日志页；
    /// 损坏时已删条目会重新出现，如实如此、不假装仍删着）。
    public nonisolated static func loadErrorLogDeletionState(
        defaults: UserDefaults
    ) -> ErrorLogDeletionState {
        guard let data = defaults.data(
            forKey: errorLogDeletionStateKey
        ), let state = try? JSONDecoder().decode(
            ErrorLogDeletionState.self, from: data
        ) else { return ErrorLogDeletionState() }
        return state
    }

    /// 写删除状态并返回是否落盘成功。编码失败视为未落盘，
    /// 调用方据此回滚内存状态、如实报错，不假装已删除。
    @discardableResult
    public nonisolated static func saveErrorLogDeletionState(
        _ state: ErrorLogDeletionState, defaults: UserDefaults
    ) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else {
            return false
        }
        defaults.set(data, forKey: errorLogDeletionStateKey)
        return true
    }

    private func persistErrorLogDeletionState(
        _ state: ErrorLogDeletionState
    ) -> Bool {
        Self.saveErrorLogDeletionState(state, defaults: errorLogDefaults)
    }

    /// 删除一组日志（左划单条，srv 2026-12-10）：页面行是
    /// 去重折叠组，删除口径即该组全部已读取条目（同分类 /
    /// 同级别 / 同消息，含 ×N 的每一条），与当前级别筛选
    /// 无关——删的就是所见这一组。先落盘墓碑再更新列表；
    /// 落盘失败回滚并报错，条目原样保留。返回是否删除成功
    /// （视图据此作废此前生成的导出文件，防分享含已删）。
    @discardableResult
    public func deleteErrorLogGroup(_ group: ErrorLogGroup) -> Bool {
        let targets = errorLogEntries.filter {
            $0.category == group.category
                && $0.level == group.level
                && $0.message == group.message
        }
        var nextState = errorLogDeletionState
        let deletedCount = nextState.delete(entries: targets)
        guard persistErrorLogDeletionState(nextState) else {
            report(
                .errorLogDelete,
                NSLocalizedString(
                    "settings.tech.log.delete.failed", comment: ""),
                isError: true
            )
            return false
        }
        errorLogDeletionState = nextState
        errorLogEntries = nextState.visible(from: errorLogEntries)
        errorLogText = Self.errorLogText(
            for: Self.groupedErrorLogEntries(
                errorLogEntries, filter: .all)
        )
        report(
            .errorLogDelete,
            String(
                format: NSLocalizedString(
                    "settings.tech.log.deleted", comment: ""),
                deletedCount)
        )
        return true
    }

    /// 清除全部日志（二次确认后调用，srv 2026-12-10）：
    /// 水位线推进到当前时刻，全部已读取条目一并删除，
    /// 包括当前级别筛选下未显示的——口径与筛选无关，确认
    /// 文案已明示。之后新产生的日志晚于水位线、正常出现。
    /// 落盘失败回滚并报错。返回是否清除成功（视图据此
    /// 作废此前生成的导出文件）。
    @discardableResult
    public func clearAllErrorLogs(now: Date = Date()) -> Bool {
        var nextState = errorLogDeletionState
        nextState.clearAll(through: now)
        guard persistErrorLogDeletionState(nextState) else {
            report(
                .errorLogDelete,
                NSLocalizedString(
                    "settings.tech.log.delete.failed", comment: ""),
                isError: true
            )
            return false
        }
        errorLogDeletionState = nextState
        errorLogEntries = nextState.visible(from: errorLogEntries)
        errorLogText = Self.errorLogText(
            for: Self.groupedErrorLogEntries(
                errorLogEntries, filter: .all)
        )
        report(
            .errorLogDelete,
            NSLocalizedString("settings.tech.log.cleared", comment: "")
        )
        return true
    }

    // MARK: - 通知清理（续签通知页）

    /// 清除全部已送达 + 待送达通知（真动作）。
    public func clearAllNotifications() async {
        await run(action: .clearNotifications, successMessage: {
            NSLocalizedString("settings.notifications.cleared", comment: "")
        }) {
            let center = UNUserNotificationCenter.current()
            center.removeAllDeliveredNotifications()
            center.removeAllPendingNotificationRequests()
            logger.info("已清除全部通知", category: .ui)
            // 清除会连带删掉待发的到期警告：按最近证书过期
            // 日立即重排，否则要等下次启动才恢复（临时实例
            // 只做调度，代理仍是 DI 单例）。
            // 到期警告按描述文件过期日重排（D8），与 DI
            // 单例同口径，不再按证书到期日。
            let expiryDatabase = database
            await RenewalNotificationService(
                configuration: configuration,
                profileExpiryTargetsProvider: {
                    guard let expiryDatabase,
                          let records = try? await expiryDatabase
                            .activeSideloadedApps() else { return [] }
                    let descriptor = HostSelfEntry.currentDescriptor()
                    return records.compactMap { record in
                        guard let expiry = ProfileExpiration
                            .displayExpiration(
                                for: record,
                                isHost: HostSelfEntry.isHost(
                                    bundleID: record.bundleIdentifier,
                                    descriptor: descriptor
                                ),
                                isFreeTeam: nil
                            ) else { return nil }
                        return ProfileExpiryWarningTarget(
                            bundleIdentifier: record.bundleIdentifier,
                            displayName: record.name,
                            profileExpirationDate: expiry
                        )
                    }
                }
            ).scheduleExpiryWarnings(nextExpiry: nil)
        }
    }
}

/// mDNS 结果收集（浏览回调在专用队列，锁保护）。
private final class MDNSCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var byID: [String: MDNSServiceEntry] = [:]

    func add(_ entry: MDNSServiceEntry) {
        lock.withLock { byID[entry.id] = entry }
    }

    var entries: [MDNSServiceEntry] {
        lock.withLock { Array(byID.values) }
    }
}

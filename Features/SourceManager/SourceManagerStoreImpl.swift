// SourceManagerStoreImpl.swift
//
// 源管理实现：持久化、官方源种子、添加（fetch+parse+校验+
// 去重）、删除（官方源不可删）、刷新、更新检测、外来 feed
// 清理（P2-9 白名单免疫）、源内安装衔接（P8-050 固定分流 +
// InstallationService 双目标管线）。
//
// 持久化说明：Core Data 模型有 Source/StoreApp 实体，但
// DatabaseStack 无源访问 API，且本包分配文件不含 Core/Database
// ——按任务兜底用 Application Support 下 JSON 存储
// （LiveStore/sources.json，原子写）。协调者若要迁入 Core Data，
// 只需替换 SourcePersistence 一层，模型已是 Codable 值类型。
//
// 网络 fetch 是可注入 seam（SourceFetching），单测不真联网；
// 默认实现 URLSession + 15s 超时（base AppConstants.Sources
// .fetchTimeout），HTTP 非 2xx 诚实报错。

import Combine
import CoreData
import Foundation

/// 源抓取 seam（测试注入桩，不真联网）。
public protocol SourceFetching: Sendable {
    func fetchSourceData(from url: URL) async throws -> Data
}

/// URLSession 抓取实现。
public struct URLSessionSourceFetcher: SourceFetching {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchSourceData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AppError.network(
                reason: LocalizedText.string(
                    "sources.error.fetchFailed",
                    url.host ?? url.absoluteString,
                    error.localizedDescription
                )
            )
        }
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw AppError.network(
                reason: LocalizedText.string(
                    "sources.error.fetchFailedHTTP",
                    url.host ?? url.absoluteString,
                    http.statusCode
                )
            )
        }
        return data
    }
}

/// 源持久化 seam（Application Support JSON；测试注入临时文件）。
public struct SourcePersistence: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// 默认位置：Application Support/LiveStore/sources.json。
    public static func standard() -> SourcePersistence {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return SourcePersistence(
            fileURL: base
                .appendingPathComponent("LiveStore", isDirectory: true)
                .appendingPathComponent("sources.json")
        )
    }

    /// 读全部源记录；文件不存在返回空（首次启动）。
    /// 文件损坏抛 storage 错误，不静默当空源列表。
    public func load() throws -> [SourceRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("sources.error.loadListFailed", error.localizedDescription))
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([SourceRecord].self, from: data)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("sources.error.listCorrupted", error.localizedDescription))
        }
    }

    /// 原子写全部源记录。
    public func save(_ records: [SourceRecord]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(records)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("sources.error.encodeListFailed", error.localizedDescription))
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("sources.error.saveListFailed", error.localizedDescription))
        }
    }
}

/// 源管理 Store 实现。
@MainActor
public final class SourceManagerStoreImpl: SourceManagerStore {

    @Published public private(set) var records: [SourceRecord] = []
    @Published public private(set) var updates: [SourceAppUpdate] = []
    /// 最近一次重算时取到的已装版本列表（P8-061 行状态
    /// 「打开」判定用；重算失败时清空，不留过期数据）。
    /// `recomputeUpdates()` 已取到该列表，缓存下来避免
    /// 每次行状态判定都重读数据库。
    @Published public private(set) var cachedInstalledVersions: [InstalledAppVersion] = []
    /// 持久化/种子初始化失败的诚实错误（UI 展示，不藏）。
    @Published public private(set) var loadError: String?

    public var snapshot: SourceManagerSnapshot {
        SourceManagerSnapshot(
            sources: records.map(SourceRow.init(record:)),
            appsWithUpdates: updates.map(\.bundleIdentifier),
            updates: updates
        )
    }

    private let persistence: SourcePersistence
    private let fetcher: any SourceFetching
    private let configuration: Configuration
    private let database: DatabaseStack?
    private let installationService: (any InstallationService)?
    private let downloadHelper: DownloadHelper?
    /// 已装版本供给 seam（默认读数据库；测试注入）。
    private let installedVersionsProvider: @Sendable () async throws -> [InstalledAppVersion]

    /// - Parameters:
    ///   - persistence: 源 JSON 存储（默认 Application Support）。
    ///   - fetcher: 抓取 seam（默认 URLSession）。
    ///   - configuration: Beta 通道键来源。
    ///   - database: 已装版本与侧载门控计数来源；
    ///     nil 时更新检测按无已装应用处理（不伪造更新）。
    ///   - installationService: 源内安装管线；nil 时安装动作
    ///     明确抛未接线，不做假安装。
    ///   - downloadHelper: 源行安装状态记录（queued/downloading/
    ///     installing）；nil 时不记录行状态，安装照常走管线。
    ///   - installedVersionsProvider: 测试注入已装版本；
    ///     nil 时用 database 读 InstalledApp。
    public init(
        persistence: SourcePersistence = .standard(),
        fetcher: any SourceFetching = URLSessionSourceFetcher(),
        configuration: Configuration = Configuration(),
        database: DatabaseStack? = nil,
        installationService: (any InstallationService)? = nil,
        downloadHelper: DownloadHelper? = nil,
        installedVersionsProvider: (@Sendable () async throws -> [InstalledAppVersion])? = nil
    ) {
        self.persistence = persistence
        self.fetcher = fetcher
        self.configuration = configuration
        self.database = database
        self.installationService = installationService
        self.downloadHelper = downloadHelper
        if let installedVersionsProvider {
            self.installedVersionsProvider = installedVersionsProvider
        } else if let database {
            self.installedVersionsProvider = {
                try await Self.installedVersions(from: database)
            }
        } else {
            self.installedVersionsProvider = { [] }
        }
        loadFromDisk()
    }

    // MARK: - 种子与持久化

    private func loadFromDisk() {
        do {
            var loaded = try persistence.load()
            // 官方源种子：不存在则补首位并落盘（base 行为：
            // 内置源永远存在且不可删）。
            let seed = SourceRecord.officialSeed()
            if !loaded.contains(where: { $0.id == seed.id }) {
                loaded.insert(seed, at: 0)
                try persistence.save(loaded)
            }
            records = Self.sorted(loaded)
        } catch {
            UnifiedLogger.shared.error(error, context: "源数据加载失败", category: .network)
            loadError = (error as? AppError)?.message ?? error.localizedDescription
            records = [SourceRecord.officialSeed()]
        }
    }

    /// 官方源在首位，其余按名称。
    private static func sorted(_ records: [SourceRecord]) -> [SourceRecord] {
        records.sorted { lhs, rhs in
            if lhs.isOfficial != rhs.isOfficial { return lhs.isOfficial }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func persist() throws {
        try persistence.save(records)
    }

    // MARK: - 添加 / 删除

    public func addSource(url sourceURL: URL) async throws {
        guard let identifier = SourceIdentifier.normalized(sourceURL) else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.invalidURL", sourceURL.absoluteString))
        }
        if records.contains(where: { $0.id == identifier }) {
            throw AppError.validation(reason: LocalizedText.string("sources.error.alreadyAdded"))
        }
        let data = try await fetcher.fetchSourceData(from: sourceURL)
        var record = try AltSourceParser.parse(data: data, sourceURL: sourceURL)
        record.lastRefreshedAt = Date()
        records = Self.sorted(records + [record])
        do {
            try persist()
        } catch {
            records.removeAll { $0.id == identifier }
            throw error
        }
        await recomputeUpdates()
    }

    public func removeSource(sourceID: String) async throws {
        guard let record = records.first(where: { $0.id == sourceID }) else {
            return // 不存在即已删除（base remove 语义）。
        }
        guard !record.isOfficial else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.officialCannotRemove"))
        }
        let previous = records
        records.removeAll { $0.id == sourceID }
        do {
            try persist()
        } catch {
            records = previous
            throw error
        }
        await recomputeUpdates()
    }

    /// 清理外来 feed（P2-9）：只删不在 ownFeedURLs 白名单内
    /// 的源；官方源与 nightly feed 永不被清理。
    @discardableResult
    public func cleanupForeignFeeds() async throws -> [String] {
        let foreign = records.filter { !$0.isOwnFeed }
        guard !foreign.isEmpty else { return [] }
        let previous = records
        records = records.filter { $0.isOwnFeed }
        do {
            try persist()
        } catch {
            records = previous
            throw error
        }
        await recomputeUpdates()
        return foreign.map(\.id)
    }

    // MARK: - 刷新

    public func refreshSource(sourceID: String) async throws {
        guard let index = records.firstIndex(where: { $0.id == sourceID }) else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.notFound", sourceID))
        }
        do {
            let data = try await fetcher.fetchSourceData(from: records[index].sourceURL)
            var refreshed = try AltSourceParser.parse(
                data: data, sourceURL: records[index].sourceURL
            )
            refreshed.lastRefreshedAt = Date()
            records[index] = refreshed
            records = Self.sorted(records)
            try persist()
        } catch {
            // 失败诚实记在源行上，旧应用缓存保留不清空。
            if let failedIndex = records.firstIndex(where: { $0.id == sourceID }) {
                records[failedIndex].lastRefreshError =
                    (error as? AppError)?.message ?? error.localizedDescription
                try? persist()
            }
            throw error
        }
        await recomputeUpdates()
    }

    public func refreshSources() async throws {
        // 刷新全部源即一次更新检查尝试（自动检查与手动
        // 刷新全部同口径）：尝试开始即持久化检查时间，
        // 成败都算，回前台 12 小时节流据此判定。
        configuration.sourceUpdateLastCheckAt = Date()
        var failures: [String] = []
        for record in records {
            do {
                try await refreshSource(sourceID: record.id)
            } catch {
                failures.append(record.name)
            }
        }
        // 单源失败已记在行上；全部失败才整体抛错。
        if !records.isEmpty && failures.count == records.count {
            throw AppError.network(
                reason: LocalizedText.string(
                    "sources.error.refreshAllFailed",
                    failures.joined(separator: ", ")
                )
            )
        }
    }

    // MARK: - 更新检测

    public func checkForUpdates() async throws {
        do {
            try await refreshSources()
        } catch {
            // 全部源刷新失败（如官方源 404 且无其他源）：
            // 旧源缓存仍在，先按缓存重算更新列表再抛错，
            // 已知更新不因一次检查失败消失。
            await recomputeUpdates()
            throw error
        }
        await recomputeUpdates()
    }

    /// 按当前源缓存 + 已装版本 + Beta 通道设置重算更新列表。
    /// 已装版本读不到时 updates 置空并记 loadError，不伪造。
    /// 取到的已装列表同时缓存进 `cachedInstalledVersions`，
    /// 供行状态「打开」判定与 `installedVersion(for:)` 查询；
    /// 失败时缓存一并清空。
    public func recomputeUpdates() async {
        do {
            let installed = try await installedVersionsProvider()
            cachedInstalledVersions = installed
            updates = SourceUpdateDetector.updates(
                installed: installed,
                sources: records,
                betaUpdatesEnabled: configuration.isBetaUpdatesEnabled,
                betaTrack: configuration.betaUdpatesTrack
            )
        } catch {
            cachedInstalledVersions = []
            updates = []
            UnifiedLogger.shared.warning(
                presentedMessage: error.localizedDescription,
                context: "源更新重算失败",
                category: .network
            )
            loadError = LocalizedText.string(
                "sources.error.loadInstalledVersionsFailed",
                error.localizedDescription
            )
        }
    }

    /// 某应用的已装记录（P8-061 行状态「打开」判定用）：
    /// 从最近一次重算缓存的已装列表里按源原始 ID 匹配
    /// （复用 `SourceBundleIDMatcher`，见
    /// `SourceRowStateResolver.installedRecord`）；尚未重算
    /// 或无匹配时为 nil。更新检测仍以 `updates` 为准，
    /// 本查询不参与更新判定。
    public func installedVersion(
        forBundleIdentifier bundleIdentifier: String
    ) -> InstalledAppVersion? {
        SourceRowStateResolver.installedRecord(
            for: bundleIdentifier, in: cachedInstalledVersions
        )
    }

    /// 某应用的更新徽章数据（无更新为 nil）：已装记录 ID
    /// 精确命中优先（客人 / 侧载双条目时不串条目），其次
    /// 源内原始 ID 命中（源详情按源 ID 查）；均大小写
    /// 不敏感。`target` 非 nil 时只认该安装目标的条目：
    /// 首页客人卡传 `.guest`，箭头只代表容器内更新——
    /// 客人已最新而侧载版有更新（或目标未知条目）时不
    /// 在客人卡上显箭头，更不会点按后装到侧载目标。
    public func update(
        forBundleIdentifier bundleIdentifier: String,
        target: InstallationTarget? = nil
    ) -> SourceAppUpdate? {
        let candidates = updates.filter {
            target == nil || $0.installedTarget == target
        }
        let query = bundleIdentifier.lowercased()
        if let exact = candidates.first(where: {
            $0.installedBundleIdentifier?.lowercased() == query
        }) {
            return exact
        }
        return candidates.first {
            $0.bundleIdentifier.lowercased() == query
        }
    }

    /// 持久化的上次更新检查尝试时间（回前台节流判定读）。
    public var lastUpdateCheckAt: Date? {
        configuration.sourceUpdateLastCheckAt
    }

    private static func installedVersions(
        from database: DatabaseStack
    ) async throws -> [InstalledAppVersion] {
        let context = database.newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            return try context.fetch(request).compactMap { object in
                guard let bundleID = object.value(forKey: "bundleIdentifier") as? String,
                      !bundleID.isEmpty
                else { return nil }
                return InstalledAppVersion(
                    bundleIdentifier: bundleID,
                    originalBundleIdentifier: object.value(
                        forKey: "originalBundleIdentifier"
                    ) as? String,
                    resignedBundleIdentifier: object.value(
                        forKey: "resignedBundleIdentifier"
                    ) as? String,
                    // 目标决定展示面：客人更新不进侧载页，
                    // 侧载更新靠剥团队后缀匹配源原始 ID。
                    target: (object.value(forKey: "target") as? String)
                        .flatMap(InstallationTarget.init(rawValue:)),
                    version: object.value(forKey: "version") as? String ?? "",
                    // 宿主自身构建号以运行中 bundle 为准
                    // （存量记录 buildNumber 为空，靠它判
                    // 同版本新构建更新）；其余读记录落盘值。
                    buildVersion: bundleID == Bundle.main.bundleIdentifier
                        ? Bundle.main.infoDictionary?["CFBundleVersion"]
                            as? String
                        : object.value(forKey: "buildNumber") as? String
                )
            }
        }
    }

    // MARK: - 源内安装（P8-050 固定分流）

    /// 源内安装入口：首次安装恒直达侧载，更新直达原安装目标覆盖。
    ///
    /// 侧载门控（P8-050）：供源页获取按钮读——健康红或
    /// 免费帐户活动侧载 ≥ 3 时锁住首次安装（更新不受限）。
    public func sideloadGate(
        healthVerdict: HealthVerdict,
        autoLoopbackRelaxed: Bool = false
    ) async -> SideloadGate {
        await InstallTargetResolver(configuration: configuration, database: database)
            .sideloadGate(
                healthVerdict: healthVerdict,
                autoLoopbackRelaxed: autoLoopbackRelaxed
            )
    }

    /// 源内安装：更新直达原安装目标覆盖；首次安装目标由入口
    /// 决定（P8-066：首页 + 容器入口传 forcedTarget .guest，
    /// 侧载入口不传、恒直达侧载），不弹选择。侧载门控（健康红 /
    /// 免费帐户满 3 个）在侧载入口的获取按钮上，调本方法前已锁住。
    /// - Throws: 安装服务未接线、应用无可用版本、下载/安装
    ///   失败时抛 `AppError`（诚实报错）。
    public func beginInstall(
        app: SourceApp,
        sourceID: String,
        forcedTarget: InstallationTarget? = nil
    ) async throws {
        guard let version = app.latestVersion(
            betaUpdatesEnabled: configuration.isBetaUpdatesEnabled,
            betaTrack: configuration.betaUdpatesTrack
        ) else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.noDownloadableVersion", app.name))
        }
        let pending = PendingSourceInstall(
            appName: app.name,
            bundleIdentifier: app.bundleIdentifier,
            version: version.version,
            downloadURL: version.downloadURL,
            sourceID: sourceID
        )
        // 更新已装应用（srv 2026-12-11）：直达其原安装目标
        // 覆盖，不弹选择位置；首次安装目标由入口决定（P8-066）。
        try await install(pending, target: forcedTarget ?? .sideloaded)
    }

    /// 执行安装：下载 IPA → 安装管线双目标
    /// （管线 receive 阶段负责远端下载落盘）。源行状态经
    /// DownloadHelper 记录（queued → installing → 清除），
    /// 与 base 源行进度环语义一致；失败清状态并抛错。
    public func install(
        _ pending: PendingSourceInstall,
        target: InstallationTarget
    ) async throws {
        guard let installationService else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.installationNotWired"))
        }
        downloadHelper?.setSourceInstallState(pending.bundleIdentifier, .queued)
        downloadHelper?.activeSourceBundleID = pending.bundleIdentifier
        defer {
            downloadHelper?.clearSourceInstallState(pending.bundleIdentifier)
        }
        downloadHelper?.setSourceInstallState(pending.bundleIdentifier, .downloading)
        let request = InstallationRequest(
            sourceURL: pending.downloadURL,
            target: target
        )
        downloadHelper?.setSourceInstallState(pending.bundleIdentifier, .installing)
        _ = try await installationService.install(request)
        await recomputeUpdates()
    }
}

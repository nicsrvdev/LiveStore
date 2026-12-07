import CoreData
import Foundation

// MARK: - 旧库行记录（纯 Swift 结构体，与 Core Data 解耦）

/// 旧库 `InstalledApp` 行。
///
/// 旧模型以 `resignedBundleIdentifier` 为设备上的唯一身份（重签后的包名，
/// 描述文件与 `Apps/` 目录都按它存放）；`bundleIdentifier` 是原始包名，
/// 仅作溯源保留。
public struct LegacyInstalledAppRow: Sendable, Equatable {
    public var bundleIdentifier: String
    public var resignedBundleIdentifier: String
    public var name: String
    public var version: String
    public var buildVersion: String?
    public var storeBuildVersion: String?
    public var installedDate: Date
    public var refreshedDate: Date
    public var expirationDate: Date?
    public var isActive: Bool

    public init(
        bundleIdentifier: String,
        resignedBundleIdentifier: String,
        name: String,
        version: String,
        buildVersion: String? = nil,
        storeBuildVersion: String? = nil,
        installedDate: Date,
        refreshedDate: Date,
        expirationDate: Date? = nil,
        isActive: Bool
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.resignedBundleIdentifier = resignedBundleIdentifier
        self.name = name
        self.version = version
        self.buildVersion = buildVersion
        self.storeBuildVersion = storeBuildVersion
        self.installedDate = installedDate
        self.refreshedDate = refreshedDate
        self.expirationDate = expirationDate
        self.isActive = isActive
    }
}

/// 旧库 `InstalledExtension` 行。
///
/// `parentResignedBundleIdentifier` 是父应用的 `resignedBundleIdentifier`
///（旧模型 `parentApp` 关系的落盘键），迁移时据此挂回父应用。
public struct LegacyInstalledExtensionRow: Sendable, Equatable {
    public var bundleIdentifier: String
    public var resignedBundleIdentifier: String
    public var parentResignedBundleIdentifier: String?
    public var name: String
    public var version: String?
    public var installedDate: Date?
    public var refreshedDate: Date?
    public var expirationDate: Date?

    public init(
        bundleIdentifier: String,
        resignedBundleIdentifier: String,
        parentResignedBundleIdentifier: String? = nil,
        name: String,
        version: String? = nil,
        installedDate: Date? = nil,
        refreshedDate: Date? = nil,
        expirationDate: Date? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.resignedBundleIdentifier = resignedBundleIdentifier
        self.parentResignedBundleIdentifier = parentResignedBundleIdentifier
        self.name = name
        self.version = version
        self.installedDate = installedDate
        self.refreshedDate = refreshedDate
        self.expirationDate = expirationDate
    }
}

/// 旧库 `Source` 行。
public struct LegacySourceRow: Sendable, Equatable {
    public var identifier: String
    public var name: String
    public var sourceURL: URL?

    public init(identifier: String, name: String, sourceURL: URL?) {
        self.identifier = identifier
        self.name = name
        self.sourceURL = sourceURL
    }
}

/// 旧库 `StoreApp` 行。
public struct LegacyStoreAppRow: Sendable, Equatable {
    public var bundleIdentifier: String
    public var name: String
    public var version: String?
    public var developerName: String

    public init(bundleIdentifier: String, name: String, version: String?, developerName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.developerName = developerName
    }
}

/// 旧库 `RefreshAttempt` 行。
///
/// 注意：旧模型的刷新记录是“整轮刷新”级别的，没有按应用拆分的 bundle ID；
/// 迁移后 `bundleIdentifier` 为空串表示整轮记录，`date` / `isSuccess` /
/// `errorDescription` / `method` 原样保留（刷新历史是判断续签是否真的
/// 成功过的唯一依据，见 DATA_MIGRATION_PLAN §2.7）。
public struct LegacyRefreshAttemptRow: Sendable, Equatable {
    public var identifier: String
    public var date: Date
    public var isSuccess: Bool
    public var errorDescription: String?
    public var method: String?

    public init(identifier: String, date: Date, isSuccess: Bool, errorDescription: String?, method: String?) {
        self.identifier = identifier
        self.date = date
        self.isSuccess = isSuccess
        self.errorDescription = errorDescription
        self.method = method
    }
}

/// 旧库 `Team` 行。
public struct LegacyTeamRow: Sendable, Equatable {
    public var identifier: String
    public var name: String

    public init(identifier: String, name: String) {
        self.identifier = identifier
        self.name = name
    }
}

/// 旧库 `AppID` 行。
///
/// 旧模型没有创建时间，`creationDate` 在迁移目标里留空；
/// `teamIdentifier` 取自旧模型的 `team` 关系（可能为空）。
public struct LegacyAppIDRow: Sendable, Equatable {
    public var identifier: String
    public var bundleIdentifier: String
    public var teamIdentifier: String?
    public var expirationDate: Date?

    public init(identifier: String, bundleIdentifier: String, teamIdentifier: String?, expirationDate: Date?) {
        self.identifier = identifier
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.expirationDate = expirationDate
    }
}

/// 从旧库读出的全部行记录。
public struct LegacySnapshot: Sendable, Equatable {
    public var installedApps: [LegacyInstalledAppRow] = []
    public var installedExtensions: [LegacyInstalledExtensionRow] = []
    public var sources: [LegacySourceRow] = []
    public var storeApps: [LegacyStoreAppRow] = []
    public var refreshAttempts: [LegacyRefreshAttemptRow] = []
    public var teams: [LegacyTeamRow] = []
    public var appIDs: [LegacyAppIDRow] = []

    public static let empty = LegacySnapshot()

    public var isEmpty: Bool {
        installedApps.isEmpty && installedExtensions.isEmpty && sources.isEmpty
            && storeApps.isEmpty && refreshAttempts.isEmpty && teams.isEmpty && appIDs.isEmpty
    }

    public init() {}
}

// MARK: - 旧库只读读取器

/// 旧 SideStore 库（`SideStore.sqlite`）的只读读取器。
///
/// 旧库位置（DATA_MIGRATION_PLAN §2.9，旧代码
/// `PersistentContainer.defaultDirectoryURL` + `AppConstants.Database`）：
/// App Group 容器内 `Database/SideStore.sqlite`，遗留库名为
/// `Database/AltStore.sqlite`（两者都按此顺序查找）。
///
/// 安全约定：
/// - 旧库文件不存在时返回空快照，迁移是空操作，绝不报错——全新安装
///   没有旧库是正常情况。
/// - 原库全程只读：读取前把 `sqlite` / `-wal` / `-shm` 复制到临时目录，
///   在副本上打开（副本可写，以便 SQLite 恢复未 checkpoint 的 WAL），
///   原库文件一个字节也不动；读取后删除副本。
/// - 旧库的模型版本可能低于当前旧模型（v17.8）：先试当前模型，再逐个试
///   vendored 模型包里的历史版本，取第一个与库元数据兼容的；全部不兼容
///   才报错（旧应用本身也打不开这种库，属于损坏，需要用户处理）。
public final class LegacyStoreReader: @unchecked Sendable {

    public static let legacyStoreFileName = "SideStore.sqlite"
    public static let legacyStoreLegacyFileName = "AltStore.sqlite"
    public static let legacyModelBundleName = "LegacyAltStore"

    private let explicitStoreURL: URL?
    private let appGroupIdentifier: String
    private let fileManager: FileManager

    /// - Parameters:
    ///   - storeURL: 显式指定旧库位置（单元测试用）；为 nil 时按 App Group 查找。
    ///   - appGroupIdentifier: 查找旧库用的 App Group。
    public init(
        storeURL: URL? = nil,
        appGroupIdentifier: String = Configuration.appGroupIdentifier,
        fileManager: FileManager = .default
    ) {
        self.explicitStoreURL = storeURL
        self.appGroupIdentifier = appGroupIdentifier
        self.fileManager = fileManager
    }

    /// 旧库文件的 URL（主名优先，遗留名其次）；找不到时为 nil。
    ///
    /// 显式传入的 `storeURL` 直接返回（不校验存在性，存在性由
    /// `readSnapshot()` 判断，缺失即空快照）。
    public var legacyStoreURL: URL? {
        if let explicitStoreURL {
            return explicitStoreURL
        }
        guard let groupURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            return nil
        }
        let databaseDirectory = groupURL.appendingPathComponent("Database", isDirectory: true)
        let primary = databaseDirectory.appendingPathComponent(Self.legacyStoreFileName)
        if fileManager.fileExists(atPath: primary.path) {
            return primary
        }
        let legacy = databaseDirectory.appendingPathComponent(Self.legacyStoreLegacyFileName)
        if fileManager.fileExists(atPath: legacy.path) {
            return legacy
        }
        return nil
    }

    /// 设备上是否存在旧库文件。
    public var hasLegacyStore: Bool {
        legacyStoreURL != nil
    }

    /// 读取旧库的全部行记录。
    ///
    /// 旧库不存在时返回空快照（不报错）。旧库损坏或模型全部不兼容时抛出
    /// `AppError.storage`——迁移步骤会因此整体失败重试，不静默丢数据。
    public func readSnapshot() throws -> LegacySnapshot {
        guard let url = legacyStoreURL,
              fileManager.fileExists(atPath: url.path)
        else {
            return .empty
        }

        // 在副本上打开：原库只读，副本可写以便 SQLite 恢复 WAL。
        let workDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("LiveStoreLegacyMigration-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDirectory) }
        let copyURL = workDirectory.appendingPathComponent(url.lastPathComponent)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            if fileManager.fileExists(atPath: source.path) {
                try fileManager.copyItem(at: source, to: URL(fileURLWithPath: copyURL.path + suffix))
            }
        }

        let model = try compatibleLegacyModel(forStoreAt: copyURL)
        let container = NSPersistentContainer(name: Self.legacyModelBundleName, managedObjectModel: model)
        let description = NSPersistentStoreDescription(url: copyURL)
        description.type = NSSQLiteStoreType
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in
            loadError = error
        }
        if let loadError {
            throw AppError.storage(reason: "无法打开旧库副本：\(loadError.localizedDescription)")
        }

        let context = container.newBackgroundContext()
        return try context.performAndWait {
            var snapshot = LegacySnapshot()
            snapshot.installedApps = try fetchInstalledApps(in: context)
            snapshot.installedExtensions = try fetchInstalledExtensions(in: context)
            snapshot.sources = try fetchSources(in: context)
            snapshot.storeApps = try fetchStoreApps(in: context)
            snapshot.refreshAttempts = try fetchRefreshAttempts(in: context)
            snapshot.teams = try fetchTeams(in: context)
            snapshot.appIDs = try fetchAppIDs(in: context)
            return snapshot
        }
    }

    // MARK: - 模型加载

    /// 加载 vendored 旧模型的当前版本（单元测试播种旧库时复用同一入口）。
    public static func loadLegacyModel() throws -> NSManagedObjectModel {
        guard let momdURL = legacyModelBundleURL() else {
            throw AppError.storage(reason: "找不到旧模型 LegacyAltStore.momd")
        }
        guard let model = NSManagedObjectModel(contentsOf: momdURL) else {
            throw AppError.storage(reason: "无法加载旧模型 LegacyAltStore.momd")
        }
        return model
    }

    /// 找到与给定旧库兼容的模型版本：先试当前版本，再逐个试历史版本。
    private func compatibleLegacyModel(forStoreAt url: URL) throws -> NSManagedObjectModel {
        let metadata: [String: Any]
        do {
            metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: NSSQLiteStoreType, at: url, options: nil
            )
        } catch {
            throw AppError.storage(reason: "无法读取旧库元数据：\(error.localizedDescription)")
        }
        let current = try Self.loadLegacyModel()
        if current.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return current
        }
        guard let momdURL = Self.legacyModelBundleURL() else {
            throw AppError.storage(reason: "找不到旧模型 LegacyAltStore.momd")
        }
        let momURLs = ((try? fileManager.contentsOfDirectory(
            at: momdURL, includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension == "mom" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for momURL in momURLs {
            guard let model = NSManagedObjectModel(contentsOf: momURL),
                  model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
            else {
                continue
            }
            return model
        }
        throw AppError.storage(reason: "旧库模型版本与 vendored 旧模型全部版本都不兼容")
    }

    /// vendored 旧模型编译产物 `LegacyAltStore.momd` 在包内的位置。
    private static func legacyModelBundleURL() -> URL? {
        let bundle = Bundle(for: LegacyStoreReader.self)
        if let url = bundle.url(forResource: legacyModelBundleName, withExtension: "momd") {
            return url
        }
        return Bundle.main.url(forResource: legacyModelBundleName, withExtension: "momd")
    }

    // MARK: - 行读取

    private func fetchInstalledApps(in context: NSManagedObjectContext) throws -> [LegacyInstalledAppRow] {
        let objects = try fetchAll(entityName: "InstalledApp", in: context)
        return objects.compactMap { object in
            guard let bundleIdentifier: String = object.value("bundleIdentifier"),
                  let resignedBundleIdentifier: String = object.value("resignedBundleIdentifier"),
                  let name: String = object.value("name"),
                  let version: String = object.value("version"),
                  let installedDate: Date = object.value("installedDate"),
                  let refreshedDate: Date = object.value("refreshedDate")
            else {
                return nil
            }
            return LegacyInstalledAppRow(
                bundleIdentifier: bundleIdentifier,
                resignedBundleIdentifier: resignedBundleIdentifier,
                name: name,
                version: version,
                buildVersion: object.value("buildVersion"),
                storeBuildVersion: object.value("storeBuildVersion"),
                installedDate: installedDate,
                refreshedDate: refreshedDate,
                expirationDate: object.value("expirationDate"),
                isActive: object.value("isActive") ?? true
            )
        }
    }

    private func fetchInstalledExtensions(in context: NSManagedObjectContext) throws -> [LegacyInstalledExtensionRow] {
        let objects = try fetchAll(entityName: "InstalledExtension", in: context)
        return objects.compactMap { object in
            guard let bundleIdentifier: String = object.value("bundleIdentifier"),
                  let resignedBundleIdentifier: String = object.value("resignedBundleIdentifier"),
                  let name: String = object.value("name")
            else {
                return nil
            }
            let parent: NSManagedObject? = object.value("parentApp")
            return LegacyInstalledExtensionRow(
                bundleIdentifier: bundleIdentifier,
                resignedBundleIdentifier: resignedBundleIdentifier,
                parentResignedBundleIdentifier: parent?.value("resignedBundleIdentifier"),
                name: name,
                version: object.value("version"),
                installedDate: object.value("installedDate"),
                refreshedDate: object.value("refreshedDate"),
                expirationDate: object.value("expirationDate")
            )
        }
    }

    private func fetchSources(in context: NSManagedObjectContext) throws -> [LegacySourceRow] {
        let objects = try fetchAll(entityName: "Source", in: context)
        return objects.compactMap { object in
            guard let identifier: String = object.value("identifier"),
                  let name: String = object.value("name")
            else {
                return nil
            }
            return LegacySourceRow(identifier: identifier, name: name, sourceURL: object.value("sourceURL"))
        }
    }

    private func fetchStoreApps(in context: NSManagedObjectContext) throws -> [LegacyStoreAppRow] {
        let objects = try fetchAll(entityName: "StoreApp", in: context)
        return objects.compactMap { object in
            guard let bundleIdentifier: String = object.value("bundleIdentifier"),
                  let name: String = object.value("name"),
                  let developerName: String = object.value("developerName")
            else {
                return nil
            }
            return LegacyStoreAppRow(
                bundleIdentifier: bundleIdentifier,
                name: name,
                version: object.value("version"),
                developerName: developerName
            )
        }
    }

    private func fetchRefreshAttempts(in context: NSManagedObjectContext) throws -> [LegacyRefreshAttemptRow] {
        let objects = try fetchAll(entityName: "RefreshAttempt", in: context)
        return objects.compactMap { object in
            guard let identifier: String = object.value("identifier"),
                  let date: Date = object.value("date")
            else {
                return nil
            }
            return LegacyRefreshAttemptRow(
                identifier: identifier,
                date: date,
                isSuccess: object.value("isSuccess") ?? true,
                errorDescription: object.value("errorDescription"),
                method: object.value("method")
            )
        }
    }

    private func fetchTeams(in context: NSManagedObjectContext) throws -> [LegacyTeamRow] {
        let objects = try fetchAll(entityName: "Team", in: context)
        return objects.compactMap { object in
            guard let identifier: String = object.value("identifier"),
                  let name: String = object.value("name")
            else {
                return nil
            }
            return LegacyTeamRow(identifier: identifier, name: name)
        }
    }

    private func fetchAppIDs(in context: NSManagedObjectContext) throws -> [LegacyAppIDRow] {
        let objects = try fetchAll(entityName: "AppID", in: context)
        return objects.compactMap { object in
            guard let identifier: String = object.value("identifier"),
                  let bundleIdentifier: String = object.value("bundleIdentifier")
            else {
                return nil
            }
            let team: NSManagedObject? = object.value("team")
            return LegacyAppIDRow(
                identifier: identifier,
                bundleIdentifier: bundleIdentifier,
                teamIdentifier: team?.value("identifier"),
                expirationDate: object.value("expirationDate")
            )
        }
    }

    private func fetchAll(entityName: String, in context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.includesSubentities = false
        return try context.fetch(request)
    }
}

// MARK: - 安全取值

extension NSManagedObject {
    /// 按名取值：属性（或关系）在当前实体上不存在时返回 nil，
    /// 而不是触发 KVC 未知键异常——旧库可能来自低于当前 vendored
    /// 版本的旧模型，个别属性缺失是正常情况。
    fileprivate func value<T>(_ key: String) -> T? {
        let entity = self.entity
        guard entity.attributesByName[key] != nil || entity.relationshipsByName[key] != nil else {
            return nil
        }
        return value(forKey: key) as? T
    }
}

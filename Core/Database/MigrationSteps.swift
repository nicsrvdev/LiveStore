import CoreData
import Foundation

// MARK: - Bundle ID 白名单

/// Bundle ID 白名单（Phase 2 决策 4 的规则；与 Wave 3 的
/// `BundleIDValidator` 同一条规则，这里不依赖它以免跨 Wave 耦合）。
///
/// 只允许字母、数字、`.`、`-`。含 `/` 或 `..` 的 bundle ID
/// 绝不迁入新库，也不用来拼任何文件路径。
public enum BundleIDWhitelist: Sendable {
    public static let pattern = "^[A-Za-z0-9.-]+$"

    public static func isValid(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        return bundleID.range(of: pattern, options: .regularExpression) != nil
    }
}

// MARK: - 迁移报告

/// 一次 1 → 2 迁移的汇总（只计数量与布尔值，不含任何敏感内容）。
public struct LegacyMigrationReport: Sendable, Equatable {
    public var legacyStoreFound = false
    public var migratedInstalledApps = 0
    public var migratedExtensions = 0
    public var migratedSources = 0
    public var migratedStoreApps = 0
    public var migratedRefreshAttempts = 0
    public var migratedTeams = 0
    public var migratedAppIDs = 0
    /// 被跳过的旧行数（含非法 bundle ID、找不到父应用的扩展）。
    public var skippedRows = 0
    /// 明文证书是否已导入 Keychain。
    public var certificateImported = false

    public init() {}

    mutating func merge(_ other: LegacyMigrationReport) {
        legacyStoreFound = legacyStoreFound || other.legacyStoreFound
        migratedInstalledApps += other.migratedInstalledApps
        migratedExtensions += other.migratedExtensions
        migratedSources += other.migratedSources
        migratedStoreApps += other.migratedStoreApps
        migratedRefreshAttempts += other.migratedRefreshAttempts
        migratedTeams += other.migratedTeams
        migratedAppIDs += other.migratedAppIDs
        skippedRows += other.skippedRows
        certificateImported = certificateImported || other.certificateImported
    }
}

// MARK: - 阶段 A：旧库数据迁移

/// 旧库数据迁移（1 → 2 的数据阶段）。
///
/// 把 `LegacySnapshot` 的行写入新库的 v2 实体。规则：
/// - 先读后写：快照由 `LegacyStoreReader` 从旧库副本读出，本阶段只写新库；
///   旧库文件全程不写、不删；本阶段失败时新库上下文不保存，下次启动整体重试。
/// - 幂等：按唯一键 upsert（InstalledApp / StoreApp / AppID 按 bundle ID，
///   Source / Team 按 identifier，RefreshAttempt 按 identifier），重复跑
///   不产生重复行。
/// - 旧库的已装应用全部是 ID 签名安装（旧 SideStore 库只登记这一类，
///   Guest 应用登记在文件扫描里不在此库），因此迁入行的 `target` 一律为
///   `sideloaded`；新库 `bundleIdentifier` 取旧行的 `resignedBundleIdentifier`
///  （设备上的真实身份），原始包名保留在 `originalBundleIdentifier`。
/// - 非法 bundle ID 的行直接跳过并计入 `skippedRows`，不报错、不中断其余行。
public struct LegacyDataMigrator: Sendable {

    public init() {}

    /// 把快照写入给定上下文。调用方负责在自己的队列上调用（通常是
    /// `context.perform` 内），保存由 `MigrationRunner` 统一做。
    public func migrate(snapshot: LegacySnapshot, in context: NSManagedObjectContext) throws -> LegacyMigrationReport {
        var report = LegacyMigrationReport()
        report.legacyStoreFound = !snapshot.isEmpty
        guard !snapshot.isEmpty else {
            return report
        }

        var installedAppByResignedID: [String: NSManagedObject] = [:]
        for row in snapshot.installedApps {
            guard BundleIDWhitelist.isValid(row.resignedBundleIdentifier),
                  BundleIDWhitelist.isValid(row.bundleIdentifier)
            else {
                report.skippedRows += 1
                continue
            }
            let object = try upsertInstalledApp(row: row, in: context)
            installedAppByResignedID[row.resignedBundleIdentifier] = object
            report.migratedInstalledApps += 1
        }

        for row in snapshot.installedExtensions {
            guard BundleIDWhitelist.isValid(row.bundleIdentifier),
                  BundleIDWhitelist.isValid(row.resignedBundleIdentifier)
            else {
                report.skippedRows += 1
                continue
            }
            // 父应用找不到（父行被跳过或旧库里缺失）时跳过该扩展，不挂野关系。
            guard let parentResignedID = row.parentResignedBundleIdentifier,
                  let parent = installedAppByResignedID[parentResignedID]
            else {
                report.skippedRows += 1
                continue
            }
            try upsertInstalledExtension(row: row, parent: parent, parentBundleIdentifier: parentResignedID, in: context)
            report.migratedExtensions += 1
        }

        for row in snapshot.sources {
            // 源地址是必填项：旧行缺失时跳过，不建无效行。
            guard let sourceURL = row.sourceURL else {
                report.skippedRows += 1
                continue
            }
            let object = try upsert(
                entityName: "Source",
                key: "identifier",
                value: row.identifier,
                in: context
            )
            object.setValue(row.name, forKey: "name")
            object.setValue(sourceURL, forKey: "sourceURL")
            object.setValue(true, forKey: "isActive")
            report.migratedSources += 1
        }

        for row in snapshot.storeApps {
            guard BundleIDWhitelist.isValid(row.bundleIdentifier) else {
                report.skippedRows += 1
                continue
            }
            let object = try upsert(
                entityName: "StoreApp",
                key: "bundleIdentifier",
                value: row.bundleIdentifier,
                in: context
            )
            object.setValue(row.name, forKey: "name")
            object.setValue(row.version, forKey: "version")
            object.setValue(row.developerName, forKey: "developerName")
            report.migratedStoreApps += 1
        }

        for row in snapshot.refreshAttempts {
            let object = try upsert(
                entityName: "RefreshAttempt",
                key: "identifier",
                value: row.identifier,
                in: context
            )
            // 旧记录是整轮级别，无按应用的 bundle ID，迁入时留空串。
            object.setValue("", forKey: "bundleIdentifier")
            object.setValue(row.date, forKey: "date")
            object.setValue(row.isSuccess, forKey: "succeeded")
            object.setValue(row.errorDescription, forKey: "errorMessage")
            object.setValue(row.method, forKey: "method")
            report.migratedRefreshAttempts += 1
        }

        for row in snapshot.teams {
            let object = try upsert(
                entityName: "Team",
                key: "identifier",
                value: row.identifier,
                in: context
            )
            object.setValue(row.name, forKey: "name")
            report.migratedTeams += 1
        }

        for row in snapshot.appIDs {
            guard BundleIDWhitelist.isValid(row.bundleIdentifier) else {
                report.skippedRows += 1
                continue
            }
            let object: NSManagedObject
            if !row.identifier.isEmpty,
               let existing = try fetchOne(entityName: "AppID", key: "identifier", value: row.identifier, in: context) {
                object = existing
            } else {
                object = try upsert(
                    entityName: "AppID",
                    key: "bundleIdentifier",
                    value: row.bundleIdentifier,
                    in: context
                )
            }
            object.setValue(row.identifier, forKey: "identifier")
            object.setValue(row.bundleIdentifier, forKey: "bundleIdentifier")
            object.setValue(row.teamIdentifier, forKey: "teamIdentifier")
            object.setValue(row.expirationDate, forKey: "expirationDate")
            report.migratedAppIDs += 1
        }

        return report
    }

    // MARK: - 行 upsert

    private func upsertInstalledApp(row: LegacyInstalledAppRow, in context: NSManagedObjectContext) throws -> NSManagedObject {
        let object = try upsert(
            entityName: "InstalledApp",
            key: "bundleIdentifier",
            value: row.resignedBundleIdentifier,
            in: context
        )
        let isInsert = object.value(forKey: "installedDate") as? Date == nil
        object.setValue(row.resignedBundleIdentifier, forKey: "bundleIdentifier")
        object.setValue(row.bundleIdentifier, forKey: "originalBundleIdentifier")
        object.setValue(row.resignedBundleIdentifier, forKey: "resignedBundleIdentifier")
        object.setValue(row.name, forKey: "name")
        object.setValue(row.version, forKey: "version")
        object.setValue(row.buildVersion, forKey: "buildNumber")
        object.setValue(row.storeBuildVersion, forKey: "storeBuildVersion")
        object.setValue(row.installedDate, forKey: "installedDate")
        object.setValue(row.refreshedDate, forKey: "refreshedDate")
        object.setValue(row.expirationDate, forKey: "expirationDate")
        object.setValue(row.isActive, forKey: "isActive")
        // 旧库行一律是 ID 签名安装；已存在的行（先由 recordInstallation 建）
        // 保留它原有的 target，不覆盖。
        if isInsert {
            object.setValue(InstallationTarget.sideloaded.rawValue, forKey: "target")
        }
        return object
    }

    private func upsertInstalledExtension(
        row: LegacyInstalledExtensionRow,
        parent: NSManagedObject,
        parentBundleIdentifier: String,
        in context: NSManagedObjectContext
    ) throws {
        let object = try upsert(
            entityName: "InstalledExtension",
            key: "bundleIdentifier",
            value: row.resignedBundleIdentifier,
            in: context
        )
        object.setValue(row.resignedBundleIdentifier, forKey: "bundleIdentifier")
        object.setValue(row.resignedBundleIdentifier, forKey: "resignedBundleIdentifier")
        object.setValue(parentBundleIdentifier, forKey: "parentBundleIdentifier")
        object.setValue(row.name, forKey: "name")
        object.setValue(row.version, forKey: "version")
        object.setValue(row.installedDate, forKey: "installedDate")
        object.setValue(row.refreshedDate, forKey: "refreshedDate")
        object.setValue(row.expirationDate, forKey: "expirationDate")
        object.setValue(parent, forKey: "parentApp")
    }

    /// 按唯一键取行，没有则新建。调用方随后用 `setValue` 写字段。
    private func upsert(
        entityName: String,
        key: String,
        value: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        if let existing = try fetchOne(entityName: entityName, key: key, value: value, in: context) {
            return existing
        }
        return NSEntityDescription.insertNewObject(forEntityName: entityName, into: context)
    }

    private func fetchOne(
        entityName: String,
        key: String,
        value: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(format: "%K == %@", key, value)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }
}

// MARK: - 阶段 B：S2 证书迁移

/// 明文证书迁移（Phase 2 决策 6，审计 S2）。
///
/// 旧 LC 证书以明文存在 App Group suite：
/// - `LCCertificateData`：P12 原始字节（只在 App Group suite，见旧代码
///   `LCUtils.certificateData`）。
/// - `LCCertificatePassword`：密码，标准 suite 与 App Group suite 各一份
///   明文（旧代码 `LCUtils.setCertificatePassword` 双写，
///   `LCSharedUtils.certificatePassword` 读 App Group suite）。
///
/// 迁移只做一次读取 → 导入宿主 Keychain（经 `CertificateStore` 协议，
/// 只依赖协议，不依赖任何一家的实现）→ 删除两处明文副本；
/// UserDefaults 只留一个“已导入”布尔值 `LCCertificateMigrated`。
/// 明文材料绝不写入磁盘、日志或任何其他位置；导入成功前一个字节也不删。
public final class CertificateMigrator: @unchecked Sendable {

    public static let certificateDataKey = "LCCertificateData"
    public static let certificatePasswordKey = "LCCertificatePassword"
    public static let certificateTeamIdKey = "LCCertificateTeamId"
    public static let certificateImportedKey = "LCCertificateMigrated"
    /// 证书标识：Keychain 里的证书没有现成序列号可取（解析是 Wave 1/2 的
    /// SideSign 适配器职责），先用 Team ID，无 Team ID 时用固定标识；
    /// 证书服务后续可用序列号重新键入。
    public static let fallbackCertificateIdentifier = "legacy-lc-certificate"

    private let appGroupDefaults: UserDefaults?
    private let standardDefaults: UserDefaults
    private let certificateStore: CertificateStore?

    /// - Parameters:
    ///   - appGroupDefaults: App Group suite；打不开时传 nil（此时无明文可读）。
    ///   - standardDefaults: 标准 suite（只读密码的第二份副本用）。
    ///   - certificateStore: Keychain 证书存储；为 nil 时有明文证书即报错，
    ///     绝不静默跳过（依赖注入接入后由 Wave 7 传入真实实现）。
    public init(
        appGroupDefaults: UserDefaults? = UserDefaults(suiteName: Configuration.appGroupIdentifier),
        standardDefaults: UserDefaults = .standard,
        certificateStore: CertificateStore? = nil
    ) {
        self.appGroupDefaults = appGroupDefaults
        self.standardDefaults = standardDefaults
        self.certificateStore = certificateStore
    }

    /// 设备上是否存在待迁移的明文证书（供 `MigrationRunner` 判断是否需要
    /// 注册 1 → 2 步骤；只读，不删任何东西）。
    public static func hasPlaintextCertificate(
        appGroupDefaults: UserDefaults? = UserDefaults(suiteName: Configuration.appGroupIdentifier)
    ) -> Bool {
        guard let data = appGroupDefaults?.data(forKey: certificateDataKey), !data.isEmpty else {
            return false
        }
        return true
    }

    /// 执行证书迁移。
    ///
    /// - 无明文证书时是空操作；只有孤儿密码（无证书）时删掉密码副本后返回。
    /// - 有证书无密码，或有证书但未接入 `CertificateStore` 时抛出
    ///   `AppError.migration`，明文副本原样保留，下次启动重试。
    public func migrate(report: inout LegacyMigrationReport) async throws {
        guard let data = appGroupDefaults?.data(forKey: Self.certificateDataKey),
              !data.isEmpty
        else {
            // 无证书：顺手清掉可能残留的孤儿密码副本。
            removePasswordCopies()
            return
        }
        guard let password = appGroupDefaults?.string(forKey: Self.certificatePasswordKey)
                ?? standardDefaults.string(forKey: Self.certificatePasswordKey),
              !password.isEmpty
        else {
            throw AppError.migration(reason: "找到明文证书但缺少密码，无法导入 Keychain；明文副本未动")
        }
        guard let certificateStore else {
            throw AppError.migration(reason: "找到明文证书但未接入证书存储，无法导入 Keychain；明文副本未动")
        }
        let identifier = appGroupDefaults?.string(forKey: Self.certificateTeamIdKey)
            ?? Self.fallbackCertificateIdentifier
        try await certificateStore.saveCertificate(p12Data: data, password: password, identifier: identifier)

        // 只有导入成功后才删明文：删双份密码与证书数据，再记“已导入”。
        appGroupDefaults?.removeObject(forKey: Self.certificateDataKey)
        removePasswordCopies()
        appGroupDefaults?.set(true, forKey: Self.certificateImportedKey)
        report.certificateImported = true
    }

    private func removePasswordCopies() {
        appGroupDefaults?.removeObject(forKey: Self.certificatePasswordKey)
        standardDefaults.removeObject(forKey: Self.certificatePasswordKey)
    }
}

// MARK: - 阶段 C：设置键核验（场景 A，无键可迁）

/// 设置键核验（DATA_MIGRATION_PLAN 情形 A：同 bundle ID `com.livestore.app`、
/// 同 App Group `group.com.nicsrvdev.livestore`、同钥匙串组，原地安装）。
///
/// 情形 A 下两个 suite 全部原地保留，新架构的 `Configuration` 与旧代码读
/// 同一套键：
/// - 标准 suite（`UserDefaults.standard`）：SS 侧全部设置键
///   （`TunnelOverridePeerIp`、`ExcludedPeerIPs`、`isCellularRefreshSilent`、
///   `betaUdpatesTrack` 等，键名与 base 逐字一致）。
/// - App Group suite（`group.com.nicsrvdev.livestore`）：LC 侧全部设置键
///   （`LCAutoRefreshEnabled` / `LCAutoRefreshLastSuccess` /
///   `LCCertificateTeamId` / `LCCertificateUpdateDate` 等）。
///
/// 因此没有任何键需要搬运或改名——本阶段只核验 App Group suite 能打开
/// （打不开说明容器有问题，迁移应当大声失败而不是静默丢设置）。
public struct SettingsMigrationVerifier: @unchecked Sendable {

    private let appGroupDefaults: UserDefaults?

    /// - Parameter appGroupDefaults: App Group suite；测试时可注入临时 suite。
    public init(appGroupDefaults: UserDefaults? = UserDefaults(suiteName: Configuration.appGroupIdentifier)) {
        self.appGroupDefaults = appGroupDefaults
    }

    public func verify() throws {
        guard appGroupDefaults != nil else {
            throw AppError.migration(reason: "App Group suite 不可用，无法核验设置键")
        }
    }
}

// MARK: - 组合步骤：1 → 2

/// 1 → 2 组合迁移步骤：旧库数据（A）→ 明文证书上锁（B）→ 设置键核验（C），按序执行。
///
/// 为什么是一个步骤而不是三个：`MigrationRunner` 按 `toVersion` 去重并跳过
/// 已应用的步骤，三个同为 1 → 2 的步骤只有第一个会执行；三个阶段因此合在
/// 一个步骤里。任一阶段失败则整步失败、新库上下文不保存，下次启动整体
/// 重试（各阶段均为幂等：数据按唯一键 upsert，证书导入后才删明文）。
/// `isReversible` 为 false：证书阶段一旦成功会删除明文副本，不可逆
///（回滚需从 Keychain 重新导出证书或重新导入，见 DATA_MIGRATION_PLAN §6）。
public final class LegacyMigrationStep: MigrationStep, @unchecked Sendable {

    public let fromVersion = 1
    public let toVersion = 2
    public let isReversible = false

    /// 最近一次成功执行的汇总；失败时为上一次成功的值或 nil。
    public private(set) var lastReport: LegacyMigrationReport?

    private let reader: LegacyStoreReader
    private let certificateStore: CertificateStore?
    private let appGroupDefaults: UserDefaults?
    private let standardDefaults: UserDefaults

    /// - Parameters:
    ///   - reader: 旧库读取器（测试时可指向临时位置的旧库）。
    ///   - certificateStore: Keychain 证书存储；为 nil 时有明文证书即报错。
    ///   - appGroupDefaults: App Group suite（证书与设置核验共用）。
    ///   - standardDefaults: 标准 suite（证书密码的第二份副本用）。
    public init(
        reader: LegacyStoreReader = LegacyStoreReader(),
        certificateStore: CertificateStore? = nil,
        appGroupDefaults: UserDefaults? = UserDefaults(suiteName: Configuration.appGroupIdentifier),
        standardDefaults: UserDefaults = .standard
    ) {
        self.reader = reader
        self.certificateStore = certificateStore
        self.appGroupDefaults = appGroupDefaults
        self.standardDefaults = standardDefaults
    }

    public func migrate(in context: NSManagedObjectContext) async throws {
        // 先读后写：快照在新库上下文的队列之外读出，再进队列写新库。
        let snapshot = try reader.readSnapshot()
        var report = LegacyMigrationReport()
        report.legacyStoreFound = !snapshot.isEmpty
        if !snapshot.isEmpty {
            let dataReport = try await context.perform {
                try LegacyDataMigrator().migrate(snapshot: snapshot, in: context)
            }
            report.merge(dataReport)
        }

        var certReport = LegacyMigrationReport()
        try await CertificateMigrator(
            appGroupDefaults: appGroupDefaults,
            standardDefaults: standardDefaults,
            certificateStore: certificateStore
        ).migrate(report: &certReport)
        report.certificateImported = certReport.certificateImported

        try SettingsMigrationVerifier(appGroupDefaults: appGroupDefaults).verify()

        lastReport = report
    }
}

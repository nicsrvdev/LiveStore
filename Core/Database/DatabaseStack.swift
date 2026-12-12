import CoreData
import Foundation

/// Core Data 栈：`NSPersistentContainer` 的薄包装。
///
/// 选型：Core Data——SS 已用 Core Data
///（`AltStore.xcdatamodeld`，19 个实体），沿用同一套模型设计与演进路线。
///
/// 存储位置：App Group 容器内 `Database/LiveStore.sqlite`，与 base 的
/// `Database/SideStore.sqlite` 同目录（DATA_MIGRATION_PLAN §2.9，该计划已
/// 按 D-12 作废，仅留档）。注意：这是新库，不复用旧库文件，也不读旧库——
/// D-12 取消数据迁移，新 App 从空库启动，用户重新配置。
/// 无 App Group 时拒绝建库、不回落到沙盒私库（与 base `PersistentContainer`
/// 的 `missingAppGroup` 行为一致），调用方必须处理该错误。
public final class DatabaseStack: @unchecked Sendable {

    public static let modelName = "LiveStore"
    public static let storeFileName = "LiveStore.sqlite"
    public static let appGroupIdentifier = Configuration.appGroupIdentifier

    public let container: NSPersistentContainer

    /// 磁盘 store 的完整 URL；内存模式（单元测试）下为 nil。
    public let storeURL: URL?

    /// 附在抛错描述后的解析诊断（group / entitlements / 容器
    /// 路径与可写性）：横幅第二行原样显示，截图即可区分失败点
    /// 是 group 解析、容器不可写，还是与 group 无关的打开失败。
    private static var diagnosticSuffix: String {
        " [\(Configuration.appGroupDiagnostic)]"
    }

    /// 错误域 + 码 + 描述（及一层 underlying）：只报
    /// localizedDescription 时截图无法定案（如 NSCocoaErrorDomain
    /// 513 权限与 134060 迁移失败文案相近、处置完全不同）。
    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        var text = "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " (underlying: \(underlying.domain) \(underlying.code): "
                + "\(underlying.localizedDescription))"
        }
        return text
    }

    /// - Parameter inMemory: 为 true 时用内存 store（单元测试专用，不落盘）。
    public init(inMemory: Bool = false) throws {
        container = NSPersistentContainer(name: Self.modelName)

        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
            storeURL = nil
        } else {
            guard let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
            ) else {
                throw AppError.storage(
                    reason: LocalizedText.string("core.error.appGroupUnavailable", Self.appGroupIdentifier)
                        + Self.diagnosticSuffix
                )
            }
            let databaseDirectory = groupURL.appendingPathComponent("Database", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: databaseDirectory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw AppError.storage(
                    reason: LocalizedText.string(
                        "database.error.createDirectoryFailed", Self.describe(error)
                    ) + Self.diagnosticSuffix
                )
            }
            let url = databaseDirectory.appendingPathComponent(Self.storeFileName)
            storeURL = url
            let description = NSPersistentStoreDescription(url: url)
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
            container.persistentStoreDescriptions = [description]
        }

        var loadError: Error?
        container.loadPersistentStores { _, error in
            loadError = error
        }
        if let loadError {
            throw AppError.storage(
                reason: LocalizedText.string(
                    "database.error.openFailed", Self.describe(loadError)
                ) + Self.diagnosticSuffix
                + (storeURL.map { " store=\($0.path)" } ?? "")
            )
        }
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    /// 后台写上下文（MigrationRunner 与各模块的写操作都走它，不直接写 viewContext）。
    public func newBackgroundContext() -> NSManagedObjectContext {
        container.newBackgroundContext()
    }

    /// 落盘一条安装记录（管线 `record` 阶段，Wave 4 调用）。
    ///
    /// 按 `bundleIdentifier` 幂等 upsert：已存在则刷新 `refreshedDate`
    ///（与描述文件过期日、`target`，及记录携带的名称 / 版本 / 图标），
    /// 不产生重复行；不存在则新建一行。记录未携带名称时新建行
    /// `name` 回退 bundleIdentifier、`version` 回退空串；已存在行
    /// 不被空值覆盖。`isHidden` 不在此处改动（重装不取消隐藏）。
    /// 非法 bundle ID 直接拒绝，不落盘。
    public func recordInstallation(_ record: InstallationRecord) async throws {
        try BundleIDValidator.validate(record.bundleIdentifier)
        let context = newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", record.bundleIdentifier)
            request.fetchLimit = 1
            let existing = try context.fetch(request).first
            let appObject: NSManagedObject
            if let existing {
                appObject = existing
                existing.setValue(record.installedAt, forKey: "refreshedDate")
                existing.setValue(record.target.rawValue, forKey: "target")
                if let expiry = record.profileExpirationDate {
                    existing.setValue(expiry, forKey: "expirationDate")
                }
                if let appName = record.appName, !appName.isEmpty {
                    existing.setValue(appName, forKey: "name")
                }
                if let appVersion = record.appVersion, !appVersion.isEmpty {
                    existing.setValue(appVersion, forKey: "version")
                }
                if let build = record.appBuildVersion, !build.isEmpty {
                    existing.setValue(build, forKey: "buildNumber")
                }
                if let iconData = record.iconData {
                    existing.setValue(iconData, forKey: "iconData")
                }
            } else {
                let object = NSEntityDescription.insertNewObject(forEntityName: "InstalledApp", into: context)
                appObject = object
                object.setValue(record.bundleIdentifier, forKey: "bundleIdentifier")
                object.setValue(record.appName ?? record.bundleIdentifier, forKey: "name")
                object.setValue(record.appVersion ?? "", forKey: "version")
                object.setValue(record.appBuildVersion, forKey: "buildNumber")
                object.setValue(record.installedAt, forKey: "installedDate")
                object.setValue(record.installedAt, forKey: "refreshedDate")
                object.setValue(record.target.rawValue, forKey: "target")
                object.setValue(true, forKey: "isActive")
                object.setValue(false, forKey: "isHidden")
                if let expiry = record.profileExpirationDate {
                    object.setValue(expiry, forKey: "expirationDate")
                }
                if let iconData = record.iconData {
                    object.setValue(iconData, forKey: "iconData")
                }
            }
            // 扩展行同步：记录携带扩展列表时以本次为准
            // （重装增删扩展随之增删），nil 时不动已有行
            // （宿主自条目等无元数据路径）。刷新管线靠
            // 扩展行拿扩展 ID 续签单独注册的扩展 profile。
            if let extensionIDs = record.extensionBundleIdentifiers {
                try Self.syncExtensionRows(
                    appObject: appObject,
                    parentBundleIdentifier: record.bundleIdentifier,
                    extensionBundleIdentifiers: extensionIDs,
                    installedAt: record.installedAt,
                    profileExpirationDate: record.profileExpirationDate,
                    context: context
                )
            }
            try context.save()
        }
    }

    /// 把一个应用的 InstalledExtension 行同步成给定集合。
    ///
    /// 非法 / 与父 ID 相同 / 重复的扩展 ID 跳过（不拖垮
    /// 整条安装记录）；已存在行按 bundleIdentifier 复用
    /// （实体唯一约束），父应用变更时重新挂靠。
    private static func syncExtensionRows(
        appObject: NSManagedObject,
        parentBundleIdentifier: String,
        extensionBundleIdentifiers: [String],
        installedAt: Date,
        profileExpirationDate: Date?,
        context: NSManagedObjectContext
    ) throws {
        var desired: [String] = []
        for identifier in extensionBundleIdentifiers {
            guard identifier != parentBundleIdentifier,
                  !desired.contains(identifier),
                  (try? BundleIDValidator.validate(identifier)) != nil
            else { continue }
            desired.append(identifier)
        }
        let existing = (appObject.value(forKey: "appExtensions")
            as? Set<NSManagedObject>) ?? []
        for row in existing {
            let identifier = row.value(forKey: "bundleIdentifier") as? String
            if identifier == nil || !desired.contains(identifier!) {
                context.delete(row)
            }
        }
        let keptIDs = Set(existing.compactMap {
            $0.value(forKey: "bundleIdentifier") as? String
        }.filter { desired.contains($0) })
        for identifier in desired where !keptIDs.contains(identifier) {
            let request = NSFetchRequest<NSManagedObject>(
                entityName: "InstalledExtension"
            )
            request.predicate = NSPredicate(
                format: "%K == %@", "bundleIdentifier", identifier
            )
            request.fetchLimit = 1
            let row = try context.fetch(request).first
                ?? NSEntityDescription.insertNewObject(
                    forEntityName: "InstalledExtension", into: context
                )
            row.setValue(identifier, forKey: "bundleIdentifier")
            row.setValue(parentBundleIdentifier, forKey: "parentBundleIdentifier")
            if row.value(forKey: "name") == nil {
                row.setValue(identifier, forKey: "name")
            }
            if row.value(forKey: "installedDate") == nil {
                row.setValue(installedAt, forKey: "installedDate")
            }
            row.setValue(installedAt, forKey: "refreshedDate")
            if let profileExpirationDate {
                row.setValue(profileExpirationDate, forKey: "expirationDate")
            }
            row.setValue(appObject, forKey: "parentApp")
        }
    }
}

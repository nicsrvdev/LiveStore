import CoreData
import Foundation

/// Core Data 栈：`NSPersistentContainer` 的薄包装。
///
/// 选型（见 `docs/ARCHITECTURE.md` §数据库选型）：Core Data——SS 已用 Core Data
///（`AltStore.xcdatamodeld`，19 个实体），沿用它迁移成本最低。
///
/// 存储位置：App Group 容器内 `Database/LiveStore.sqlite`，与 base 的
/// `Database/SideStore.sqlite` 同目录（DATA_MIGRATION_PLAN §2.9）。
/// 注意：这是新库，不是直接复用旧库文件——Phase 2 的 `MigrationRunner` 负责
/// 把旧库（`SideStore.sqlite`）的数据迁入新库；本阶段只建空库，不迁真实数据。
/// 无 App Group 时拒绝建库、不回落到沙盒私库（与 base `PersistentContainer`
/// 的 `missingAppGroup` 行为一致），调用方必须处理该错误。
public final class DatabaseStack: @unchecked Sendable {

    public static let modelName = "LiveStore"
    public static let storeFileName = "LiveStore.sqlite"
    public static let appGroupIdentifier = Configuration.appGroupIdentifier

    public let container: NSPersistentContainer

    /// 磁盘 store 的完整 URL；内存模式（单元测试）下为 nil。
    public let storeURL: URL?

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
                    reason: "App Group 容器不可用：\(Self.appGroupIdentifier)"
                )
            }
            let databaseDirectory = groupURL.appendingPathComponent("Database", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: databaseDirectory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw AppError.storage(reason: "无法创建数据库目录：\(error.localizedDescription)")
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
            throw AppError.storage(reason: "无法打开数据库：\(loadError.localizedDescription)")
        }
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    /// 后台写上下文（MigrationRunner 与各模块的写操作都走它，不直接写 viewContext）。
    public func newBackgroundContext() -> NSManagedObjectContext {
        container.newBackgroundContext()
    }

    /// 落盘一条安装记录（管线 `record` 阶段，Wave 4 调用）。
    ///
    /// 按 `bundleIdentifier` 幂等 upsert：已存在则只刷新 `refreshedDate`
    ///（与证书过期日、`target`），不产生重复行；不存在则新建一行。
    /// `InstallationRecord` 不带应用名与版本号，新建行的 `name` 暂用
    /// bundleIdentifier，`version` 暂为空串，后续由元数据回填。
    /// 非法 bundle ID 直接拒绝，不落盘。
    public func recordInstallation(_ record: InstallationRecord) async throws {
        guard BundleIDWhitelist.isValid(record.bundleIdentifier) else {
            throw AppError.validation(reason: "非法的 bundleIdentifier：\(record.bundleIdentifier)")
        }
        let context = newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", record.bundleIdentifier)
            request.fetchLimit = 1
            let existing = try context.fetch(request).first
            if let existing {
                existing.setValue(record.installedAt, forKey: "refreshedDate")
                existing.setValue(record.target.rawValue, forKey: "target")
                if let expiry = record.certificateExpiryDate {
                    existing.setValue(expiry, forKey: "expirationDate")
                }
            } else {
                let object = NSEntityDescription.insertNewObject(forEntityName: "InstalledApp", into: context)
                object.setValue(record.bundleIdentifier, forKey: "bundleIdentifier")
                object.setValue(record.bundleIdentifier, forKey: "name")
                object.setValue("", forKey: "version")
                object.setValue(record.installedAt, forKey: "installedDate")
                object.setValue(record.installedAt, forKey: "refreshedDate")
                object.setValue(record.target.rawValue, forKey: "target")
                object.setValue(true, forKey: "isActive")
                if let expiry = record.certificateExpiryDate {
                    object.setValue(expiry, forKey: "expirationDate")
                }
            }
            try context.save()
        }
    }
}

import CoreData
import Foundation

/// 一次数据迁移的步骤协议。
///
/// 约定：步骤按版本号顺序执行；每个步骤只负责自己的版本区间；
/// `isReversible` 标记该步骤是否可回滚（不可回滚的步骤在执行前必须由
/// 调用方确认，`MigrationRunner` 只记录标记，不自动回滚数据）。
///
/// 步骤是异步的：需要访问 Core Data 上下文的阶段用 `context.perform`
/// 自行进队列；需要异步服务（如 Keychain 导入）在队列外做。
/// 保存仍由 `MigrationRunner` 统一做，不要在步骤里 `save()`——某阶段
/// 失败时上下文不保存，下次启动整体重试。
public protocol MigrationStep: Sendable {

    /// 起始版本号（执行前数据库的版本）。
    var fromVersion: Int { get }

    /// 目标版本号（执行后数据库的版本，也是 `MigrationRecord` 里记录的版本）。
    var toVersion: Int { get }

    /// 是否可回滚。
    var isReversible: Bool { get }

    /// 在给定上下文里执行迁移。由 `MigrationRunner` 调用；不要在这里 `save()`——
    /// 保存由 `MigrationRunner` 统一做。
    func migrate(in context: NSManagedObjectContext) async throws
}

/// 1 → 1 空步骤：Phase 1 的占位步骤，不迁移任何真实数据，只验证 runner
/// 的“执行 → 记录 → 跳过已应用”闭环。D-12：不做旧数据迁移，不再增加
/// 旧库搬运步骤；新 App 从空库启动，用户重新配置。
public struct IdentityMigrationStep: MigrationStep {

    public let fromVersion = 1
    public let toVersion = 1
    public let isReversible = true

    public init() {}

    public func migrate(in context: NSManagedObjectContext) async throws {
        // 空步骤：无数据要搬运。
    }
}

/// 1 → 2 空步骤：只把版本账本推进到 `currentVersion`（= 2，当前模型版本）。
///
/// schema 升级本身由 Core Data 轻量迁移处理（`DatabaseStack` 的
/// `shouldMigrateStoreAutomatically` / `shouldInferMappingModelAutomatically`），
/// 本步骤不搬运任何数据，只记录“v2 模型已生效”，让账本与 `currentVersion`
/// 一致。新增模型版本时同步加一个同款空步骤，不要让账本落后。
public struct ModelVersion2Step: MigrationStep {

    public let fromVersion = 1
    public let toVersion = 2
    public let isReversible = true

    public init() {}

    public func migrate(in context: NSManagedObjectContext) async throws {
        // 空步骤：schema 由 Core Data 轻量迁移处理，只记账本。
    }
}

/// 迁移执行器：按版本号顺序执行未应用的步骤，并在 `MigrationRecord` 实体里
/// 记录已应用的版本；已应用的步骤再次运行时会被跳过。
///
/// 失败语义：某一步抛错即整体失败，已完成的步骤不回滚（除非该步骤声明
/// `isReversible` 且调用方另行实现回滚）；失败信息以 `AppError.migration` 抛出。
public final class MigrationRunner: Sendable {

    /// 当前模型版本，也是版本账本的目标：默认步骤必须走到该版本
    ///（新鲜安装首次运行应用 [1, 2]）。新增模型版本时同步加一个空步骤
    ///（schema 由 Core Data 轻量迁移处理），不要让账本落后。
    public static let currentVersion = 2

    private let stack: DatabaseStack
    private let steps: [MigrationStep]

    /// - Parameters:
    ///   - stack: 数据库栈。
    ///   - steps: 要执行的步骤。
    public init(stack: DatabaseStack, steps: [MigrationStep]) {
        self.stack = stack
        self.steps = steps.sorted {
            ($0.fromVersion, $0.toVersion) < ($1.fromVersion, $1.toVersion)
        }
    }

    /// 使用默认步骤的便捷初始化（`defaultSteps()`）。
    ///
    /// 注意：不能把 `Self.defaultSteps()` 写成默认参数——Swift 不允许在默认
    /// 参数表达式里引用 covariant `Self`，编译会报
    /// "covariant 'Self' type cannot be referenced from a default argument
    /// expression"。因此默认步骤在这里的 init 体内求值。
    public convenience init(stack: DatabaseStack) {
        self.init(stack: stack, steps: Self.defaultSteps())
    }

    /// 默认步骤：1 → 1 占位步骤 + 1 → 2 账本步骤。D-12：不做旧数据迁移，不再追加
    /// 旧库搬运步骤；共享测试 `testMigrationRunnerAppliesDefaultStepsOnce`
    /// 冻结了默认行为（全新安装首次运行应用 [1, 2]，与 `currentVersion` 一致）。
    public static func defaultSteps() -> [MigrationStep] {
        [IdentityMigrationStep(), ModelVersion2Step()]
    }

    /// 已应用的版本号列表（升序）。
    public func appliedVersions() throws -> [Int] {
        let context = stack.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "MigrationRecord")
        let records = try context.fetch(request)
        return records
            .compactMap { $0.value(forKey: "version") as? String }
            .compactMap(Int.init)
            .sorted()
    }

    /// 执行所有未应用的步骤，返回本次新应用的版本号列表。
    /// 幂等：重复调用时已应用的步骤会被跳过，返回空数组。
    @discardableResult
    public func runIfNeeded() async throws -> [Int] {
        let applied = try appliedVersions()
        var newlyApplied: [Int] = []
        for step in steps where !applied.contains(step.toVersion) {
            let context = stack.newBackgroundContext()
            do {
                // 步骤自行管理上下文队列与异步服务；这里只负责记录与保存。
                // 步骤失败时上下文不保存，下次启动整体重试。
                try await step.migrate(in: context)
                try await context.perform {
                    let record = NSEntityDescription.insertNewObject(
                        forEntityName: "MigrationRecord",
                        into: context
                    )
                    record.setValue(String(step.toVersion), forKey: "version")
                    record.setValue(Date(), forKey: "appliedAt")
                    try context.save()
                }
            } catch {
                throw AppError.migration(
                    reason: LocalizedText.string("migration.error.stepFailed", step.fromVersion, step.toVersion, error.localizedDescription)
                )
            }
            newlyApplied.append(step.toVersion)
        }
        return newlyApplied
    }
}

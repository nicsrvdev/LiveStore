import Foundation

/// 启动数据初始化：把“建库 → 跑版本步骤 → 建运行时目录”串成显性启动序列
///（D-16，P1-3 + P1-4，方案 A）。
///
/// - 数据库版本账本：`migrationRunner.runIfNeeded()`；首次启动应用默认步骤
///   并记录版本账本（新鲜安装应用 [1, 2]，与 `MigrationRunner.currentVersion` 一致）。
/// - 运行时目录：`runtimePaths.ensureAppGroupPaths()`；首次启动创建 App Group
///   运行时目录（客人包 / 容器数据 / Tweak 目录）。
/// - 失败只记日志、不阻塞启动：步骤失败时上下文不保存，下次启动整体重试
///   （`MigrationRunner` 的失败语义）；目录创建失败同样下次启动重试。
///   `ContainerServiceImpl` 的按需建目录行为保持不变。
public struct StartupInitializer: Sendable {

    public let migrationRunner: MigrationRunner?
    public let runtimePaths: RuntimePaths
    public let logger: UnifiedLogger

    public init(
        migrationRunner: MigrationRunner?,
        runtimePaths: RuntimePaths,
        logger: UnifiedLogger = .shared
    ) {
        self.migrationRunner = migrationRunner
        self.runtimePaths = runtimePaths
        self.logger = logger
    }

    /// 执行启动初始化；返回本次新应用的版本号列表。
    ///
    /// 数据库不可用（`migrationRunner` 为 nil）时跳过版本步骤，只建目录。
    @discardableResult
    public func run() async -> [Int] {
        // App Group 判别信息每次启动记一条 info：解析到的 group、
        // 实际签名 entitlements 的 application-groups 列表、容器
        // 路径与可写性（`Configuration.appGroupDiagnostic` 全文）。
        // 此前该诊断串只附在 DatabaseStack 抛错后，数据库正常时
        // 启动日志与诊断页都看不到，宿主签名到底有没有
        // application-groups 无从判别（客人 GestaltX 弹窗排查）。
        // 不含凭据；info 级别经 UnifiedLogger 以 notice 落盘，
        // 错误日志页可读。
        logger.info(
            "App Group 诊断：\(Configuration.appGroupDiagnostic)",
            category: .core
        )
        var applied: [Int] = []
        if let migrationRunner {
            do {
                applied = try await migrationRunner.runIfNeeded()
                if !applied.isEmpty {
                    logger.info("启动数据初始化：应用版本步骤 \(applied)", category: .migration)
                }
            } catch {
                logger.error("启动数据初始化失败：\(error.localizedDescription)，下次启动重试", category: .migration)
            }
        }
        do {
            try runtimePaths.ensureAppGroupPaths()
        } catch {
            logger.error("创建运行时目录失败：\(error.localizedDescription)，下次启动重试", category: .runtime)
        }
        return applied
    }
}

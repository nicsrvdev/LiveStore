import Foundation

/// 依赖注入容器：协议 → 实现的唯一组装点。
///
/// 规则（见 `docs/ARCHITECTURE.md` §依赖方向）：
/// - App 只依赖 Core + 各模块协议，通过本容器解析具体实现；
/// - Core 不引用任何 Features / Services / Network / Runtime / Signing /
///   Automation 类型；
/// - 新增模块时先在对应模块定义协议，再到这里注册实现，不得在视图或
///   业务代码里直接 `init` 具体服务类。
///
/// 本容器是 `@MainActor` 隔离的 `ObservableObject`，由 `LiveStoreApp` 以
/// `@StateObject` 持有；各服务的创建都在主 actor 上完成。
@MainActor
public final class DependencyContainer: ObservableObject {

    public let appState: AppState
    public let eventBus: EventBus
    public let taskManager: any TaskManager
    public let configuration: Configuration
    public let logger: UnifiedLogger
    public let router: AppRouter
    public let automationService: any AutomationService

    /// 数据库栈。App Group 不可用时为 nil（启动日志会记录失败原因）；
    /// Phase 2 必须在 UI 上显性提示数据库不可用，不得静默降级。
    public let databaseStack: DatabaseStack?

    /// 迁移执行器；`databaseStack` 为 nil 时同样为 nil。
    public let migrationRunner: MigrationRunner?

    /// 默认组装：全部用 Phase 1 的实现。
    /// `automationService` 目前是 `NoopAutomationService` 占位；
    /// Phase 2 替换点见 `App/Navigation/NoopAutomationService.swift`。
    public static func makeDefault() -> DependencyContainer {
        let logger = UnifiedLogger.shared
        let eventBus = EventBus()
        let taskManager: any TaskManager = InMemoryTaskManager()
        let configuration = Configuration()
        let automationService: any AutomationService = NoopAutomationService()
        let router = AppRouter(automationService: automationService)

        var databaseStack: DatabaseStack?
        do {
            databaseStack = try DatabaseStack()
        } catch {
            logger.error("数据库初始化失败：\(error.localizedDescription)", category: .database)
            databaseStack = nil
        }
        let migrationRunner = databaseStack.map { MigrationRunner(stack: $0) }

        return DependencyContainer(
            appState: AppState(),
            eventBus: eventBus,
            taskManager: taskManager,
            configuration: configuration,
            logger: logger,
            router: router,
            automationService: automationService,
            databaseStack: databaseStack,
            migrationRunner: migrationRunner
        )
    }

    public init(
        appState: AppState,
        eventBus: EventBus,
        taskManager: any TaskManager,
        configuration: Configuration,
        logger: UnifiedLogger,
        router: AppRouter,
        automationService: any AutomationService,
        databaseStack: DatabaseStack?,
        migrationRunner: MigrationRunner?
    ) {
        self.appState = appState
        self.eventBus = eventBus
        self.taskManager = taskManager
        self.configuration = configuration
        self.logger = logger
        self.router = router
        self.automationService = automationService
        self.databaseStack = databaseStack
        self.migrationRunner = migrationRunner
    }
}

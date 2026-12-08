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
    /// UI 上由 `ContentRootView` 显性提示数据库不可用，不得静默降级。
    public let databaseStack: DatabaseStack?

    /// 迁移执行器；`databaseStack` 为 nil 时同样为 nil。
    public let migrationRunner: MigrationRunner?

    /// 启动数据初始化（D-16，P1-3 + P1-4）：显性启动序列——跑版本步骤 +
    /// 建运行时目录；由 `LiveStoreApp` 在启动入口分支之前调用。
    public let startupInitializer: StartupInitializer

    /// 证书服务（Keychain-only 存储 + SideSign 解析 + 门户操作）。
    public let certificateService: any CertificateService

    /// 签名引擎（证书服务 + SideSign 适配器）。
    public let signingEngine: any SigningEngine

    /// 安装服务；数据库不可用时为 nil（安装管线需落盘安装记录），
    /// 各视图按 nil 显示门控空态，不做假安装。
    public let installationService: (any InstallationService)?

    /// IPA 解析服务。
    public let ipaService: any IPAService

    /// 容器服务（多容器 CRUD / 数据隔离）。
    public let containerService: any ContainerService

    /// 容器运行时服务（Guest 启动 / 退出 / 列表）。
    public let runtimeService: any RuntimeService

    /// 多任务服务（窗口模式 / 舞台注册 / 风扇状态机）。
    public let multitaskService: any MultitaskService

    /// JIT 服务（启用方式选择 / 状态检查）。
    public let jitService: any JITService

    /// 下载记录库（`LCDownloadStore` 单例；后台会话的完成回调也走它，
    /// 只能有一份内存中的记录表）。
    public let downloadStore: LCDownloadStore

    /// 下载引擎（后台会话 + 源内安装状态）。
    public let downloadHelper: DownloadHelper

    /// 宿主保活（静默音频 + 后台任务 + 看门狗；单例，与
    /// `MultitaskManager` 调用的同一实例）。
    public let keepAlive: CZFHostKeepAlive

    /// 运行时管理 Store（快照 + 动作委托 + 启动入口分支）。
    public let runtimeManagerStore: any RuntimeManagerStore

    /// 回环 Provider（minimuxer 适配，Phase 4）。
    public let loopbackProvider: MinimuxerLoopbackProvider

    /// 回环 Provider 管理器（单回环 Provider，Phase 4）。
    public let loopbackProviderManager: any LoopbackProviderManager

    /// 健康检查服务（四核 verdict，Phase 4）。
    public let healthCheckService: any HealthCheckService

    /// 网络中心 Store（快照 + 动作委托，Phase 4）。
    public let networkCenterStore: any NetworkCenterStore

    /// 回环配置页 ViewModel（最小可用配置入口，Phase 4）。
    public let loopbackConfigViewModel: LoopbackConfigViewModel

    /// 默认组装：Phase 2 的真实实现。
    ///
    /// 尚未接线的部分（诚实说明，不填占位）：
    /// - `RefreshService` 尚无实现（Phase 5 范围）：自动化与各视图的刷新
    ///   依赖为 nil，对应动作明确抛“服务尚未接线”，不做假刷新；
    /// - 门户会话提供方为 nil：生成 / 吊销证书等门户操作在未登录时以
    ///   “未登录 Apple 开发者账号”失败，不伪造会话。
    /// 已接线（Phase 4）：回环 Provider / 健康检查 / 网络中心 Store /
    /// 回环配置 ViewModel；安装服务与自动化服务的设备步走真实 Provider。
    /// 配对文件存储尚未接入：minimuxer core 启动（需配对文件）留待配对
    /// 流程，`connect()` 只绑定配置 + 启动网络观察。
    public static func makeDefault() -> DependencyContainer {
        let logger = UnifiedLogger.shared
        let eventBus = EventBus()
        let appState = AppState()
        let configuration = Configuration()

        // 任务管理器：优先持久化；App Group 不可用时回落内存实现并记日志
        //（与数据库栈同款策略；内存回落只影响重启恢复，不伪装成功）。
        let taskManager: any TaskManager
        do {
            taskManager = try PersistentTaskManager()
        } catch {
            logger.error("任务持久化不可用（\(error.localizedDescription)），回落内存任务。", category: .core)
            taskManager = InMemoryTaskManager()
        }

        var databaseStack: DatabaseStack?
        do {
            databaseStack = try DatabaseStack()
        } catch {
            logger.error("数据库初始化失败：\(error.localizedDescription)", category: .database)
            databaseStack = nil
        }
        let migrationRunner = databaseStack.map { MigrationRunner(stack: $0) }

        // 网络图（Phase 4，D-17）：回环 Provider → 健康检查 → 管理器 →
        // 网络中心 Store → 回环配置 ViewModel。端点一律从 Configuration 读。
        let loopbackProvider = MinimuxerLoopbackProvider(configuration: configuration)
        let healthCheckService = MinimuxerHealthCheckService(
            provider: loopbackProvider,
            configuration: configuration
        )
        let loopbackProviderManager: any LoopbackProviderManager =
            MinimuxerLoopbackProviderManager(provider: loopbackProvider, taskManager: taskManager)
        let networkCenterStore: any NetworkCenterStore = NetworkCenterStoreImpl(
            provider: loopbackProvider,
            healthService: healthCheckService
        )
        let loopbackConfigViewModel = LoopbackConfigViewModel(store: networkCenterStore)

        // 签名 / 安装服务图。证书只走宿主 Keychain（Phase 2 决策 6）：
        // `KeychainCertificateStore` 默认不设访问组，条目落入宿主专属组。
        let certificateStore = KeychainCertificateStore()
        let sideSignAdapter = SideSignAdapterImpl(store: certificateStore, configuration: configuration)
        let certificateService: any CertificateService = CertificateServiceImpl(
            store: certificateStore,
            adapter: sideSignAdapter,
            configuration: configuration
        )
        let signingEngine: any SigningEngine = SigningEngineImpl(
            certificateService: certificateService,
            adapter: sideSignAdapter
        )
        // Wave L (L3): the ObjC guest model (`LCAppInfo`) signs through
        // this bridge — it forwards to the Phase 2 SPI with the active
        // certificate, never touching plaintext certificate data (D-10).
        GuestSigningBridge.shared = GuestSigningBridge(
            adapter: sideSignAdapter,
            certificateService: certificateService
        )
        let ipaService: any IPAService = IPAServiceImpl()
        let installationService: (any InstallationService)? = databaseStack.map { stack in
            InstallationServiceImpl(
                ipaService: ipaService,
                signingEngine: signingEngine,
                certificateService: certificateService,
                database: stack,
                taskManager: taskManager,
                networkProvider: loopbackProvider
            )
        }

        // 运行时服务图（Phase 3）：容器 / 多任务 / JIT / 运行时 / 下载 /
        // 保活 / 运行时管理 Store。Wave L（L1）后经典启动是真实的：
        // `RuntimeServiceImpl` 经 `LCSharedUtils` 重启动进程，C 入口
        // `LiveStoreRunGuestIfSelected` 在下次启动时跑访客（见
        // `Runtime/RuntimeServiceImpl.swift`）；多任务舞台路径仍等 L2。
        let paths = RuntimePaths.standard
        let startupInitializer = StartupInitializer(
            migrationRunner: migrationRunner,
            runtimePaths: paths,
            logger: logger
        )
        let containerService: any ContainerService = ContainerServiceImpl(paths: paths)
        let multitaskServiceImpl = MultitaskServiceImpl(configuration: configuration, paths: paths)
        let multitaskService: any MultitaskService = multitaskServiceImpl
        // JIT LC 变体（L3 block (f)）：工具客人在本 App 自己的多任务
        // 舞台里启动，enable-jit URL 经 launchAppUrlScheme 递过去。
        let jitService: any JITService = JITServiceImpl(
            configuration: configuration,
            paths: paths,
            toolGuestLauncher: { toolBundleID, enableJITURLString in
                try await multitaskServiceImpl.openAppOnStage(
                    bundleID: toolBundleID, launchURLScheme: enableJITURLString
                )
            }
        )
        let runtimeService: any RuntimeService = RuntimeServiceImpl(
            paths: paths,
            signingEngine: signingEngine,
            multitaskService: multitaskService,
            jitService: jitService
        )
        let downloadStore = LCDownloadStore.shared
        let downloadHelper = DownloadHelper(store: downloadStore)
        let keepAlive = CZFHostKeepAlive.shared
        let runtimeManagerStore: any RuntimeManagerStore = RuntimeManagerStoreImpl(
            runtimeService: runtimeService,
            multitaskService: multitaskService,
            jitService: jitService,
            paths: paths,
            appState: appState
        )

        // 自动化：真实分发；刷新服务尚无实现（Phase 5），传 nil。
        let automation = LiveStoreAutomationService(
            refreshService: nil,
            installationService: installationService,
            certificateService: certificateService,
            networkProvider: loopbackProvider,
            database: databaseStack,
            appState: appState,
            logger: logger
        )
        let router = AppRouter(automationService: automation)
        // 深链导航回调：自动化只描述“去哪”，实际跳转由路由层执行。
        // 弱引用路由器：路由器持有自动化服务，强引用会成环。
        automation.setNavigator { [weak router] destination in
            Task { @MainActor [weak router] in
                router?.navigate(to: destination.route)
            }
        }

        return DependencyContainer(
            appState: appState,
            eventBus: eventBus,
            taskManager: taskManager,
            configuration: configuration,
            logger: logger,
            router: router,
            automationService: automation,
            databaseStack: databaseStack,
            migrationRunner: migrationRunner,
            startupInitializer: startupInitializer,
            certificateService: certificateService,
            signingEngine: signingEngine,
            installationService: installationService,
            ipaService: ipaService,
            containerService: containerService,
            runtimeService: runtimeService,
            multitaskService: multitaskService,
            jitService: jitService,
            downloadStore: downloadStore,
            downloadHelper: downloadHelper,
            keepAlive: keepAlive,
            runtimeManagerStore: runtimeManagerStore,
            loopbackProvider: loopbackProvider,
            loopbackProviderManager: loopbackProviderManager,
            healthCheckService: healthCheckService,
            networkCenterStore: networkCenterStore,
            loopbackConfigViewModel: loopbackConfigViewModel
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
        migrationRunner: MigrationRunner?,
        startupInitializer: StartupInitializer,
        certificateService: any CertificateService,
        signingEngine: any SigningEngine,
        installationService: (any InstallationService)?,
        ipaService: any IPAService,
        containerService: any ContainerService,
        runtimeService: any RuntimeService,
        multitaskService: any MultitaskService,
        jitService: any JITService,
        downloadStore: LCDownloadStore,
        downloadHelper: DownloadHelper,
        keepAlive: CZFHostKeepAlive,
        runtimeManagerStore: any RuntimeManagerStore,
        loopbackProvider: MinimuxerLoopbackProvider,
        loopbackProviderManager: any LoopbackProviderManager,
        healthCheckService: any HealthCheckService,
        networkCenterStore: any NetworkCenterStore,
        loopbackConfigViewModel: LoopbackConfigViewModel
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
        self.startupInitializer = startupInitializer
        self.certificateService = certificateService
        self.signingEngine = signingEngine
        self.installationService = installationService
        self.ipaService = ipaService
        self.containerService = containerService
        self.runtimeService = runtimeService
        self.multitaskService = multitaskService
        self.jitService = jitService
        self.downloadStore = downloadStore
        self.downloadHelper = downloadHelper
        self.keepAlive = keepAlive
        self.runtimeManagerStore = runtimeManagerStore
        self.loopbackProvider = loopbackProvider
        self.loopbackProviderManager = loopbackProviderManager
        self.healthCheckService = healthCheckService
        self.networkCenterStore = networkCenterStore
        self.loopbackConfigViewModel = loopbackConfigViewModel
    }
}

/// `AutomationDestination` → `AppRouter.Route`（深链导航回调用）。
private extension AutomationDestination {
    var route: AppRouter.Route {
        switch self {
        case .home: return .home
        case .apps: return .apps
        case .settings: return .settings
        case .categoryDetail(let id): return .categoryDetail(id)
        case .install: return .install
        case .sources: return .sources
        case .history: return .history
        case .health: return .health
        case .account: return .account
        // 无应用详情路由：只打开我的应用列表页。
        case .openApp: return .apps
        }
    }
}

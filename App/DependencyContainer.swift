import Foundation

/// 依赖注入容器：协议 → 实现的唯一组装点。
///
/// 规则：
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
    public let taskManager: any TaskManager
    public let configuration: Configuration
    public let logger: UnifiedLogger
    public let router: AppRouter
    public let automationService: any AutomationService

    /// 数据库栈。App Group 不可用时为 nil（启动日志会记录失败原因）；
    /// UI 上由 `ContentRootView` 显性提示数据库不可用，不得静默降级。
    public let databaseStack: DatabaseStack?

    /// 数据库初始化失败的真实错误描述（含错误域 / 码与 App
    /// Group 解析诊断，见 `DatabaseStack`）；成功时为 nil。
    /// `ContentRootView` 横幅第二行原样显示——只记日志时真机
    /// 截图无法区分失败点（P8-001 上一轮教训）。
    public let databaseError: String?

    /// 迁移执行器；`databaseStack` 为 nil 时同样为 nil。
    public let migrationRunner: MigrationRunner?

    /// 启动数据初始化（D-16，P1-3 + P1-4）：显性启动序列——跑版本步骤 +
    /// 建运行时目录；由 `LiveStoreApp` 在启动入口分支之前调用。
    public let startupInitializer: StartupInitializer

    /// 账号会话服务（Apple ID 登录 + 门户会话，Phase 7 Wave 1b）；
    /// 同一实例同时是 `PortalSessionProvider`（传给适配器与证书服务）
    /// 与 `SigningCenterStore`（账户页 UI）。
    public let accountSessionService: AccountSessionService

    /// 账户页 ViewModel（UI 经此访问账号会话，不直接引用 Store 协议）。
    public let accountViewModel: AccountViewModel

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

    /// 位置保活（持续定位 + 后台模式；单例，与音频保活互斥，
    /// 见 `KeepAliveModeSwitch`）。
    public let locationKeepAlive: LocationKeepAlive

    /// 后台服务模式开关（音频 / 位置二选一；自装挂起与运行中
    /// 应用变化都经它分流，音频闩锁的唯一持有者）。
    public let keepAliveSwitch: KeepAliveModeSwitch

    /// 运行时管理 Store（快照 + 动作委托 + 启动入口分支）。
    public let runtimeManagerStore: any RuntimeManagerStore

    /// 回环 Provider（minimuxer 适配，Phase 4）。
    public let loopbackProvider: MinimuxerLoopbackProvider

    /// 配对文件存储（宿主沙盒 + 完全文件保护，Phase 7 Wave 1a）。
    public let pairingFileStore: PairingFileStore

    /// 回环 Provider 管理器（单回环 Provider，Phase 4）。
    public let loopbackProviderManager: any LoopbackProviderManager

    /// 健康检查服务（四核 verdict，Phase 4）。
    public let healthCheckService: any HealthCheckService

    /// 网络中心 Store（快照 + 动作委托，Phase 4）。
    public let networkCenterStore: any NetworkCenterStore

    /// 回环配置页 ViewModel（最小可用配置入口，Phase 4）。
    public let loopbackConfigViewModel: LoopbackConfigViewModel

    /// 统一刷新服务（Phase 5）；数据库不可用时为 nil，刷新动作明确
    /// 抛未接线，不做假刷新。
    public let refreshService: (any RefreshService)?

    /// 四步蜂窝工作流协调员（Phase 5）。
    public let workflowCoordinator: CellularWorkflowCoordinator

    /// 蜂窝数据开关管理器（Phase 5）。
    public let cellularToggleManager: CellularDataToggleManager

    /// 自动回环协调器：黄色状态下侧载入口操作先跳开回环
    /// 快捷指令、回前台再执行（判定见 AutoLoopbackDecision）。
    public let autoLoopbackCoordinator: AutoLoopbackCoordinator

    /// 续签通知服务（Phase 5）。
    public let renewalNotifications: RenewalNotificationService

    /// 统一权限服务（通知 / Face ID / 本地网络）：首启引导
    /// 与设置「权限」区共用，与续签通知同一请求路径。
    public let permissionCenter: PermissionCenter

    /// 自动续签服务（Phase 5）；刷新服务未接线时为 nil。
    public let autoRenewService: AutoRenewService?

    /// 后台任务服务（Phase 5）。
    public let backgroundTaskService: BackgroundTaskServiceImpl

    /// 刷新中心 Store（Phase 5 状态层）。
    public let refreshCenterStore: RefreshCenterStoreImpl

    /// 刷新中心 ViewModel（Phase 7 Wave 2）：健康页 / 历史页 /
    /// My Apps 经 environmentObject 读取，不直接引用 Store。
    public let refreshCenterViewModel: RefreshCenterViewModel

    /// 设置子页 ViewModel（Wave 4a：配对 / Anisette / 描述文件 /
    /// 门户 / 备份 / 存储等子页共用同一实例）。
    public let settingsDetailViewModel: SettingsDetailViewModel

    /// 源管理 Store（Wave 4b：官方源种子 / 添加源 / 更新检测 /
    /// 源内安装固定分流衔接）。
    public let sourceManagerStore: SourceManagerStoreImpl

    /// 源管理 ViewModel（源页 / 源详情 / My Apps 更新分区共用）。
    public let sourceManagerViewModel: SourceManagerViewModel

    /// 小组件数据发布侧（批次 2）：数据库不可用时为 nil（无记录
    /// 可发，不假装发布）；启动完成 / 刷新批次完成 / 安装完成时
    /// 经 `publishWidgetData()` 发布，失败只记日志不阻断主流程。
    public let widgetDataPublisher: WidgetDataPublisher?

    /// 发布一次小组件快照（启动 / 刷新完成 / 安装后统一挂点）。
    /// 异步执行不阻塞调用方；发布失败记日志，小组件保留上一份
    /// 快照（读取侧按 lastUpdated 如实呈现新旧）。
    public func publishWidgetData() {
        guard let widgetDataPublisher else { return }
        let logger = logger
        Task {
            do {
                try await widgetDataPublisher.publish()
            } catch {
                logger.error(
                    "小组件数据发布失败：\(error.localizedDescription)",
                    category: .core
                )
            }
        }
    }

    /// 首启权限引导完成 / 跳过：落完成标记（不每次弹），并
    /// 按引导后的通知授权态补调度到期警告（启动调度时可能
    /// 尚未授权而被跳过）。
    public func completePermissionOnboarding() {
        PermissionRecordStore.shared.onboardingCompleted = true
        let renewalNotifications = renewalNotifications
        let certificateService = certificateService
        Task {
            let nextExpiry = try? await certificateService
                .nextCertificateExpiry()
            await renewalNotifications.scheduleExpiryWarnings(
                nextExpiry: nextExpiry ?? nil
            )
        }
    }

    /// 默认组装：真实实现。
    ///
    /// 全部真实接线：配对文件导入后 connect 幂等启动 core，
    /// 未导入时描述文件注入明确失败，不假装续签成功；
    /// Apple ID 登录 / 门户会话同一实例传适配器与证书服务，
    /// 未登录时门户操作明确失败；回环 Provider / 健康检查 /
    /// 网络中心 / 统一刷新管线 / 四步工作流 / 数据开关 /
    /// 续签通知 / App Intents 均已接线。
    public static func makeDefault() -> DependencyContainer {
        let logger = UnifiedLogger.shared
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
        var databaseError: String?
        do {
            databaseStack = try DatabaseStack()
        } catch {
            logger.error("数据库初始化失败：\(error.localizedDescription)", category: .database)
            databaseStack = nil
            databaseError = error.localizedDescription
        }
        let migrationRunner = databaseStack.map { MigrationRunner(stack: $0) }
        let widgetDataPublisher = databaseStack.map {
            WidgetDataPublisher(database: $0)
        }
        // 统一发布挂点（批次 2）：刷新批次完成（成功与否都发，
        // 到期日以库里为准）与安装完成各发布一次，不逐应用发布。
        // 闭包只捕获 publisher 与 logger，不回指容器，不成环。
        let publishWidgetData: @Sendable () async -> Void = {
            guard let widgetDataPublisher else { return }
            do {
                try await widgetDataPublisher.publish()
            } catch {
                logger.error(
                    "小组件数据发布失败：\(error.localizedDescription)",
                    category: .core
                )
            }
        }

        // 网络图（Phase 4，D-17）：回环 Provider → 健康检查 → 管理器 →
        // 网络中心 Store → 回环配置 ViewModel。端点一律从 Configuration 读。
        let pairingFileStore = PairingFileStore(configuration: configuration)
        let loopbackProvider = MinimuxerLoopbackProvider(
            configuration: configuration,
            pairingFileStore: pairingFileStore
        )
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
        let accountSessionService = AccountSessionService(configuration: configuration, logger: logger)
        let sideSignAdapter = SideSignAdapterImpl(
            store: certificateStore,
            configuration: configuration,
            portalSessionProvider: accountSessionService
        )
        let certificateService: any CertificateService = CertificateServiceImpl(
            store: certificateStore,
            adapter: sideSignAdapter,
            configuration: configuration,
            portalSessionProvider: accountSessionService
        )
        // 账户 VM 持有证书服务：登录成功后自动同步证书、
        // 账户页计数与重新加载入口都走它（与证书页共用后端）。
        let accountViewModel = AccountViewModel(
            store: accountSessionService,
            certificateService: certificateService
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
        // 保活单例提前取（运行时图亦用同一实例，见下方）。
        let keepAlive = CZFHostKeepAlive.shared
        let locationKeepAlive = LocationKeepAlive.shared
        // 模式开关：音频 / 位置二选一的唯一分流点，音频闩锁的
        // 唯一持有者；装一次（位置保活器的前后台观察者 + 设置
        // 变化观察者，模式 / 总开关翻转即时生效）。音频保活
        // 仍由 LiveStoreApp 装（`container.keepAlive.install()`）。
        let keepAliveSwitch = KeepAliveModeSwitch.shared
        keepAliveSwitch.install()
        // 自装挂起器（P8-036）：停 / 恢复保活经闭包接到模式开关，
        // 由它分流到两保活器并合成音频闩锁；Services 层不硬引用
        // Runtime 类型；保活方法须主队列调用（UIApplication / Timer）。
        let selfInstallSuspender = LiveSelfInstallSuspender(
            stopKeepAlive: {
                await MainActor.run {
                    keepAliveSwitch.suspendForSelfInstall()
                }
            },
            resumeKeepAlive: {
                await MainActor.run {
                    keepAliveSwitch.resumeAfterSelfInstall()
                }
            },
            logger: logger
        )
        // 刷新图（Phase 5）先行：工作流协调员与数据开关管理器
        // 须在安装服务之前创建——安装管线（P8-048）经它在蜂窝
        // 下开关数据；刷新服务本身仍在下方创建并接线。协调员
        // 点火管线、管线在开关点挂起等协调员确认，两者经闭包 /
        // 协议互指，不成环持有。
        let workflowCoordinator = CellularWorkflowCoordinator()
        let cellularToggleManager = CellularDataToggleManager(
            configuration: configuration,
            provider: loopbackProvider,
            coordinator: workflowCoordinator
        )
        let autoLoopbackCoordinator = AutoLoopbackCoordinator(
            configuration: configuration,
            // 接口探测真读 getifaddrs（协调器默认值）；真连
            // 验证走回环 provider 探活（2 秒封顶在协调器）。
            loopbackReadyProbe: { timeout in
                await loopbackProvider.isLoopbackReady(timeout: timeout)
            }
        )
        let installationServiceImpl: InstallationServiceImpl? = databaseStack.map { stack in
            InstallationServiceImpl(
                ipaService: ipaService,
                signingEngine: signingEngine,
                certificateService: certificateService,
                database: stack,
                taskManager: taskManager,
                networkProvider: loopbackProvider,
                configuration: configuration,
                // 导入前自动获取证书（P8-027）：ID 签名检查
                // 发现无可用活动证书时经账户 VM 自动同步
                // （已登录空库），失败原因如实回传检查文案。
                ensureCertificateHandler: {
                    await accountViewModel
                        .ensureCertificateIfNeeded(trigger: .beforeInstall)
                        .failureMessage
                },
                selfInstallSuspender: selfInstallSuspender,
                // 蜂窝数据开关（P8-048）：侧载设备请求前后
                // 经 单指令关 / 开蜂窝 转跳开关数据。
                cellularDataToggler: cellularToggleManager
            )
        }
        let installationService: (any InstallationService)? = installationServiceImpl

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
            jitService: jitService,
            configuration: configuration
        )
        let downloadStore = LCDownloadStore.shared
        let downloadHelper = DownloadHelper(store: downloadStore)
        let runtimeManagerStore: any RuntimeManagerStore = RuntimeManagerStoreImpl(
            runtimeService: runtimeService,
            multitaskService: multitaskService,
            jitService: jitService,
            paths: paths,
            appState: appState
        )

        // 刷新管线接线（Phase 5）：工作流协调员与数据开关管理器
        // 已在上方创建（安装服务需先用），此处只接刷新服务与
        // 续签通知。协调员点火管线、管线在开关点挂起等协调员
        // 确认，两者经闭包/协议互指，不成环持有。
        let expiryDatabase = databaseStack
        let renewalNotifications = RenewalNotificationService(
            configuration: configuration,
            profileExpiryTargetsProvider: {
                // 到期警告按描述文件过期日调度（D8），
                // 不是证书到期日。团队类型未知传 nil，
                // 不猜存量修正；宿主行走 embedded 口径。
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
        )
        let permissionCenter = PermissionCenter(
            renewalNotifications: renewalNotifications
        )
        let refreshServiceImpl: RefreshServiceImpl? = databaseStack.map { stack in
            RefreshServiceImpl(
                database: stack,
                adapter: sideSignAdapter,
                certificateService: certificateService,
                loopbackProvider: loopbackProvider,
                toggler: cellularToggleManager,
                taskManager: taskManager,
                guestBundleRoots: [paths.bundlePath, paths.lcGroupBundlePath],
                tweakRoots: [paths.tweakPath, paths.lcGroupTweakPath],
                logger: logger,
                configuration: configuration,
                // 完成回调 init 同步接线，不再 unstructured
                // Task 异步 setCompletionHandler：冷启动
                // intent 快速终局抢在接线前完成时通知会
                // 静默丢失（2026-12-10 蜂窝无通知判别）。
                completionHandler: { summary, method in
                    await renewalNotifications.handleBatchCompletion(
                        summary: summary, method: method
                    )
                    // 续签后过期日已移动：到期警告按新过期日重排，
                    // 否则旧 24 h / 6 h 警告会对已续签证书误报。
                    let nextExpiry = try? await certificateService
                        .nextCertificateExpiry()
                    await renewalNotifications.scheduleExpiryWarnings(
                        nextExpiry: nextExpiry ?? nil
                    )
                    await publishWidgetData()
                }
            )
        }
        if let refreshServiceImpl {
            workflowCoordinator.setRefreshHandler {
                try await refreshServiceImpl.refreshAll(method: .intentCellular)
            }
        }
        let refreshService: (any RefreshService)? = refreshServiceImpl
        AutomationIntentServices.register(
            refreshService: refreshService,
            coordinator: workflowCoordinator,
            installationService: installationService,
            toggler: cellularToggleManager
        )
        // 启动恢复：上一轮若死在蜂窝数据关闭状态，先恢复；到期警告
        // 按最近证书过期日重排。
        Task {
            await cellularToggleManager.restoreDataIfLeftOff()
            // 通知权限不再启动自动请求（srv 2026-12-10 权限
            // 方案）：首启由权限引导逐项触发，之后设置「权限」
            // 区 / 续签通知开关显式请求，同一路径不重复弹窗；
            // 跳过引导后启动不再骚扰。到期警告调度在未授权时
            // 静默跳过，引导完成时由 completePermissionOnboarding
            // 补调度。
            let nextExpiry = try? await certificateService.nextCertificateExpiry()
            await renewalNotifications.scheduleExpiryWarnings(nextExpiry: nextExpiry ?? nil)
        }

        // 自动续签 + 后台任务 + 刷新中心 Store（Phase 5 Wave 4）。
        // 单条件（srv 2026-12-10 简化，已取消续签间隔）：过期日
        // 口径与全部刷新一致——先确保宿主自条目存在，再读活动
        // 侧载列表（含自身）；数据库不可用时返回空（不触发）。
        // 全部剩余 ≥ 设定天数不执行、不写跳过记录。
        let autoRenewDatabase = databaseStack
        let autoRenewService = refreshService.map { service in
            AutoRenewService(
                configuration: configuration,
                refreshService: service,
                toggler: cellularToggleManager,
                expirationDatesProvider: {
                    guard let autoRenewDatabase else { return [] }
                    _ = try? await HostSelfEntry.ensureRecord(
                        database: autoRenewDatabase,
                        descriptor: HostSelfEntry.currentDescriptor()
                    )
                    let records = (try? await autoRenewDatabase
                        .activeSideloadedApps()) ?? []
                    return records.map(\.expirationDate)
                }
            )
        }
        // 提醒态发布到 AppState（首页药丸黄色抖动只读呈现）。
        autoRenewService?.setReminderStateHandler { [weak appState] state in
            appState?.autoRenewReminder = state
        }
        let backgroundTaskService = BackgroundTaskServiceImpl(configuration: configuration)
        if let refreshService {
            backgroundTaskService.registerBackgroundRefresh {
                _ = try? await refreshService.refreshAll(method: .background)
            }
            backgroundTaskService.scheduleBackgroundRefresh()
        }
        let refreshCenterStore = RefreshCenterStoreImpl(
            refreshService: refreshService,
            healthService: healthCheckService,
            database: databaseStack,
            toggler: cellularToggleManager
        )
        // P8-017：自动健康检测（启动/前台/网络路径变化）与
        // 回环页状态同源刷新——自动重检附带回环静默探针，
        // 药丸/健康页/回环页不各搞一套触发。自动续签复查
        // 同源附带（srv 2026-12-10）：网络切回 Wi-Fi 时按
        // 剩余天数单条件自动执行/恢复正常，蜂窝时置黄色
        // 提醒；状态机
        // 自带并发合并与去重，重复触发不重复执行/记录/弹窗。
        let refreshCenterViewModel = RefreshCenterViewModel(
            store: refreshCenterStore,
            appState: appState,
            additionalAutoRecheck: {
                await loopbackConfigViewModel.probe(announce: false)
                await autoRenewService?.checkAndRunIfDue()
            }
        )
        // 蜂窝确认执行通道：经刷新中心出 6 步步进卡（转跳
        // 模式），历史方式记 autoRefresh。弱持有 ViewModel
        // 避免与容器成环（容器强持有两者，服务只持闭包）。
        autoRenewService?.setConfirmedRunner { [weak refreshCenterViewModel] in
            guard let refreshCenterViewModel else {
                throw AppError.runtime(
                    reason: LocalizedText.string("refresh.error.serviceNotWired")
                )
            }
            return try await refreshCenterViewModel.refreshAll(method: .autoRefresh)
        }
        // 步进卡阶段接线（Phase 7 Wave 2）：刷新与下载管线报阶段名，
        // Store 按 StepProgressState.advance(stage:) 推进当前卡。
        // 弱持有 Store：Store 强持有刷新服务，handler 强捕获 Store
        // 会成环。
        let weakStore = WeakRefreshCenterStore(store: refreshCenterStore)
        let stageHandler: @Sendable (String) async -> Void = { stage in
            await weakStore.store?.advanceStepCard(stage: stage)
        }
        if let refreshServiceImpl {
            Task { await refreshServiceImpl.setStageHandler(stageHandler) }
        }
        if let installationServiceImpl {
            Task {
                await installationServiceImpl.setInstallCompletionHandler {
                    await publishWidgetData()
                }
                // 安装成功 / 失败通知（取消不发；口径与续签
                // 通知同开关同方式）。安装可能新建证书，顺带
                // 按最新过期日重排到期警告。
                await installationServiceImpl.setInstallOutcomeHandler {
                    appName, version, errorMessage in
                    await renewalNotifications.handleInstallOutcome(
                        appName: appName, version: version,
                        errorMessage: errorMessage
                    )
                    let nextExpiry = try? await certificateService
                        .nextCertificateExpiry()
                    await renewalNotifications.scheduleExpiryWarnings(
                        nextExpiry: nextExpiry ?? nil
                    )
                }
                // 自动回环下载推迟：源内安装 / 更新确认后先
                // 下载，设备请求前挂点才跳开回环（协调器未
                // arm 时无操作）。
                await installationServiceImpl
                    .setBeforeSideloadDeviceInstallHandler {
                        try await autoLoopbackCoordinator
                            .openLoopbackBeforeSideloadDeviceInstall()
                    }
                await installationServiceImpl.setStageHandler(stageHandler)
                await installationServiceImpl.setDownloadProgressHandler { taskID, progress in
                    await MainActor.run {
                        if let progress {
                            appState.downloadProgressByTask[taskID] = progress
                        } else {
                            appState.downloadProgressByTask.removeValue(forKey: taskID)
                        }
                    }
                }
            }
        }

        let sourceManagerStore = SourceManagerStoreImpl(
            configuration: configuration,
            database: databaseStack,
            installationService: installationService,
            downloadHelper: downloadHelper
        )
        // 自动化：真实分发（深链 + 快捷指令动作 + 四步工作流委托）。
        let automation = LiveStoreAutomationService(
            refreshService: refreshService,
            installationService: installationService,
            database: databaseStack,
            appState: appState,
            workflowCoordinator: workflowCoordinator,
            pairingImportHandler: { url in
                try await loopbackProvider.importPairingFile(from: url)
            },
            sourceAddHandler: { url in
                try await sourceManagerStore.addSource(url: url)
            },
            jitEnableHandler: { bundleID in
                let status = try await jitService.jitStatus(bundleID: bundleID)
                if !status.isEnabled {
                    try await jitService.enableJIT(bundleID: bundleID, tool: status.tool)
                }
            },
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
        // 通知点按：深链进应用内界面（前台展示策略在通知服务内）。
        renewalNotifications.install { [weak router] url in
            Task { @MainActor [weak router] in
                _ = await router?.handleURL(url)
            }
        }

        let settingsDetailViewModel = SettingsDetailViewModel(
            configuration: configuration,
            pairingFileStore: pairingFileStore,
            loopbackProvider: loopbackProvider,
            database: databaseStack,
            accountSessionService: accountSessionService,
            certificateService: certificateService
        )

        // 已装应用打开器（P8-061）：客人走 RuntimeService.launchGuest
        // （与首页点客人同一条路），侧载走 LSApplicationWorkspace
        // 动态桥接；runtimeService 在上方运行时图里已建好。
        let installedAppOpener: any InstalledAppOpener =
            DefaultInstalledAppOpener(runtimeService: runtimeService)
        let sourceManagerViewModel = SourceManagerViewModel(
            store: sourceManagerStore,
            appOpener: installedAppOpener
        )
        // 排队标签接线（P8-050）：安装服务排队集合变化时写回
        // 源管理 ViewModel，源行在「排队中」与「安装中」间切换。
        // 弱持有 ViewModel：服务由容器强持有，handler 强捕获
        // ViewModel 会与 ViewModel → Store → 服务成环。
        if let installationServiceImpl {
            Task {
                await installationServiceImpl.setQueuedInstallsChangedHandler { [weak sourceManagerViewModel] queued in
                    Task { @MainActor in
                        sourceManagerViewModel?.updateQueuedBundleIdentifiers(queued)
                    }
                }
            }
        }

        return DependencyContainer(
            appState: appState,
            taskManager: taskManager,
            configuration: configuration,
            logger: logger,
            router: router,
            automationService: automation,
            databaseStack: databaseStack,
            migrationRunner: migrationRunner,
            startupInitializer: startupInitializer,
            accountSessionService: accountSessionService,
            accountViewModel: accountViewModel,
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
            locationKeepAlive: locationKeepAlive,
            keepAliveSwitch: keepAliveSwitch,
            runtimeManagerStore: runtimeManagerStore,
            loopbackProvider: loopbackProvider,
            pairingFileStore: pairingFileStore,
            loopbackProviderManager: loopbackProviderManager,
            healthCheckService: healthCheckService,
            networkCenterStore: networkCenterStore,
            loopbackConfigViewModel: loopbackConfigViewModel,
            refreshService: refreshService,
            workflowCoordinator: workflowCoordinator,
            cellularToggleManager: cellularToggleManager,
            renewalNotifications: renewalNotifications,
            permissionCenter: permissionCenter,
            autoRenewService: autoRenewService,
            backgroundTaskService: backgroundTaskService,
            refreshCenterStore: refreshCenterStore,
            refreshCenterViewModel: refreshCenterViewModel,
            settingsDetailViewModel: settingsDetailViewModel,
            sourceManagerStore: sourceManagerStore,
            sourceManagerViewModel: sourceManagerViewModel,
            widgetDataPublisher: widgetDataPublisher,
            databaseError: databaseError,
            autoLoopbackCoordinator: autoLoopbackCoordinator
        )
    }

    public init(
        appState: AppState,
        taskManager: any TaskManager,
        configuration: Configuration,
        logger: UnifiedLogger,
        router: AppRouter,
        automationService: any AutomationService,
        databaseStack: DatabaseStack?,
        migrationRunner: MigrationRunner?,
        startupInitializer: StartupInitializer,
        accountSessionService: AccountSessionService,
        accountViewModel: AccountViewModel,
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
        locationKeepAlive: LocationKeepAlive,
        keepAliveSwitch: KeepAliveModeSwitch,
        runtimeManagerStore: any RuntimeManagerStore,
        loopbackProvider: MinimuxerLoopbackProvider,
        pairingFileStore: PairingFileStore,
        loopbackProviderManager: any LoopbackProviderManager,
        healthCheckService: any HealthCheckService,
        networkCenterStore: any NetworkCenterStore,
        loopbackConfigViewModel: LoopbackConfigViewModel,
        refreshService: (any RefreshService)?,
        workflowCoordinator: CellularWorkflowCoordinator,
        cellularToggleManager: CellularDataToggleManager,
        renewalNotifications: RenewalNotificationService,
        permissionCenter: PermissionCenter,
        autoRenewService: AutoRenewService?,
        backgroundTaskService: BackgroundTaskServiceImpl,
        refreshCenterStore: RefreshCenterStoreImpl,
        refreshCenterViewModel: RefreshCenterViewModel,
        settingsDetailViewModel: SettingsDetailViewModel,
        sourceManagerStore: SourceManagerStoreImpl,
        sourceManagerViewModel: SourceManagerViewModel,
        widgetDataPublisher: WidgetDataPublisher? = nil,
        databaseError: String? = nil,
        autoLoopbackCoordinator: AutoLoopbackCoordinator? = nil
    ) {
        self.appState = appState
        self.taskManager = taskManager
        self.configuration = configuration
        self.logger = logger
        self.router = router
        self.automationService = automationService
        self.databaseStack = databaseStack
        self.migrationRunner = migrationRunner
        self.startupInitializer = startupInitializer
        self.accountSessionService = accountSessionService
        self.accountViewModel = accountViewModel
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
        self.locationKeepAlive = locationKeepAlive
        self.keepAliveSwitch = keepAliveSwitch
        self.runtimeManagerStore = runtimeManagerStore
        self.loopbackProvider = loopbackProvider
        self.pairingFileStore = pairingFileStore
        self.loopbackProviderManager = loopbackProviderManager
        self.healthCheckService = healthCheckService
        self.networkCenterStore = networkCenterStore
        self.loopbackConfigViewModel = loopbackConfigViewModel
        self.refreshService = refreshService
        self.workflowCoordinator = workflowCoordinator
        self.cellularToggleManager = cellularToggleManager
        self.renewalNotifications = renewalNotifications
        self.permissionCenter = permissionCenter
        self.autoRenewService = autoRenewService
        self.backgroundTaskService = backgroundTaskService
        self.refreshCenterStore = refreshCenterStore
        self.refreshCenterViewModel = refreshCenterViewModel
        self.settingsDetailViewModel = settingsDetailViewModel
        self.sourceManagerStore = sourceManagerStore
        self.sourceManagerViewModel = sourceManagerViewModel
        self.widgetDataPublisher = widgetDataPublisher
        self.databaseError = databaseError
        // 未显式注入时按同一 configuration 现场组装（测试 /
        // 预览构造容器时不缺协调器，行为与 makeDefault 一致）。
        self.autoLoopbackCoordinator = autoLoopbackCoordinator
            ?? AutoLoopbackCoordinator(
                configuration: configuration,
                loopbackReadyProbe: { timeout in
                    await loopbackProvider.isLoopbackReady(
                        timeout: timeout
                    )
                }
            )
    }
}

/// 弱持有刷新中心 Store 的盒子：管线 stage handler 经它回调，
/// 避免 Store → 刷新服务 → handler → Store 的强引用环。
private final class WeakRefreshCenterStore: @unchecked Sendable {
    weak var store: RefreshCenterStoreImpl?

    init(store: RefreshCenterStoreImpl) {
        self.store = store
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

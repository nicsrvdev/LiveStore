// RefreshIntents.swift — LiveStore Phase 5 Wave 3
//
// App Intents 实体：续签全部应用（统一入口，按共享异步网络
// 探测自动分流 Wi-Fi 直刷 / 蜂窝四步，返回续签步骤实体）/
// 开始蜂窝续签（隐藏，兼容既有自动化）/ 继续·结束续签 /
// 安装 IPA，并经 App Shortcuts 暴露。标题与 Step 属性名
// 本地化（en + zh-Hans，D-13）。开始Wi-Fi续签已删（被统一
// 入口取代）；续签全部应用返回值由成功数改为步骤实体，
// 旧快捷指令须重新添加该动作。
//
// 服务经 `AutomationIntentServices` 注册表取（DI 启动时注入）；
// 统一入口未接线 / 失败收进步骤实体不抛错（见分流器注释），
// 安装 IPA 未接线仍明确抛错，不假装成功。
// Widget intent 在 Widget/Intents（配置 / 按钮用，
// isDiscoverable = false，不出现在快捷指令里）。

import AppIntents
import Foundation

/// Intent 服务注册表（DI 注入点）。
public enum AutomationIntentServices {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _refreshService: (any RefreshService)?
    nonisolated(unsafe) private static var _coordinator: CellularWorkflowCoordinator?
    nonisolated(unsafe) private static var _installationService: (any InstallationService)?
    nonisolated(unsafe) private static var _toggler: (any CellularDataToggling)?

    public static func register(
        refreshService: (any RefreshService)?,
        coordinator: CellularWorkflowCoordinator?,
        installationService: (any InstallationService)?,
        toggler: (any CellularDataToggling)?
    ) {
        lock.withLock {
            _refreshService = refreshService
            _coordinator = coordinator
            _installationService = installationService
            _toggler = toggler
        }
    }

    static var refreshService: (any RefreshService)? {
        lock.withLock { _refreshService }
    }
    static var coordinator: CellularWorkflowCoordinator? {
        lock.withLock { _coordinator }
    }
    static var installationService: (any InstallationService)? {
        lock.withLock { _installationService }
    }
    static var toggler: (any CellularDataToggling)? {
        lock.withLock { _toggler }
    }

    static func requireRefreshService() throws -> any RefreshService {
        guard let refreshService else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshServiceNotWired"))
        }
        return refreshService
    }

    static func requireCoordinator() throws -> CellularWorkflowCoordinator {
        guard let coordinator else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.cellularWorkflowNotWired"))
        }
        return coordinator
    }
}

// MARK: - Step 实体

/// 续签步骤实体（统一续签的纸条：Wi-Fi 一轮结束，蜂窝逐轮推进）。
public struct CellularRenewalStepEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.step.entity"))
    }
    public static var defaultQuery = CellularRenewalStepQuery()

    /// 接续标识（实体 id）。
    public var id: String { continuation }

    @Property(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String
    @Property(title: LocalizedStringResource("intent.step.cellularEnabled"))
    public var cellularEnabled: Bool
    @Property(title: LocalizedStringResource("intent.step.finished"))
    public var finished: Bool
    @Property(title: LocalizedStringResource("intent.step.state"))
    public var state: String
    @Property(title: LocalizedStringResource("intent.step.taskId"))
    public var taskId: String
    @Property(title: LocalizedStringResource("intent.step.sequence"))
    public var sequence: Int
    @Property(title: LocalizedStringResource("intent.step.networkType"))
    public var networkType: String
    @Property(title: LocalizedStringResource("intent.step.successCount"))
    public var successCount: Int
    @Property(title: LocalizedStringResource("intent.step.failureCount"))
    public var failureCount: Int
    @Property(title: LocalizedStringResource("intent.step.errorMessage"))
    public var errorMessage: String

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource("intent.step.entity"))
    }

    public init(step: CellularRenewalStep) {
        self.continuation = step.continuation
        self.cellularEnabled = step.cellularEnabled
        self.finished = step.finished
        self.state = step.state
        self.taskId = step.taskId
        self.sequence = step.sequence
        self.networkType = step.networkType
        self.successCount = step.successCount
        self.failureCount = step.failureCount
        self.errorMessage = step.errorMessage
    }
}

/// Step 实体查询：按接续标识读回活会话纸条（对齐一体版
/// fork CellularRenewalWorkflowStepQuery）。快捷指令把
/// Step 存变量后读属性 / 传 Continue 时系统可能按实体 id
/// 回查，恒返回空集会让纸条无从解析、循环读不到已结束 /
/// 接续标识而空转结束（无通知无记录）。协调员未接线 /
/// 标识不匹配才返回空集，不编造纸条。
public struct CellularRenewalStepQuery: EntityQuery {
    public init() {}
    public func entities(for identifiers: [String]) async throws -> [CellularRenewalStepEntity] {
        guard let coordinator = AutomationIntentServices.coordinator else {
            return []
        }
        return identifiers.compactMap {
            coordinator.step(forContinuation: $0)
                .map(CellularRenewalStepEntity.init(step:))
        }
    }
    public func suggestedEntities() async throws -> [CellularRenewalStepEntity] {
        []
    }
}

// MARK: - 统一续签入口

/// 统一续签分流（可单测接缝：探测 / 蜂窝点火 / Wi-Fi
/// 分段点火三个闭包由 intent 接线，测试注入替身）。
/// Wi-Fi / unknown 与蜂窝一样点火即返回未结束纸条，
/// 整批在后台管线跑、Continue 轮询终局（2026-12-10
/// Wi-Fi intent 同步等整批撞系统时限超时修复）；首张
/// 纸条 cellularEnabled=true，现有循环只打开数据不误关。
///
/// 抛错策略（对自动化友好）：续签结果一律不抛错，只进步骤
/// 实体——抛错会打断快捷指令的重复循环、吞掉成功 / 失败数，
/// 锁屏自动化也无从判断；实体带已结束 / 成功数 / 失败数 /
/// 错误信息，循环正常跑完后由指令判断。服务未接线等整批
/// 失败同样收进实体（失败数记 1），不另开抛错通道。
struct UnifiedRenewalRunner {
    /// 共享异步网络探测结论（等首个 path 更新，超时 unknown）。
    var probeNetworkKind: () async -> NetworkEnvironmentKind
    /// 蜂窝四步工作流点火（返回首张纸条）。
    var beginCellularWorkflow: () throws -> CellularRenewalStep
    /// Wi-Fi / unknown 分段点火（返回未结束纸条）：整批在
    /// 后台管线跑，Continue 轮询终局。2026-12-10 真机
    /// Wi-Fi 快捷指令弹窗 timeout /「未知错误」根因即旧
    /// 路径在 perform() 内同步 await 整批（逐应用现拉
    /// Anisette + 门户请求 + 注入串行，审计批每门户请求
    /// 现拉后更慢），撞 AppIntent 系统时限被系统包装成
    /// 未知错误，纸条根本没机会返回；应用内无时限故正常。
    /// 分段后单次 perform 只剩探测（≤2 s×2）+ 点火。
    var beginSegmentedWorkflow: (NetworkEnvironmentKind) throws -> CellularRenewalStep
    /// 点火失败时记 error 日志（纸条照常返回）。
    var logError: (String) -> Void = {
        UnifiedLogger.shared.error($0, category: .automation)
    }

    func run() async -> CellularRenewalStep {
        let started = Date()
        UnifiedLogger.shared.info("统一续签 intent 开始", category: .automation)
        let step: CellularRenewalStep
        switch await probeNetworkKind() {
        case .cellular:
            UnifiedLogger.shared.info("统一续签 intent 探测结论：cellular，走四步工作流", category: .automation)
            step = beginCellular()
        case .wifi, .unknown:
            // C-2：点火前复探一次。首探 Wi-Fi / unknown 后
            // 复探翻蜂窝时改道四步工作流，由指令原生开关
            // 数据；分段管线内再翻蜂窝时管线按 intentWiFi
            // 入口诚实拦截（不转跳 TurnOffData），终局纸条
            // 带失败数，不误关数据。
            let reprobed = await probeNetworkKind()
            UnifiedLogger.shared.info("统一续签 intent 探测结论：复探 \(reprobed.rawValue)", category: .automation)
            if reprobed == .cellular {
                step = beginCellular()
            } else {
                step = beginSegmented(networkKind: reprobed)
            }
        }
        UnifiedLogger.shared.info(
            "统一续签 intent 返回：耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))，已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，状态=\(step.state)，网络=\(step.networkType)，成功=\(step.successCount)，失败=\(step.failureCount)",
            category: .automation
        )
        return step
    }

    private func beginCellular() -> CellularRenewalStep {
        do {
            return try beginCellularWorkflow()
        } catch {
            logError(
                "Unified renewal: cellular workflow ignition failed: \(error.localizedDescription)")
            return Self.finishedStep(
                networkKind: .cellular,
                failureCount: 1,
                errorMessage: error.localizedDescription
            )
        }
    }

    private func beginSegmented(
        networkKind: NetworkEnvironmentKind
    ) -> CellularRenewalStep {
        do {
            // 未结束 + cellularEnabled=true（协调员分段会话
            // 首张纸条）：现有快捷指令循环内层只会打开数据
            // 后 Continue 轮询，绝不误关；unknown 同样分段，
            // 管线整批拦截写历史 + 通知后终局纸条带失败数
            // （C-3 语义不变，只是不再同步等管线）。
            return try beginSegmentedWorkflow(networkKind)
        } catch {
            logError(
                "Unified renewal: segmented workflow ignition failed: \(error.localizedDescription)")
            return Self.finishedStep(
                networkKind: networkKind,
                failureCount: 1,
                errorMessage: error.localizedDescription
            )
        }
    }

    /// 一轮即结束的纸条（点火失败兜底）。
    /// C-1：cellularEnabled 恒 true，与全系统终局语义一致
    /// （已结束时指令按搭建说明不开关数据，true 只作数据
    /// 保持开启的安全兜底）。接续标识给新 UUID 而非空串：
    /// 实体 id 非空，且误调「继续续签」时协调员按陈旧纸条
    /// 返回已结束，不误推进。
    private static func finishedStep(
        networkKind: NetworkEnvironmentKind,
        failureCount: Int = 0,
        errorMessage: String = ""
    ) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: UUID().uuidString,
            cellularEnabled: true,
            finished: true,
            state: failureCount == 0 ? "succeeded" : "failed",
            taskId: UUID().uuidString,
            sequence: 0,
            networkType: networkKind.localizedName,
            failureCount: failureCount,
            errorMessage: errorMessage
        )
    }
}

/// 续签全部应用（统一入口）：先用共享异步探测判网络——
/// Wi-Fi / 网络不可知分段点火后台管线并立即返回未结束
/// 纸条（开启蜂窝=是，循环只打开数据后 Continue 轮询
/// 终局，不同步等整批撞 intent 时限）；蜂窝走四步工作流
/// 会话，快捷指令原生开关数据后调「继续续签」循环推进
/// （锁屏可用）。结果不抛错，见 `UnifiedRenewalRunner`。
public struct RefreshAllAppsIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.refreshAll.title"
    public static var description = IntentDescription("intent.refreshAll.description")
    public static var openAppWhenRun = false

    public init() {}

    public func perform() async throws
        -> some IntentResult & ReturnsValue<CellularRenewalStepEntity>
    {
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: {
                // 环境结论走共享异步探测（toggler.environment
                // 等首个 path 更新 + 接口判定）：冷启动后台
                // 进程不再同步读 currentPath 快照误判蜂窝。
                // toggler 未接线时按不可知诚实结束，不猜。
                guard let toggler = AutomationIntentServices.toggler else {
                    // C-3：toggler 未接线记 error 日志；结论
                    // 按 unknown 走管线整批拦截（写历史 +
                    // 通知），管线也未接线时由分流器记日志
                    // 并返回兜底纸条。
                    UnifiedLogger.shared.error(
                        "统一续签：数据开关管理器未接线，网络按不可知处理",
                        category: .automation
                    )
                    return .unknown
                }
                return await toggler.environment().networkKind
            },
            beginCellularWorkflow: {
                let coordinator = try AutomationIntentServices
                    .requireCoordinator()
                return coordinator.begin()
            },
            beginSegmentedWorkflow: { networkKind in
                // 点火前先核服务接线：未接线当场抛错收进
                // 终局纸条，不建一个注定失败的会话让循环
                // 白轮询。管线入口方法标签记 Wi-Fi 意图口径，
                // 管线内再次探测定模式（直刷 / unknown 拦截 /
                // 翻蜂窝拦截）。
                let coordinator = try AutomationIntentServices
                    .requireCoordinator()
                let service = try AutomationIntentServices
                    .requireRefreshService()
                return coordinator.beginSegmented(
                    networkKind: networkKind
                ) {
                    try await service.refreshAll(method: .intentWiFi)
                }
            }
        )
        return .result(value: CellularRenewalStepEntity(step: await runner.run()))
    }
}

// MARK: - 四步工作流（开始兼容 / 继续 / 结束）

/// 开始蜂窝续签（兼容保留，隐藏）：统一入口已取代它，
/// 但 srv 既有 06:00 四步自动化仍引用本动作——identifier
/// 不变、isDiscoverable=false 只从动作选择器隐藏，已添加
/// 的动作照常执行，不弄坏现有自动化。新搭建只用
/// 「续签全部应用」+「继续续签」。
public struct BeginCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.begin.title"
    public static var openAppWhenRun = false
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<CellularRenewalStepEntity> {
        guard let coordinator = AutomationIntentServices.coordinator else {
            return .result(value: CellularRenewalStepEntity(
                step: Self.unwiredFallbackStep(continuation: UUID().uuidString)))
        }
        return .result(value: CellularRenewalStepEntity(step: coordinator.begin()))
    }

    /// 协调员未接线兜底纸条：不抛错打断自动化循环，与
    /// 统一入口口径一致（已结束 / 期望开数据 / 失败记 1），
    /// 同时记 error 日志。
    static func unwiredFallbackStep(continuation: String) -> CellularRenewalStep {
        let message = LocalizedText.string(
            "automation.error.cellularWorkflowNotWired")
        UnifiedLogger.shared.error(
            "蜂窝续签：工作流协调员未接线，返回兜底纸条",
            category: .automation
        )
        return CellularRenewalStep(
            continuation: continuation,
            cellularEnabled: true,
            finished: true,
            state: "failed",
            taskId: "",
            sequence: 0,
            failureCount: 1,
            errorMessage: message
        )
    }
}

/// 继续续签（取 Step 的接续标识；identifier 不变，仅标题去「蜂窝」）。
public struct ContinueCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.continue.title"
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<CellularRenewalStepEntity> {
        guard let coordinator = AutomationIntentServices.coordinator else {
            return .result(value: CellularRenewalStepEntity(
                step: BeginCellularRenewalIntent.unwiredFallbackStep(
                    continuation: continuation)))
        }
        let started = Date()
        let step = await coordinator.continueSession(continuation: continuation)
        UnifiedLogger.shared.info(
            "继续续签 intent 返回 \(continuation.prefix(8))…：耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))，已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，状态=\(step.state)，序号=\(step.sequence)，网络=\(step.networkType)，成功=\(step.successCount)，失败=\(step.failureCount)\(step.errorMessage.isEmpty ? "" : "，错误=\(step.errorMessage)")",
            category: .automation
        )
        return .result(value: CellularRenewalStepEntity(step: step))
    }
}

/// 结束续签（identifier 不变，仅标题去「蜂窝」）。
public struct FinishCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.finish.title"
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let coordinator = AutomationIntentServices.coordinator else {
            // Finish 返回 Bool 契约不变：未接线记 error
            // 日志并返回 false（未结束），不抛错。
            _ = BeginCellularRenewalIntent.unwiredFallbackStep(
                continuation: continuation)
            return .result(value: false)
        }
        let started = Date()
        let finished = coordinator.finishSession(continuation: continuation)
        UnifiedLogger.shared.info(
            "结束续签 intent 返回：\(finished)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))",
            category: .automation
        )
        return .result(value: finished)
    }
}

// MARK: - 安装 IPA

/// 安装 IPA（侧载安装；容器/侧载二选一弹层留 Phase 7，D-11）。
public struct InstallIPAIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.installIPA.title"
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.installIPA.file"))
    public var file: IntentFile

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let installationService = AutomationIntentServices.installationService else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.installationServiceNotWired"))
        }
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("intent-install-\(UUID().uuidString).ipa")
        try file.data.write(to: temporaryURL, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        let record = try await installationService.install(
            InstallationRequest(sourceURL: temporaryURL, target: .sideloaded)
        )
        return .result(value: record.bundleIdentifier)
    }
}

// MARK: - App Shortcuts

/// App Shortcuts 暴露（只暴露统一入口；开始蜂窝续签已隐藏
/// 兼容，不再经 Siri 短语暴露）。
public struct LiveStoreAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: [
                "Refresh all apps in \(.applicationName)",
                "在 \(.applicationName) 续签全部应用",
            ],
            shortTitle: LocalizedStringResource("intent.refreshAll.title"),
            systemImageName: "arrow.clockwise"
        )
    }
}

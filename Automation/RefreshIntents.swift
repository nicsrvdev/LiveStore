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

/// Step 实体查询（纸条只由 Begin/Continue 产生，不做目录查询）。
public struct CellularRenewalStepQuery: EntityQuery {
    public init() {}
    public func entities(for identifiers: [String]) async throws -> [CellularRenewalStepEntity] {
        []
    }
}

// MARK: - 统一续签入口

/// 统一续签分流（可单测接缝：探测 / Wi-Fi 直刷 / 蜂窝点火
/// 三个闭包由 intent 接线，测试注入替身）。
///
/// 抛错策略（对自动化友好）：续签结果一律不抛错，只进步骤
/// 实体——抛错会打断快捷指令的重复循环、吞掉成功 / 失败数，
/// 锁屏自动化也无从判断；实体带已结束 / 成功数 / 失败数 /
/// 错误信息，循环正常跑完后由指令判断。服务未接线等整批
/// 失败同样收进实体（失败数记 1），不另开抛错通道。
struct UnifiedRenewalRunner {
    /// 共享异步网络探测结论（等首个 path 更新，超时 unknown）。
    var probeNetworkKind: () async -> NetworkEnvironmentKind
    /// Wi-Fi 直刷全部应用。
    var refreshAllOnWiFi: () async throws -> RefreshAllResult
    /// 蜂窝四步工作流点火（返回首张纸条）。
    var beginCellularWorkflow: () throws -> CellularRenewalStep

    func run() async -> CellularRenewalStep {
        switch await probeNetworkKind() {
        case .wifi:
            return await refreshOnWiFi()
        case .cellular:
            do {
                return try beginCellularWorkflow()
            } catch {
                return Self.finishedStep(
                    networkKind: .cellular,
                    cellularEnabled: true,
                    failureCount: 1,
                    errorMessage: error.localizedDescription
                )
            }
        case .unknown:
            // 网络不可知（探测超时 / 无可识别接口）：不猜、
            // 不转跳、不直刷——诚实返回已结束 + 错误信息，
            // 循环一轮退出，等下次触发重新探测。按蜂窝四步
            // 走会要求指令关数据，而底层可能正是 Wi-Fi，
            // 关数据解决不了不可知、还会误伤；开启蜂窝=是
            // 只作数据保持开启的安全兜底（已结束时指令按
            // 搭建说明不会开关数据）。
            return Self.finishedStep(
                networkKind: .unknown,
                cellularEnabled: true,
                failureCount: 1,
                errorMessage: LocalizedText.string(
                    "intent.error.unknownNetwork")
            )
        }
    }

    private func refreshOnWiFi() async -> CellularRenewalStep {
        do {
            let summary = try await refreshAllOnWiFi()
            let firstFailure = summary.results
                .first(where: { !$0.isSuccess })?.errorDescription
            return Self.finishedStep(
                networkKind: .wifi,
                cellularEnabled: false,
                successCount: summary.successCount,
                failureCount: summary.failureCount,
                errorMessage: summary.failureCount == 0
                    ? ""
                    : LocalizedText.string(
                        "intent.error.renewalIncomplete",
                        summary.successCount,
                        summary.failureCount,
                        firstFailure
                            ?? LocalizedText.string("refresh.error.failed")
                    )
            )
        } catch {
            return Self.finishedStep(
                networkKind: .wifi,
                cellularEnabled: false,
                failureCount: 1,
                errorMessage: error.localizedDescription
            )
        }
    }

    /// 一轮即结束的纸条（Wi-Fi 直刷 / 网络不可知 / 点火失败）。
    /// 接续标识给新 UUID 而非空串：实体 id 非空，且误调
    /// 「继续续签」时协调员按陈旧纸条返回已结束，不误推进。
    private static func finishedStep(
        networkKind: NetworkEnvironmentKind,
        cellularEnabled: Bool,
        successCount: Int = 0,
        failureCount: Int = 0,
        errorMessage: String = ""
    ) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: UUID().uuidString,
            cellularEnabled: cellularEnabled,
            finished: true,
            state: failureCount == 0 ? "succeeded" : "failed",
            taskId: UUID().uuidString,
            sequence: 0,
            networkType: networkKind.localizedName,
            successCount: successCount,
            failureCount: failureCount,
            errorMessage: errorMessage
        )
    }
}

/// 续签全部应用（统一入口）：先用共享异步探测判网络——
/// Wi-Fi 直接刷新全部并返回已结束的步骤实体；蜂窝走四步
/// 工作流会话，返回未结束纸条，快捷指令原生开关数据后调
/// 「继续续签」循环推进（锁屏可用）；网络不可知诚实结束
/// 并带错误信息。结果不抛错，见 `UnifiedRenewalRunner`。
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
                    return .unknown
                }
                return await toggler.environment().networkKind
            },
            refreshAllOnWiFi: {
                let service = try AutomationIntentServices
                    .requireRefreshService()
                // 管线内会再次探测定模式；本处方法标签记
                // Wi-Fi 意图口径。
                return try await service.refreshAll(method: .intentWiFi)
            },
            beginCellularWorkflow: {
                let coordinator = try AutomationIntentServices
                    .requireCoordinator()
                return coordinator.begin()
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
        let coordinator = try AutomationIntentServices.requireCoordinator()
        return .result(value: CellularRenewalStepEntity(step: coordinator.begin()))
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
        let coordinator = try AutomationIntentServices.requireCoordinator()
        let step = await coordinator.continueSession(continuation: continuation)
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
        let coordinator = try AutomationIntentServices.requireCoordinator()
        return .result(value: coordinator.finishSession(continuation: continuation))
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

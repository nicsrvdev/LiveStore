// RefreshIntents.swift — LiveStore 快捷指令续签改版
//
// App Intents 实体（srv 2026-12-11）：开始 Wi-Fi 续签 /
// 开始蜂窝续签 / 继续蜂窝续签 / 结束蜂窝续签 / 安装 IPA。
// 蜂窝形态对齐 97 版 Begin/Continue/Finish + Step 纸条
// 循环，纸条字段以 97 版为准（接续标识 / 开启蜂窝 /
// 已结束 / 状态 / 任务标识 / 序号）。旧统一续签（应用
// 自动判网络分流）已删除不兼容：网络判断交快捷指令
// 获取网络信息后选 Wi-Fi 或蜂窝入口。标题与 Step 属性
// 名本地化（en + zh-Hans）。
//
// 服务经 `AutomationIntentServices` 注册表取（DI 启动时
// 注入）；续签结果不抛错、只进步骤实体（抛错会打断
// 快捷指令循环、锁屏自动化无从判断），未接线同样返回
// 已结束失败纸条并记日志。安装 IPA 未接线仍明确抛错。
// Widget intent 在 Widget/Intents（isDiscoverable =
// false，不出现在快捷指令里）。

import AppIntents
import Foundation

/// Intent 服务注册表（DI 注入点）。
public enum AutomationIntentServices {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _refreshService: (any RefreshService)?
    nonisolated(unsafe) private static var _coordinator: CellularWorkflowCoordinator?
    nonisolated(unsafe) private static var _installationService: (any InstallationService)?

    public static func register(
        refreshService: (any RefreshService)?,
        coordinator: CellularWorkflowCoordinator?,
        installationService: (any InstallationService)?,
        // 旧统一续签的网络探测接线已删除：网络判断交
        // 快捷指令，本参数保留只为 DI 调用点兼容，不再
        // 存储使用（DI 清理时可连同实参一并删）。
        toggler: (any CellularDataToggling)?
    ) {
        _ = toggler
        lock.withLock {
            _refreshService = refreshService
            _coordinator = coordinator
            _installationService = installationService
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

// MARK: - Step 实体（纸条，字段对齐 97 版）

/// 续签步骤实体：快捷指令靠接续标识把同一次会话串起来，
/// 按开启蜂窝设定数据、按已结束退出循环。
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
    }
}

/// Step 实体查询：按接续标识读回活会话纸条（对齐 97 版
/// CellularRenewalWorkflowStepQuery）。快捷指令把 Step
/// 存变量后读属性 / 传 Continue 时系统可能按实体 id
/// 回查，恒返回空集会让纸条无从解析、循环读不到已结束 /
/// 接续标识而空转。协调员未接线 / 标识不匹配才返回空集。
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

/// 未接线兜底纸条：已结束 + 开启蜂窝=是 + 失败状态，
/// 不抛错打断自动化循环，同时记 error 日志。
func unwiredFallbackStep(continuation: String) -> CellularRenewalStep {
    UnifiedLogger.shared.error(
        "快捷指令续签：协调员 / 刷新服务未接线，返回兜底纸条",
        category: .automation
    )
    return CellularRenewalStep(
        continuation: continuation,
        cellularEnabled: true,
        finished: true,
        state: "failed",
        taskId: "",
        sequence: 0
    )
}

// MARK: - 开始 Wi-Fi 续签

/// 开始 Wi-Fi 续签：网络判断由快捷指令完成（获取网络
/// 信息确认 Wi-Fi 后调用），管线不探测、不分流，点火
/// 后台整批直刷并立即返回未结束纸条（开启蜂窝=是），
/// 完成通知带成功 / 失败计数。带接续标识重复调用 =
/// 轮询同一会话终局（防 perform 同步等整批超时）。
public struct BeginWiFiRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.wifi.begin.title"
    public static var description = IntentDescription("intent.wifi.begin.description")
    public static var openAppWhenRun = false

    /// 接续标识（可选）：首次调用留空点火；循环轮询时
    /// 传上张纸条的接续标识等终局。
    @Parameter(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String?

    public init() {}

    public func perform() async throws
        -> some IntentResult & ReturnsValue<CellularRenewalStepEntity>
    {
        guard let coordinator = AutomationIntentServices.coordinator,
              let service = AutomationIntentServices.refreshService else {
            return .result(value: CellularRenewalStepEntity(
                step: unwiredFallbackStep(
                    continuation: continuation ?? UUID().uuidString)))
        }
        let step = await coordinator.beginWiFi(
            continuation: continuation
        ) {
            try await service.refreshAllForShortcutWiFi()
        }
        UnifiedLogger.shared.info(
            "开始 Wi-Fi 续签 intent 返回：已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，状态=\(step.state)，序号=\(step.sequence)",
            category: .automation
        )
        return .result(value: CellularRenewalStepEntity(step: step))
    }
}

// MARK: - 蜂窝 Begin / Continue / Finish（97 版形态）

/// 开始蜂窝续签（Begin）：建会话点火取文件段（关数据前
/// 整批取齐描述文件落盘会话），立即返回首张纸条。
/// 快捷指令循环：未结束时按开启蜂窝设定数据，再调
/// 继续蜂窝续签，直到已结束；最后无条件打开蜂窝数据
/// 并调结束蜂窝续签落盘发通知。
public struct BeginCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.begin.title"
    public static var description = IntentDescription("intent.cellular.begin.description")
    public static var openAppWhenRun = false

    public init() {}

    public func perform() async throws
        -> some IntentResult & ReturnsValue<CellularRenewalStepEntity>
    {
        guard let coordinator = AutomationIntentServices.coordinator,
              let service = AutomationIntentServices.refreshService else {
            return .result(value: CellularRenewalStepEntity(
                step: unwiredFallbackStep(continuation: UUID().uuidString)))
        }
        let step = coordinator.beginCellular {
            try await service.prepareCellularRefreshAll()
        }
        UnifiedLogger.shared.info(
            "开始蜂窝续签 intent 返回：已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，状态=\(step.state)，序号=\(step.sequence)",
            category: .automation
        )
        return .result(value: CellularRenewalStepEntity(step: step))
    }
}

/// 继续蜂窝续签（Continue）：调用即确认已按上一张纸条
/// 设定完蜂窝数据（关数据确认以本调用为准，不轮询
/// 接口否决整批），返回下一张纸条。
public struct ContinueCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.continue.title"
    public static var description = IntentDescription("intent.cellular.continue.description")
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String

    public init() {}

    public func perform() async throws
        -> some IntentResult & ReturnsValue<CellularRenewalStepEntity>
    {
        guard let coordinator = AutomationIntentServices.coordinator,
              let service = AutomationIntentServices.refreshService else {
            return .result(value: CellularRenewalStepEntity(
                step: unwiredFallbackStep(continuation: continuation)))
        }
        let started = Date()
        let step = await coordinator.continueCellular(
            continuation: continuation
        ) { batch in
            await service.injectPreparedCellularRefresh(batch)
        }
        UnifiedLogger.shared.info(
            "继续蜂窝续签 intent 返回 \(continuation.prefix(8))…：耗时 \(String(format: "%.2fs", Date().timeIntervalSince(started)))，已结束=\(step.finished)，开启蜂窝=\(step.cellularEnabled)，状态=\(step.state)，序号=\(step.sequence)",
            category: .automation
        )
        return .result(value: CellularRenewalStepEntity(step: step))
    }
}

/// 结束蜂窝续签（Finish）：无条件打开蜂窝数据后调用，
/// 写刷新历史 + 发一次终局通知并清理会话，返回是否
/// 已收尾。重复调用幂等返回 true，不重复落盘。
public struct FinishCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.finish.title"
    public static var description = IntentDescription("intent.cellular.finish.description")
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.step.continuation"))
    public var continuation: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let coordinator = AutomationIntentServices.coordinator,
              let service = AutomationIntentServices.refreshService else {
            _ = unwiredFallbackStep(continuation: continuation)
            return .result(value: false)
        }
        let finished = await coordinator.finishCellular(
            continuation: continuation
        ) { snapshots in
            await service.finalizeCellularRefresh(results: snapshots)
        }
        UnifiedLogger.shared.info(
            "结束蜂窝续签 intent 返回：\(finished)",
            category: .automation
        )
        return .result(value: finished)
    }
}

// MARK: - Widget 续签入口

/// 小组件按钮续签：属应用内表面，走应用内刷新管线
/// （保留 Wi-Fi 直刷 / 蜂窝转跳的最小模式判定），不经
/// 快捷指令入口、不判网络分流到蜂窝三步。服务未接线
/// 抛错由 Widget 侧记日志，不假装成功。
public enum WidgetRenewalEntry {
    public static func refreshAllInApp() async throws {
        let service = try AutomationIntentServices.requireRefreshService()
        _ = try await service.refreshAll()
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

/// App Shortcuts 暴露（开始 Wi-Fi / 开始蜂窝两个入口；
/// 继续 / 结束在快捷指令动作列表里手动添加）。
public struct LiveStoreAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: BeginWiFiRenewalIntent(),
            phrases: [
                "Start Wi-Fi renewal in \(.applicationName)",
                "在 \(.applicationName) 开始 Wi-Fi 续签",
            ],
            shortTitle: LocalizedStringResource("intent.wifi.begin.title"),
            systemImageName: "wifi"
        )
        AppShortcut(
            intent: BeginCellularRenewalIntent(),
            phrases: [
                "Begin cellular renewal in \(.applicationName)",
                "在 \(.applicationName) 开始蜂窝续签",
            ],
            shortTitle: LocalizedStringResource("intent.cellular.begin.title"),
            systemImageName: "antenna.radiowaves.left.and.right"
        )
    }
}

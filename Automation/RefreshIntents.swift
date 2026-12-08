// RefreshIntents.swift — LiveStore Phase 5 Wave 3
//
// App Intents 实体：续签全部应用 / 刷新指定应用 / 开始·继续·结束
// 蜂窝续签（+ Step 实体）/ 开始Wi-Fi续签 / 安装 IPA，并经 App
// Shortcuts 暴露。标题与 Step 属性名本地化（en + zh-Hans，D-13）；
// 中文标题与 base 一致，用户既有快捷指令设计可平移（须在
// com.livestore.app 下重新添加，D-12）。
//
// 服务经 `AutomationIntentServices` 注册表取（DI 启动时注入）；
// 未接线时 intent 明确抛错，不假装成功。
// Widget / Legacy intent 需扩展 target，留 Phase 7（计划 §4）。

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

/// 蜂窝续签步骤实体（四步工作流纸条）。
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

/// Step 实体查询（纸条只由 Begin/Continue 产生，不做目录查询）。
public struct CellularRenewalStepQuery: EntityQuery {
    public init() {}
    public func entities(for identifiers: [String]) async throws -> [CellularRenewalStepEntity] {
        []
    }
}

// MARK: - 续签全部 / 指定应用

/// 续签全部应用。
public struct RefreshAllAppsIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.refreshAll.title"
    public static var description = IntentDescription("intent.refreshAll.description")
    public static var openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let service = try AutomationIntentServices.requireRefreshService()
        let environment = await AutomationIntentServices.toggler?.environment()
        let method: RefreshMethod = (environment?.isWiFiSatisfied ?? false)
            ? .intentWiFi : .intentCellular
        let summary = try await service.refreshAll(method: method)
        if summary.failureCount > 0 {
            let reason = summary.results.first(where: { !$0.isSuccess })?.errorDescription
                ?? LocalizedText.string("refresh.error.failed")
            throw AppError.runtime(
                reason: LocalizedText.string("intent.error.renewalIncomplete", summary.successCount, summary.failureCount, reason)
            )
        }
        return .result(value: summary.successCount)
    }
}

/// 刷新指定应用。
public struct RefreshAppIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.refreshApp.title"
    public static var openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.refreshApp.bundleID"))
    public var bundleID: String

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let service = try AutomationIntentServices.requireRefreshService()
        let environment = await AutomationIntentServices.toggler?.environment()
        let method: RefreshMethod = (environment?.isWiFiSatisfied ?? false)
            ? .intentWiFi : .intentCellular
        let result = try await service.refresh(bundleID: bundleID, method: method)
        if !result.isSuccess {
            throw AppError.runtime(reason: result.errorDescription ?? LocalizedText.string("refresh.error.failed"))
        }
        return .result(value: true)
    }
}

/// 开始Wi-Fi续签（工作流同款通道的 refresh-all）。
public struct BeginWiFiRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.wifiRenewal.title"
    public static var openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let service = try AutomationIntentServices.requireRefreshService()
        let summary = try await service.refreshAll(method: .intentWiFi)
        if summary.failureCount > 0 {
            let reason = summary.results.first(where: { !$0.isSuccess })?.errorDescription
                ?? LocalizedText.string("refresh.error.failed")
            throw AppError.runtime(
                reason: LocalizedText.string("intent.error.wifiRenewalIncomplete", summary.successCount, summary.failureCount, reason)
            )
        }
        return .result(value: summary.successCount)
    }
}

// MARK: - 四步蜂窝工作流

/// 开始蜂窝续签。
public struct BeginCellularRenewalIntent: AppIntent {
    public static var title: LocalizedStringResource = "intent.cellular.begin.title"
    public static var openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<CellularRenewalStepEntity> {
        let coordinator = try AutomationIntentServices.requireCoordinator()
        return .result(value: CellularRenewalStepEntity(step: coordinator.begin()))
    }
}

/// 继续蜂窝续签（取 Step 的接续标识）。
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

/// 结束蜂窝续签。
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

/// App Shortcuts 暴露。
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
        AppShortcut(
            intent: BeginCellularRenewalIntent(),
            phrases: [
                "Begin cellular renewal in \(.applicationName)",
                "在 \(.applicationName) 开始蜂窝续签",
            ],
            shortTitle: LocalizedStringResource("intent.cellular.begin.title"),
            systemImageName: "antenna.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: BeginWiFiRenewalIntent(),
            phrases: [
                "Begin Wi-Fi renewal in \(.applicationName)",
                "在 \(.applicationName) 开始Wi-Fi续签",
            ],
            shortTitle: LocalizedStringResource("intent.wifiRenewal.title"),
            systemImageName: "wifi"
        )
    }
}

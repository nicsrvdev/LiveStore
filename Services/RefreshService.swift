// RefreshService.swift — LiveStore Phase 1 接口层 / Phase 5 实现
//
// 刷新 / 续签服务接口。对应 FEATURE_INVENTORY §2 Refresh。
// 本文件只定义协议与轻量值类型；实现在 `RefreshServiceImpl.swift`
//（Phase 5）。`RefreshMethod` 已移到 Core（数据层刷新历史要用）。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Implemented（未真机验收）。

import Foundation

/// 单个应用的刷新结果。
public struct RefreshResult: Sendable, Equatable {
    /// 被刷新应用的 Bundle ID。
    public var bundleIdentifier: String
    /// 是否成功。
    public var isSuccess: Bool
    /// 本次刷新使用的方式。
    public var method: RefreshMethod
    /// 刷新完成时间。
    public var finishedAt: Date
    /// 失败时的错误描述（成功时为 nil）。
    public var errorDescription: String?
    /// 刷新后描述文件剩余天数（成功时有值；按新描述
    /// 文件 ExpirationDate 算，不按证书到期日）。
    public var daysRemaining: Int?
    /// 应用显示名（通知详情行用；未知为 nil，通知退化
    /// 显示 Bundle ID）。
    public var displayName: String?
    /// 刷新后描述文件到期时刻（成功且实读到新描述文件
    /// 时有值；通知据此报「几天几小时」剩余时长。客人
    /// 重签不填——其口径是证书到期日，不冒充描述文件）。
    public var expirationDate: Date?

    /// 创建一个刷新结果。
    public init(
        bundleIdentifier: String,
        isSuccess: Bool,
        method: RefreshMethod,
        finishedAt: Date,
        errorDescription: String? = nil,
        daysRemaining: Int? = nil,
        displayName: String? = nil,
        expirationDate: Date? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isSuccess = isSuccess
        self.method = method
        self.finishedAt = finishedAt
        self.errorDescription = errorDescription
        self.daysRemaining = daysRemaining
        self.displayName = displayName
        self.expirationDate = expirationDate
    }
}

/// 全部应用刷新的汇总结果。
public struct RefreshAllResult: Sendable, Equatable {
    /// 每个应用的刷新结果。
    public var results: [RefreshResult]
    /// 成功的应用数。
    public var successCount: Int
    /// 失败的应用数。
    public var failureCount: Int
    /// 汇总完成时间。
    public var finishedAt: Date

    /// 创建一个汇总结果。
    public init(results: [RefreshResult], finishedAt: Date) {
        self.results = results
        self.successCount = results.filter { $0.isSuccess }.count
        self.failureCount = results.filter { !$0.isSuccess }.count
        self.finishedAt = finishedAt
    }
}

/// 刷新服务协议。
///
/// 覆盖单应用刷新、全部应用刷新与刷新状态查询。刷新语义（Phase 5
/// 计划 §1–§2）：侧载应用 = 取新描述文件 + 回环注入 + 落盘，不重装、
/// 不本地重签冒充；客人应用 = 就地重签。每次尝试都写刷新历史。
/// 单应用失败不抛错，结果里 `isSuccess == false` 并带原因；只有
/// 基础设施不可用（数据库读不出等）才抛 `AppError`。
public protocol RefreshService: AnyObject, Sendable {
    /// 刷新单个应用。
    ///
    /// - Parameters:
    ///   - bundleID: 待刷新应用的 Bundle ID。
    ///   - method: 触发来源（写入刷新历史；应用内手动时按实际网络
    ///     模式细化，见 `RefreshMode.historyMethod`）。
    /// - Returns: 本次刷新的结果（失败也在结果里，不抛错）。
    func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult

    /// 刷新全部活动侧载应用（过期日升序，数据开关整批只开关一次）。
    ///
    /// - Parameter method: 触发来源。
    /// - Returns: 汇总结果（单个应用失败不中断其余应用）。
    func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult

    /// 是否有刷新批次正在运行（auto-renew 让路判断用）。
    var isRefreshing: Bool { get async }

    /// 查询一个应用的当前刷新状态。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Returns: 该应用正在运行的刷新任务；无进行中任务时为 nil。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    /// - Note: 任务类型为 Core 的 `UnifiedTask`，本文件不重定义。
    func refreshStatus(bundleID: String) async throws -> UnifiedTask?

    /// 取消一个正在进行的刷新任务。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 取消失败时抛出 Core 的 `AppError`。
    func cancelRefresh(bundleID: String) async throws

    /// 快捷指令「开始 Wi-Fi 续签」整批直刷：网络判断已由
    /// 快捷指令完成（srv 2026-12-11 改版），管线不再探测 /
    /// 分流，强制 Wi-Fi 直刷模式跑同一刷新管线，历史方式
    /// 记 intentWiFi。应用内刷新不经此入口，模式判定不变。
    func refreshAllForShortcutWiFi() async throws -> RefreshAllResult

    /// 蜂窝第一步（关数据前）：整批取齐描述文件并返回可落盘
    /// 的准备批次。不开关数据、不注入、不写历史、不发通知
    /// ——历史与通知统一在结束步 finalize 时落盘 / 发出，
    /// 避免关数据前先报终局。取文件失败逐应用进批次快照。
    func prepareCellularRefreshAll() async throws -> PreparedRefreshBatch

    /// 蜂窝第二步（快捷指令已关数据后调用，调用本身即关
    /// 数据确认，不再轮询接口否决整批）：只注入准备批次的
    /// 描述文件。不取文件、不开关数据、不写历史、不发通知。
    /// 返回逐应用结果快照（含第一步取文件失败项）。
    func injectPreparedCellularRefresh(
        _ batch: PreparedRefreshBatch
    ) async -> [RefreshResultSnapshot]

    /// 蜂窝结束步（快捷指令已恢复数据后调用）：逐应用写
    /// 刷新历史并经完成回调发一次终局通知。只许调用一次
    /// （协调员以落盘 finalized 认领保证幂等）。
    func finalizeCellularRefresh(
        results: [RefreshResultSnapshot]
    ) async -> RefreshAllResult
}

/// 准备批次里的一份描述文件（可落盘：进程在关数据期间
/// 被杀后，第二步仍能凭落盘会话注入，不必重新取文件——
/// 那时数据已关、门户不可达）。
public struct PreparedProvisioningProfile: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var data: Data
    public var expirationDate: Date
    public init(bundleIdentifier: String, data: Data, expirationDate: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.data = data
        self.expirationDate = expirationDate
    }
}

/// 准备批次里的一个应用：取齐的描述文件，或取文件失败原因。
public struct PreparedAppRefresh: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var displayName: String?
    public var profiles: [PreparedProvisioningProfile]
    /// 取描述文件失败原因（有值时 profiles 为空，第二步
    /// 不注入、结果直接记失败）。
    public var fetchErrorMessage: String?
    public var fetchFinishedAt: Date?
    public init(
        bundleIdentifier: String,
        displayName: String? = nil,
        profiles: [PreparedProvisioningProfile] = [],
        fetchErrorMessage: String? = nil,
        fetchFinishedAt: Date? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.profiles = profiles
        self.fetchErrorMessage = fetchErrorMessage
        self.fetchFinishedAt = fetchFinishedAt
    }
    /// 是否有可注入的描述文件（决定第一步是否要求关数据）。
    public var isReadyToInject: Bool {
        fetchErrorMessage == nil && !profiles.isEmpty
    }
}

/// 蜂窝第一步取齐的整批准备结果（落盘进协调员会话）。
public struct PreparedRefreshBatch: Codable, Sendable, Equatable {
    public var apps: [PreparedAppRefresh]
    public var preparedAt: Date
    public init(apps: [PreparedAppRefresh], preparedAt: Date = Date()) {
        self.apps = apps
        self.preparedAt = preparedAt
    }
    public var hasReadyApps: Bool { apps.contains(where: \.isReadyToInject) }
}

/// 逐应用刷新结果的可落盘快照（第二步产出、结束步消费；
/// 跨进程重启不丢计数与失败原因）。
public struct RefreshResultSnapshot: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var isSuccess: Bool
    public var finishedAt: Date
    public var errorMessage: String?
    public var daysRemaining: Int?
    public var displayName: String?
    public var expirationDate: Date?
    public init(
        bundleIdentifier: String,
        isSuccess: Bool,
        finishedAt: Date,
        errorMessage: String? = nil,
        daysRemaining: Int? = nil,
        displayName: String? = nil,
        expirationDate: Date? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isSuccess = isSuccess
        self.finishedAt = finishedAt
        self.errorMessage = errorMessage
        self.daysRemaining = daysRemaining
        self.displayName = displayName
        self.expirationDate = expirationDate
    }
    public init(result: RefreshResult) {
        self.init(
            bundleIdentifier: result.bundleIdentifier,
            isSuccess: result.isSuccess,
            finishedAt: result.finishedAt,
            errorMessage: result.errorDescription,
            daysRemaining: result.daysRemaining,
            displayName: result.displayName,
            expirationDate: result.expirationDate
        )
    }
    public func refreshResult(method: RefreshMethod) -> RefreshResult {
        RefreshResult(
            bundleIdentifier: bundleIdentifier,
            isSuccess: isSuccess,
            method: method,
            finishedAt: finishedAt,
            errorDescription: errorMessage,
            daysRemaining: daysRemaining,
            displayName: displayName,
            expirationDate: expirationDate
        )
    }
}

// MARK: - 应用内手动触发的无 method 重载（既有调用方）

public extension RefreshService {
    /// 应用内手动刷新单个应用。
    func refresh(bundleID: String) async throws -> RefreshResult {
        try await refresh(bundleID: bundleID, method: .inAppManual)
    }

    /// 应用内手动刷新全部应用。
    func refreshAll() async throws -> RefreshAllResult {
        try await refreshAll(method: .inAppManual)
    }

    // 分段入口默认未接线（测试替身不实现时明确抛错 /
    // 记失败，不假装成功）；生产实现 RefreshServiceImpl 覆盖。
    func refreshAllForShortcutWiFi() async throws -> RefreshAllResult {
        throw AppError.runtime(reason: LocalizedText.string(
            "automation.error.refreshServiceNotWired"))
    }
    func prepareCellularRefreshAll() async throws -> PreparedRefreshBatch {
        throw AppError.runtime(reason: LocalizedText.string(
            "automation.error.refreshServiceNotWired"))
    }
    func injectPreparedCellularRefresh(
        _ batch: PreparedRefreshBatch
    ) async -> [RefreshResultSnapshot] {
        batch.apps.map {
            RefreshResultSnapshot(
                bundleIdentifier: $0.bundleIdentifier,
                isSuccess: false,
                finishedAt: Date(),
                errorMessage: LocalizedText.string(
                    "automation.error.refreshServiceNotWired"),
                displayName: $0.displayName
            )
        }
    }
    func finalizeCellularRefresh(
        results: [RefreshResultSnapshot]
    ) async -> RefreshAllResult {
        RefreshAllResult(
            results: results.map { $0.refreshResult(method: .intentCellular) },
            finishedAt: Date()
        )
    }
}

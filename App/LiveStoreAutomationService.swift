// LiveStoreAutomationService.swift — LiveStore Phase 2 Wave 6
//
// 自动化服务的真实实现：深链分发 + 快捷指令动作分发 + 四步蜂窝续签工作流。
// 替代 Phase 1 的 `NoopAutomationService`；DI 替换点在 Wave 7
//（`DependencyContainer.makeDefault()`）。
//
// 深链（`Automation/AutomationService.swift` 的 `handleDeepLink`）：
// 先问已注册的 `URLSchemeHandler`（按注册顺序），无人认领时走内置路由
//（见 `handleBuiltInDeepLink`）。内置路由只认本应用注册的 scheme
//（`livestore` / `sidestore` / `livecontainer` / `sidestore-*`，与
// `AppRouter.isKnownScheme` 同款）；未知 scheme 返回 false，不静默成功。
// 旧应用的深链形态（`sidestore://`）按原语义复现：
//   - `install?url=<ipa 链接>`：经安装管线安装（ID 签名安装）。
//   - `.ipa` 文件 URL：经安装管线安装（ID 签名安装）。
//   - `refresh[?bundle-id=<id>]`：刷新全部应用，或刷新指定应用。
//   - `source?url=<源链接>`：打开软件源页。
//   - `apps[/<bundleID>]`：打开我的应用页。
//   - `settings[?category=<分类>]`：打开设置页（或指定设置分类）。
//   - 空 host（`sidestore://`）：打开首页。
//   - `pairing` / `certificate` / `appbackupresponse` / `enable-jit`：
//     对应服务尚未落地（配对文件导出、证书导出、备份回调、JIT），
//     返回 false 并记日志，不假装已处理。
// 导航目标（`AutomationDestination`）由调用方（Wave 7 的路由层）经
// `setNavigator` 接线；未接线时导航类深链返回 false 并记日志。
//
// 快捷指令（`performShortcutAction`，9 个动作）：全部派发到真实服务，
// 服务未接线时抛明确的 `AppError`，绝不静默成功；
//   - refreshAll / refreshSelected / refreshMain → RefreshService；
//   - installIPA / downloadIPA：本协议只带 bundleID、不带安装来源，
//     无法凭空安装，抛明确错误（来源须由调用方经深链或安装服务传入）；
//   - getRefreshStatus → RefreshService.refreshStatus；
//   - getNetworkStatus → NetworkProvider.healthCheck；
//   - getCertificateStatus → CertificateService（活动证书状态）；
//   - cancelTask → RefreshService.cancelRefresh。
//
// 四步蜂窝续签工作流（Begin / Continue / Finish + Step，`CellularRenewalStep`）：
// 语义与旧应用的 CellularWorkflowCoordinator 一致——Begin 建会话并以
// 后台任务点火真刷新管线（已有未结束会话时返回现有会话，不重复点火），
// Continue 确认后短轮询等管线到达结束（5 秒窗口），Finish 只在管线已
// 结束时清理会话并返回 true（还在跑时返回 false、不强杀）。
// 差异：新架构的刷新管线（RefreshService）不暴露数据开关挂起点，
// 因此 Step 的 `cellularEnabled` 恒为 true（刷新期间数据保持开启，
// 不向快捷指令索要开关操作）；重复上限 20 次由快捷指令的 Repeat 循环
// 执行，本服务在会话 sequence 超过 20 时同样以 interrupted 收尾。
// AppIntents 实体（Phase 5）调用本服务的三个公开方法。

import Foundation

/// 深链导航目标：自动化服务只描述“去哪”，实际跳转由路由层接线。
///
/// 由 Wave 7 经 `setNavigator` 把每个目标映射到 `AppRouter.Route`。
public enum AutomationDestination: Sendable, Equatable {
    /// 首页。
    case home
    /// 我的应用。
    case apps
    /// 设置。
    case settings
    /// 设置分类详情（关联值为分类标识，如 cert / account）。
    case categoryDetail(String)
    /// 安装页。
    case install
    /// 软件源页。
    case sources
    /// 刷新记录页。
    case history
    /// 健康检查页。
    case health
    /// 账户页。
    case account
    /// 打开指定应用（我的应用页内定位；无应用详情路由时只打开列表页）。
    case openApp(bundleID: String)
}

/// 四步蜂窝续签工作流的一张 Step 纸条。
///
/// 与旧应用的 CellularRenewalWorkflowStep 同字段：`continuation` 同时是
/// 会话标识；`cellularEnabled` 表示快捷指令是否应保持蜂窝数据开启；
/// `finished` 表示本次续签已结束；`state` 为 running / succeeded /
/// failed / interrupted；`taskId` 为会话创建时生成的任务标识；
/// `sequence` 为本会话已发出的纸条序号（首张为 0）。
public struct CellularRenewalStep: Sendable, Equatable {
    /// 接续标识（同时是会话标识）。
    public var continuation: String
    /// 快捷指令是否应保持蜂窝数据开启。
    public var cellularEnabled: Bool
    /// 本次续签是否已结束。
    public var finished: Bool
    /// 显式阶段名：running / succeeded / failed / interrupted。
    public var state: String
    /// 任务标识。
    public var taskId: String
    /// 纸条序号（首张为 0）。
    public var sequence: Int

    /// 创建一张 Step 纸条。
    public init(
        continuation: String,
        cellularEnabled: Bool,
        finished: Bool,
        state: String,
        taskId: String,
        sequence: Int
    ) {
        self.continuation = continuation
        self.cellularEnabled = cellularEnabled
        self.finished = finished
        self.state = state
        self.taskId = taskId
        self.sequence = sequence
    }
}

/// 自动化服务的真实实现。
///
/// 全部依赖均为可选注入：Wave 7 在 `DependencyContainer` 中传入真实服务；
/// 任一依赖缺失时，对应动作抛明确的 `AppError`（服务尚未接线），绝不
/// 静默成功、不写假结果。
public final class LiveStoreAutomationService: AutomationService, @unchecked Sendable {

    /// 四步续签单次会话的最大 Continue 次数（与快捷指令 Repeat 上限一致）。
    private static let maximumContinueCount = 20
    /// Continue 等待管线结束的单次轮询窗口（纳秒）。
    private static let continuePollWindowNanoseconds: UInt64 = 5_000_000_000
    /// Finish 判断管线是否已结束的宽限窗口（纳秒）。
    private static let finishGraceNanoseconds: UInt64 = 250_000_000

    /// 四步续签会话（进程内状态，不落盘；进程退出即丢弃）。
    private struct CellularSession {
        var continuation: String
        var taskId: UUID
        var sequence: Int
        var state: String
        var refreshTask: Task<RefreshAllResult, Error>
    }

    private let refreshService: (any RefreshService)?
    private let installationService: (any InstallationService)?
    private let certificateService: (any CertificateService)?
    private let networkProvider: (any NetworkProvider)?
    private let database: DatabaseStack?
    private let appState: AppState?
    private let logger: UnifiedLogger

    /// 已注册的 URL Scheme 处理器（按注册顺序分发）。
    private var schemeHandlers: [any URLSchemeHandler] = []
    /// 导航回调（Wave 7 接线；为 nil 时导航类深链返回 false）。
    private var navigator: (@Sendable (AutomationDestination) -> Void)?
    /// 四步续签会话（按 continuation 索引）。
    private var cellularSessions: [String: CellularSession] = [:]
    /// 保护 `schemeHandlers` / `navigator` / `cellularSessions` 的锁。
    private let stateLock = NSLock()

    /// 创建一个自动化服务。
    ///
    /// - Parameters:
    ///   - refreshService: 刷新服务；为 nil 时刷新类动作抛“服务尚未接线”。
    ///   - installationService: 安装服务；为 nil 时安装类深链返回 false。
    ///   - certificateService: 证书服务；为 nil 时证书状态查询抛“服务尚未接线”。
    ///   - networkProvider: 网络 Provider；为 nil 时网络状态查询抛“服务尚未接线”。
    ///   - database: 数据库栈；当前仅保留供后续深链（如应用详情）使用。
    ///   - appState: 全局 UI 状态；刷新结果写回此处（`refreshState` /
    ///     `lastRefreshDate` / `lastRefreshErrorCode`），为 nil 时不写回。
    ///   - logger: 统一日志。
    public init(
        refreshService: (any RefreshService)? = nil,
        installationService: (any InstallationService)? = nil,
        certificateService: (any CertificateService)? = nil,
        networkProvider: (any NetworkProvider)? = nil,
        database: DatabaseStack? = nil,
        appState: AppState? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.refreshService = refreshService
        self.installationService = installationService
        self.certificateService = certificateService
        self.networkProvider = networkProvider
        self.database = database
        self.appState = appState
        self.logger = logger
    }

    /// 接线导航回调（Wave 7 由路由层调用；回调内需自行处理 actor 跳转，
    /// 路由器是 `@MainActor` 隔离的）。
    public func setNavigator(_ navigator: (@Sendable (AutomationDestination) -> Void)?) {
        stateLock.withLock {
            self.navigator = navigator
        }
    }

    // MARK: - AutomationService

    /// 处理一个深链 URL。
    ///
    /// 已注册处理器优先（按注册顺序）；无人认领时走内置路由；
    /// 未知 scheme / 未知 host / 依赖缺失时返回 false 并记日志。
    public func handleDeepLink(_ url: URL) async -> Bool {
        for handler in handlersSnapshot() {
            if await handler.handleDeepLink(url) {
                return true
            }
        }
        return await handleBuiltInDeepLink(url)
    }

    /// 执行一个快捷指令动作（9 个动作，见文件头）。
    public func performShortcutAction(_ action: ShortcutAction, bundleID: String?) async throws {
        switch action {
        case .refreshAll:
            _ = try await refreshAllApps()
        case .refreshSelected:
            guard let bundleID, !bundleID.isEmpty else {
                throw AppError.validation(reason: "刷新指定应用需要提供 Bundle ID，当前动作未携带。")
            }
            _ = try await refreshSingleApp(bundleID: bundleID)
        case .refreshMain:
            let mainBundleID = Bundle.main.bundleIdentifier ?? "com.livestore.app"
            _ = try await refreshSingleApp(bundleID: mainBundleID)
        case .installIPA:
            throw AppError.validation(reason: "安装 IPA 需要提供 IPA 文件：快捷指令动作未携带安装来源，请改用深链（install?url=）或在应用内选择文件安装。")
        case .downloadIPA:
            throw AppError.validation(reason: "下载 IPA 需要提供下载链接：快捷指令动作未携带安装来源，请改用深链（install?url=）或在应用内输入链接安装。")
        case .getRefreshStatus:
            try await queryRefreshStatus(bundleID: bundleID)
        case .getNetworkStatus:
            try await queryNetworkStatus()
        case .getCertificateStatus:
            try await queryCertificateStatus()
        case .cancelTask:
            guard let bundleID, !bundleID.isEmpty else {
                throw AppError.validation(reason: "取消任务需要提供 Bundle ID，当前动作未携带。")
            }
            try await cancelRefresh(bundleID: bundleID)
        }
    }

    /// 注册一个 URL Scheme 处理器（保留并按注册顺序分发）。
    public func registerSchemeHandler(_ handler: any URLSchemeHandler) {
        stateLock.withLock {
            schemeHandlers.append(handler)
        }
    }

    // MARK: - 四步蜂窝续签工作流（Begin / Continue / Finish + Step）

    /// 开始一次蜂窝续签：建会话并以后台任务点火真刷新管线，立即返回首张纸条。
    ///
    /// 已有未结束会话时返回现有会话的当前纸条，不重复点火。
    /// 刷新服务未接线时抛错，不建会话。
    public func beginCellularRenewal() async throws -> CellularRenewalStep {
        guard let refreshService else {
            throw AppError.runtime(reason: "蜂窝续签需要刷新服务，当前尚未接线。")
        }
        if let existing = stateLock.withLock({ cellularSessions.values.first(where: { $0.state == "running" }) }) {
            logger.debug("已有未结束的蜂窝续签会话，返回现有会话：\(existing.continuation)", category: .automation)
            return step(for: existing)
        }
        let continuation = UUID().uuidString
        let taskId = UUID()
        let refreshTask = Task {
            try await refreshService.refreshAll()
        }
        let session = CellularSession(
            continuation: continuation,
            taskId: taskId,
            sequence: 0,
            state: "running",
            refreshTask: refreshTask
        )
        stateLock.withLock {
            cellularSessions[continuation] = session
        }
        logger.debug("蜂窝续签会话已创建：\(continuation)", category: .automation)
        return step(for: session)
    }

    /// 继续一次蜂窝续签：确认上一张纸条后，短轮询等管线结束，返回新纸条。
    ///
    /// 未知会话时返回 finished 的拒绝纸条（state 为 interrupted），不抛错；
    /// 会话 sequence 超过上限时同样以 interrupted 收尾。
    public func continueCellularRenewal(continuation: String) async throws -> CellularRenewalStep {
        guard var session = stateLock.withLock({ cellularSessions[continuation] }) else {
            logger.debug("未知蜂窝续签会话，返回拒绝纸条：\(continuation)", category: .automation)
            return CellularRenewalStep(
                continuation: continuation,
                cellularEnabled: true,
                finished: true,
                state: "interrupted",
                taskId: "",
                sequence: 0
            )
        }
        guard session.sequence < Self.maximumContinueCount else {
            logger.debug("蜂窝续签会话超过 Continue 上限，以 interrupted 收尾：\(continuation)", category: .automation)
            session.state = "interrupted"
            stateLock.withLock {
                cellularSessions.removeValue(forKey: continuation)
            }
            return CellularRenewalStep(
                continuation: continuation,
                cellularEnabled: true,
                finished: true,
                state: "interrupted",
                taskId: session.taskId.uuidString,
                sequence: session.sequence
            )
        }
        let finished = await waitForRefresh(task: session.refreshTask, timeoutNanoseconds: Self.continuePollWindowNanoseconds)
        session.sequence += 1
        if finished {
            do {
                let result = try await session.refreshTask.value
                await noteRefreshCompletion(.success(result))
                session.state = result.failureCount == 0 ? "succeeded" : "failed"
            } catch {
                await noteRefreshCompletion(.failure(error))
                session.state = "failed"
            }
        }
        stateLock.withLock {
            cellularSessions[continuation] = session
        }
        return step(for: session)
    }

    /// 结束一次蜂窝续签：管线已结束时清理会话并返回 true；还在跑时返回
    /// false 并保留会话（不强杀管线）。
    ///
    /// 未知会话时返回 false。
    public func finishCellularRenewal(continuation: String) async -> Bool {
        guard let session = stateLock.withLock({ cellularSessions[continuation] }) else {
            return false
        }
        let finished = await waitForRefresh(task: session.refreshTask, timeoutNanoseconds: Self.finishGraceNanoseconds)
        guard finished else {
            logger.debug("蜂窝续签管线仍在运行，Finish 返回 false 并保留会话：\(continuation)", category: .automation)
            return false
        }
        stateLock.withLock {
            cellularSessions.removeValue(forKey: continuation)
        }
        logger.debug("蜂窝续签会话已清理：\(continuation)", category: .automation)
        return true
    }

    // MARK: - 深链内置路由

    /// 内置深链路由（无注册处理器认领时）。
    private func handleBuiltInDeepLink(_ url: URL) async -> Bool {
        guard let scheme = url.scheme, Self.isKnownScheme(scheme) else {
            logger.debug("忽略未知 scheme 的深链：\(url.scheme ?? "(none)")", category: .automation)
            return false
        }
        if url.isFileURL {
            return await handleFileDeepLink(url)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            logger.debug("无法解析深链：\(url.absoluteString)", category: .automation)
            return false
        }
        let host = (components.host ?? "").lowercased()
        let query = queryItems(from: components)
        switch host {
        case "":
            // 空 host（sidestore://）：打开首页。
            return navigate(to: .home)
        case "install":
            guard let downloadURLString = query["url"],
                  let downloadURL = URL(string: downloadURLString) else {
                logger.debug("install 深链缺少 url 参数：\(url.absoluteString)", category: .automation)
                return false
            }
            return await installIPA(from: downloadURL)
        case "refresh":
            if let bundleID = query["bundle-id"] ?? query["bundleid"], !bundleID.isEmpty {
                do {
                    _ = try await refreshSingleApp(bundleID: bundleID)
                    return true
                } catch {
                    logger.debug("refresh 深链失败（\(bundleID)）：\(error.localizedDescription)", category: .automation)
                    return false
                }
            }
            do {
                _ = try await refreshAllApps()
                return true
            } catch {
                logger.debug("refresh 深链失败：\(error.localizedDescription)", category: .automation)
                return false
            }
        case "source":
            guard query["url"] != nil else {
                logger.debug("source 深链缺少 url 参数：\(url.absoluteString)", category: .automation)
                return false
            }
            return navigate(to: .sources)
        case "apps":
            if let bundleID = url.pathComponents.dropFirst().first, !bundleID.isEmpty {
                return navigate(to: .openApp(bundleID: bundleID))
            }
            return navigate(to: .apps)
        case "settings":
            if let category = query["category"], !category.isEmpty {
                return navigate(to: .categoryDetail(category))
            }
            return navigate(to: .settings)
        case "pairing", "certificate", "appbackupresponse", "enable-jit":
            // 对应服务尚未落地（配对文件导出、证书导出、备份回调、JIT），
            // 不假装已处理。
            logger.debug("深链暂不支持（对应服务尚未落地）：\(host)", category: .automation)
            return false
        default:
            logger.debug("未知深链 host：\(host)", category: .automation)
            return false
        }
    }

    /// 文件深链：.ipa 文件经安装管线安装；其他文件返回 false。
    private func handleFileDeepLink(_ url: URL) async -> Bool {
        guard url.pathExtension.lowercased() == "ipa" else {
            logger.debug("文件深链不是 .ipa：\(url.lastPathComponent)", category: .automation)
            return false
        }
        return await installIPA(from: url)
    }

    /// 经安装管线安装一个 IPA（ID 签名安装）；成功返回 true。
    private func installIPA(from sourceURL: URL) async -> Bool {
        guard let installationService else {
            logger.debug("安装服务尚未接线，无法处理安装深链：\(sourceURL.absoluteString)", category: .automation)
            return false
        }
        do {
            let record = try await installationService.install(
                InstallationRequest(sourceURL: sourceURL, target: .sideloaded)
            )
            logger.debug("深链安装完成：\(record.bundleIdentifier)", category: .automation)
            return true
        } catch {
            logger.debug("深链安装失败：\(error.localizedDescription)", category: .automation)
            return false
        }
    }

    /// 经导航回调跳转；未接线时返回 false 并记日志。
    @discardableResult
    private func navigate(to destination: AutomationDestination) -> Bool {
        guard let navigator = stateLock.withLock({ navigator }) else {
            logger.debug("导航回调尚未接线，无法跳转：\(destination)", category: .automation)
            return false
        }
        navigator(destination)
        return true
    }

    // MARK: - 快捷指令动作实现

    /// 刷新全部应用，并把结果写回全局状态。
    private func refreshAllApps() async throws -> RefreshAllResult {
        guard let refreshService else {
            throw AppError.runtime(reason: "刷新服务尚未接线，无法刷新应用。")
        }
        await setRefreshState(.running)
        do {
            let result = try await refreshService.refreshAll()
            await noteRefreshCompletion(.success(result))
            return result
        } catch {
            await noteRefreshCompletion(.failure(error))
            throw asAppError(error)
        }
    }

    /// 刷新单个应用，并把结果写回全局状态。
    private func refreshSingleApp(bundleID: String) async throws -> RefreshResult {
        guard let refreshService else {
            throw AppError.runtime(reason: "刷新服务尚未接线，无法刷新应用。")
        }
        await setRefreshState(.running)
        do {
            let result = try await refreshService.refresh(bundleID: bundleID)
            if result.isSuccess {
                await noteRefreshCompletion(.success(RefreshAllResult(results: [result], finishedAt: result.finishedAt)))
            } else {
                await noteRefreshCompletion(.failure(AppError.runtime(reason: result.errorDescription ?? "刷新失败。")))
            }
            return result
        } catch {
            await noteRefreshCompletion(.failure(error))
            throw asAppError(error)
        }
    }

    /// 取消一个应用的刷新任务。
    private func cancelRefresh(bundleID: String) async throws {
        guard let refreshService else {
            throw AppError.runtime(reason: "刷新服务尚未接线，无法取消任务。")
        }
        do {
            try await refreshService.cancelRefresh(bundleID: bundleID)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.runtime(reason: "取消任务失败：\(error.localizedDescription)")
        }
    }

    /// 查询一个应用的刷新状态：无进行中任务时直接返回；任务失败时抛错；
    /// 其他状态视为正常，不抛错（本协议的动作无返回值）。
    private func queryRefreshStatus(bundleID: String?) async throws {
        guard let bundleID, !bundleID.isEmpty else {
            throw AppError.validation(reason: "查询刷新状态需要提供 Bundle ID，当前动作未携带。")
        }
        guard let refreshService else {
            throw AppError.runtime(reason: "刷新服务尚未接线，无法查询刷新状态。")
        }
        let task: UnifiedTask?
        do {
            task = try await refreshService.refreshStatus(bundleID: bundleID)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.runtime(reason: "查询刷新状态失败：\(error.localizedDescription)")
        }
        guard let task else { return }
        if task.status == .failed {
            let message: String
            if case .failure(let failureMessage) = task.result {
                message = failureMessage
            } else {
                message = "刷新失败（\(task.errorCode ?? "未知错误")）。"
            }
            throw AppError.runtime(reason: message)
        }
    }

    /// 查询网络状态：已连接时直接返回；其他状态抛错（本协议的动作无返回值）。
    private func queryNetworkStatus() async throws {
        guard let networkProvider else {
            throw AppError.network(reason: "网络服务尚未接线，无法查询网络状态。")
        }
        let status = await networkProvider.healthCheck()
        guard status == .connected else {
            throw AppError.network(reason: "设备网络未连接（当前状态：\(status.rawValue)）。")
        }
    }

    /// 查询证书状态：活动证书有效时直接返回；无效或无证书时抛错
    ///（本协议的动作无返回值）。
    private func queryCertificateStatus() async throws {
        guard let certificateService else {
            throw AppError.signing(reason: "证书服务尚未接线，无法查询证书状态。")
        }
        let certificates: [CertificateRecord]
        do {
            certificates = try await certificateService.listCertificates()
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: "无法列出证书：\(error.localizedDescription)")
        }
        guard let active = certificates.first(where: { $0.isActive }) else {
            throw AppError.signing(reason: "没有活动证书，请先导入证书。")
        }
        let status: CertificateStatus
        do {
            status = try await certificateService.certificateStatus(certificateID: active.id)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: "无法查询活动证书状态：\(error.localizedDescription)")
        }
        guard status.isValid else {
            throw AppError.signing(reason: status.reason ?? "活动证书不可用。")
        }
    }

    // MARK: - 四步续签辅助

    /// 由会话建成当前纸条。
    private func step(for session: CellularSession) -> CellularRenewalStep {
        CellularRenewalStep(
            continuation: session.continuation,
            cellularEnabled: true,
            finished: session.state != "running",
            state: session.state,
            taskId: session.taskId.uuidString,
            sequence: session.sequence
        )
    }

    /// 等待一次刷新任务在窗口内结束；超时返回 false（任务本身继续跑）。
    private func waitForRefresh(task: Task<RefreshAllResult, Error>, timeoutNanoseconds: UInt64) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                _ = try? await task.value
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    // MARK: - 全局状态写回

    /// 设置全局刷新状态。
    private func setRefreshState(_ state: RefreshState) async {
        guard let appState else { return }
        await MainActor.run {
            appState.refreshState = state
        }
    }

    /// 把一次刷新的结果写回全局状态（完成时间 / 失败码）。
    ///
    /// 注意：写回前先在锁外把结果拆成 Sendable 值，`MainActor.run` 的闭包
    /// 只捕获这些值，不捕获 `Result` 中的 `Error`（非 Sendable）。
    private func noteRefreshCompletion(_ result: Result<RefreshAllResult, Error>) async {
        guard let appState else { return }
        switch result {
        case .success(let summary):
            let state: RefreshState = summary.failureCount == 0 ? .completed : .failed
            let finishedAt = summary.finishedAt
            // 部分失败时没有单个 AppError 可取码：按“运行时失败”记，
            // 与 AppError.code 的取值集保持一致。
            let errorCode: String? = summary.failureCount == 0 ? nil : AppError.runtime(reason: "").code
            await MainActor.run {
                appState.refreshState = state
                appState.lastRefreshDate = finishedAt
                appState.lastRefreshErrorCode = errorCode
            }
        case .failure(let error):
            let errorCode = asAppError(error).code
            let finishedAt = Date()
            await MainActor.run {
                appState.refreshState = .failed
                appState.lastRefreshDate = finishedAt
                appState.lastRefreshErrorCode = errorCode
            }
        }
    }

    // MARK: - 工具

    /// 已注册处理器的快照（锁内复制，锁外调用，避免持锁 await）。
    private func handlersSnapshot() -> [any URLSchemeHandler] {
        stateLock.withLock { schemeHandlers }
    }

    /// 查询参数表（参数名小写化，便于大小写不敏感匹配）。
    private func queryItems(from components: URLComponents) -> [String: String] {
        components.queryItems?.reduce(into: [String: String]()) {
            if let value = $1.value {
                $0[$1.name.lowercased()] = value
            }
        } ?? [:]
    }

    /// 是否为本应用注册的 scheme（与 `AppRouter.isKnownScheme` 同款）。
    private static func isKnownScheme(_ scheme: String) -> Bool {
        scheme == "livecontainer"
            || scheme == "livestore"
            || scheme == "sidestore"
            || scheme.hasPrefix("sidestore-")
    }

    /// 非 AppError 的异常统一转译为 `AppError.unknown`。
    private func asAppError(_ error: Error) -> AppError {
        if let appError = error as? AppError { return appError }
        return AppError.unknown(reason: error.localizedDescription)
    }
}

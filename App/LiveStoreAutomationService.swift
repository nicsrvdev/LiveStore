// LiveStoreAutomationService.swift — LiveStore Phase 2 Wave 6
//
// 自动化服务的真实实现：深链分发 + 快捷指令动作分发 + 蜂窝续签 Begin/Continue/Finish。
// 替代 Phase 1 的 `NoopAutomationService`；DI 替换点在 Wave 7
//（`DependencyContainer.makeDefault()`）。
//
// 深链（`Automation/AutomationService.swift` 的 `handleDeepLink`）：
// 先问已注册的 `URLSchemeHandler`（按注册顺序），无人认领时走内置路由
//（见 `handleBuiltInDeepLink`）。内置路由认多宿主 scheme
//（`livestore` / `livestore2` / `livestore3`，与 `AppRouter.isKnownScheme`
// 同款）：生产者会把 launch URL 的 scheme 改写为正在运行该容器的宿主
//（`LCSharedUtils.lcUrlSchemes` 三宿主；`UIKit+GuestHooks` 与
// `LCBootstrap` 按 runningLC 拼 `%@://livestore-launch?...`，
// `LCShowSwitchAppConfirmation` 亦改写 scheme 跳另一宿主），故三者
// 同等处理；未知 scheme 返回 false，不静默成功。
// 深链形态（`livestore://`，host 语义沿用旧应用）：
//   - `install?url=<ipa 链接>` / `.ipa` 文件 URL：经 D-11
//     判定安装——询问关或活动侧载 ≥3 直达容器；开且 <3
//     暂存待安装请求，前台呈现目标选择 sheet（取消放弃）。
//   - `refresh[?bundle-id=<id>]`：刷新全部应用，或刷新指定应用。
//   - `source?url=<源链接>`：打开软件源页。
//   - `apps[/<bundleID>]`：打开我的应用页。
//   - `history`：打开刷新记录页（续签完成通知点按直达）。
//   - `settings[?category=<分类>]`：打开设置页（或指定设置分类）。
//   - 空 host（`livestore://`）：打开首页。
//   - `livestore-launch?bundle-name=…[&container-folder-name=…]`：
//     桌面图标 / 跨宿主切换启动客人应用，转调
//     `LCSharedUtils.launchToGuestAppWithURL:`（写 selected 并经典
//     重启动），返回其结果。目标应用隐藏 / 锁定时先走与三击显示
//     相同的设备主人验证门（P8-018 范围外缺口补齐），失败 / 取消
//     不启动并写 `AppState.lastLaunchError` 弹窗反馈；普通应用
//     深链不受影响。
//   - `pairing?url=<file URL>`：导入配对文件（校验落盘 + core
//     生效分流，同一导入路径）；`.plist` 文件 URL 同样导入。
//   - `certificate` / `appbackupresponse` / `enable-jit`：
//     对应服务尚未落地（证书导出、备份回调、JIT），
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
// 蜂窝续签（Begin / Continue / Finish + Step，97 版形态）：
// 由 `CellularWorkflowCoordinator` 承载——Begin 取齐描述文件
// 落盘会话、Continue 确认关数据后只注入、宣布开数据后终局、
// Finish 写历史发通知。本服务只做委托。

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

/// 自动化服务的真实实现。
///
/// 全部依赖均为可选注入：Wave 7 在 `DependencyContainer` 中传入真实服务；
/// 任一依赖缺失时，对应动作抛明确的 `AppError`（服务尚未接线），绝不
/// 静默成功、不写假结果。
public final class LiveStoreAutomationService: AutomationService, @unchecked Sendable {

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
    /// 蜂窝续签协调员；为 nil 时蜂窝动作抛未接线。
    private let workflowCoordinator: CellularWorkflowCoordinator?
    /// `livestore-launch` 深链的客人启动钩子（默认转调
    /// `LCSharedUtils.launchToGuestAppWithURL:`，会写 defaults 并可能
    /// 触发经典重启动；可注入供测试记录调用、不真重启动）。
    private let guestLaunchHandler: @Sendable (URL) -> Bool
    /// 设备主人认证器（深链启动隐藏 / 锁定应用的验证门，
    /// 与三击显示同口径 `.deviceOwnerAuthentication`；可注入供测试）。
    private let authenticator: any DeviceOwnerAuthenticating
    /// 深链目标是否受保护（隐藏 / 锁定）判定：入参为
    /// `bundle-name`（bundle 文件夹名即 relativeBundlePath）。
    /// 默认扫客人记录（plist isHidden / isLocked）并合并数据库
    /// isHidden，与首页合并口径一致；可注入供测试。
    private let guestProtectionLookup: @Sendable (String) async -> Bool
    /// 配对文件导入钩子（DI 接回环 Provider 的导入路径）；为 nil 时
    /// pairing 深链 / .plist 文件返回 false 并记日志，不假装已导入。
    private let pairingImportHandler: (@Sendable (URL) async throws -> Void)?
    /// D-11 判定配置（询问开关）；为 nil 时按默认配置判定。
    private let configuration: Configuration?
    /// 待安装请求队列（深链需要选择时暂存）；为 nil 时
    /// 需要选择的深链返回 false 并记日志，不静默选目标。
    private let pendingInstallCenter: PendingInstallCenter?
    /// 保护 `schemeHandlers` / `navigator` 的锁。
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
    ///   - guestLaunchHandler: `livestore-launch` 启动钩子；nil 用
    ///     `LCSharedUtils.launchToGuestAppWithURL:` 真实现。
    ///   - pairingImportHandler: 配对文件导入钩子；nil 时 pairing
    ///     深链返回 false。
    ///   - logger: 统一日志。
    public init(
        refreshService: (any RefreshService)? = nil,
        installationService: (any InstallationService)? = nil,
        certificateService: (any CertificateService)? = nil,
        networkProvider: (any NetworkProvider)? = nil,
        database: DatabaseStack? = nil,
        appState: AppState? = nil,
        workflowCoordinator: CellularWorkflowCoordinator? = nil,
        guestLaunchHandler: (@Sendable (URL) -> Bool)? = nil,
        authenticator: any DeviceOwnerAuthenticating = LiveDeviceOwnerAuthenticator(),
        guestProtectionLookup: (@Sendable (String) async -> Bool)? = nil,
        pairingImportHandler: (@Sendable (URL) async throws -> Void)? = nil,
        configuration: Configuration? = nil,
        pendingInstallCenter: PendingInstallCenter? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.refreshService = refreshService
        self.installationService = installationService
        self.certificateService = certificateService
        self.networkProvider = networkProvider
        self.database = database
        self.appState = appState
        self.workflowCoordinator = workflowCoordinator
        self.guestLaunchHandler = guestLaunchHandler ?? { url in
            LCSharedUtils.launchToGuestApp(with: url)
        }
        self.authenticator = authenticator
        self.guestProtectionLookup = guestProtectionLookup ?? { bundleName in
            await Self.isProtectedGuest(bundleName: bundleName, database: database)
        }
        self.pairingImportHandler = pairingImportHandler
        self.configuration = configuration
        self.pendingInstallCenter = pendingInstallCenter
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
                throw AppError.validation(reason: LocalizedText.string("automation.error.refreshAppMissingBundleID"))
            }
            _ = try await refreshSingleApp(bundleID: bundleID)
        case .refreshMain:
            let mainBundleID = Bundle.main.bundleIdentifier ?? "com.livestore.app"
            _ = try await refreshSingleApp(bundleID: mainBundleID)
        case .installIPA:
            throw AppError.validation(reason: LocalizedText.string("automation.error.installIPAMissingFile"))
        case .downloadIPA:
            throw AppError.validation(reason: LocalizedText.string("automation.error.downloadIPAMissingURL"))
        case .getRefreshStatus:
            try await queryRefreshStatus(bundleID: bundleID)
        case .getNetworkStatus:
            try await queryNetworkStatus()
        case .getCertificateStatus:
            try await queryCertificateStatus()
        case .cancelTask:
            guard let bundleID, !bundleID.isEmpty else {
                throw AppError.validation(reason: LocalizedText.string("automation.error.cancelTaskMissingBundleID"))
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

    // MARK: - 蜂窝续签 Begin / Continue / Finish

    /// 开始蜂窝续签：协调员建会话并点火取文件段，立即
    /// 返回首张纸条。协调员 / 刷新服务未接线时抛错。
    public func beginCellularRenewal() async throws -> CellularRenewalStep {
        guard let workflowCoordinator, let refreshService else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.cellularWorkflowNotWired"))
        }
        await setRefreshState(.running)
        return workflowCoordinator.beginCellular {
            try await refreshService.prepareCellularRefreshAll()
        }
    }

    /// 继续蜂窝续签：调用即确认已按上一张纸条设定完
    /// 蜂窝数据，返回下一张纸条；终局时同步刷新状态。
    public func continueCellularRenewal(continuation: String) async throws -> CellularRenewalStep {
        guard let workflowCoordinator, let refreshService else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.cellularWorkflowNotWired"))
        }
        let step = await workflowCoordinator.continueCellular(
            continuation: continuation
        ) { batch in
            await refreshService.injectPreparedCellularRefresh(batch)
        }
        if step.finished {
            await setRefreshState(step.state == "succeeded" ? .completed : .failed)
        }
        return step
    }

    /// 结束蜂窝续签：写历史 + 发一次通知并清理会话，
    /// 返回是否已收尾；会话进行中返回 false 保留会话。
    public func finishCellularRenewal(continuation: String) async -> Bool {
        guard let workflowCoordinator, let refreshService else { return false }
        return await workflowCoordinator.finishCellular(
            continuation: continuation
        ) { snapshots in
            await refreshService.finalizeCellularRefresh(results: snapshots)
        }
    }

    // MARK: - 深链内置路由

    /// 内置深链路由（无注册处理器认领时）。
    private func handleBuiltInDeepLink(_ url: URL) async -> Bool {
        // 文件 URL（.ipa 安装 / .plist 配对导入）先于 scheme 门：
        // file scheme 不在多宿主 scheme 之列。
        if url.isFileURL {
            return await handleFileDeepLink(url)
        }
        guard let scheme = url.scheme, Self.isKnownScheme(scheme) else {
            logger.debug("忽略未知 scheme 的深链：\(url.scheme ?? "(none)")", category: .automation)
            return false
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            logger.debug("无法解析深链：\(url.absoluteString)", category: .automation)
            return false
        }
        let host = (components.host ?? "").lowercased()
        let query = queryItems(from: components)
        switch host {
        case "":
            // 空 host（livestore://）：打开首页。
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
                    logger.error(error, context: "refresh 深链失败（\(bundleID)）", category: .automation)
                    return false
                }
            }
            do {
                _ = try await refreshAllApps()
                return true
            } catch {
                logger.error(error, context: "refresh 深链失败", category: .automation)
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
        case "history":
            return navigate(to: .history)
        case "settings":
            if let category = query["category"], !category.isEmpty {
                return navigate(to: .categoryDetail(category))
            }
            return navigate(to: .settings)
        case "livestore-launch":
            // 桌面图标 / 跨宿主切换：目标隐藏 / 锁定时先过设备
            // 主人验证门（与三击显示相同），失败 / 取消不启动
            // 并给可见反馈；普通应用直达启动核心（解析
            // bundle-name / container-folder-name、写 selected、
            // 经典重启动），其返回值即处理结果，失败不假装成功。
            if let bundleName = query["bundle-name"], !bundleName.isEmpty,
               await guestProtectionLookup(bundleName) {
                guard await authenticateForProtectedLaunch() else {
                    return false
                }
            }
            let launched = guestLaunchHandler(url)
            if !launched {
                logger.warning("livestore-launch 深链未启动客人应用：\(url.absoluteString)", category: .automation)
            }
            return launched
        case "pairing":
            guard let fileURLString = query["url"],
                  let fileURL = URL(string: fileURLString),
                  fileURL.isFileURL else {
                logger.debug("pairing 深链缺少 file URL 参数：\(url.absoluteString)", category: .automation)
                return false
            }
            return await importPairingFile(from: fileURL)
        case "certificate", "appbackupresponse", "enable-jit":
            // 对应服务尚未落地（证书导出、备份回调、JIT），
            // 不假装已处理。
            logger.debug("深链暂不支持（对应服务尚未落地）：\(host)", category: .automation)
            return false
        default:
            logger.debug("未知深链 host：\(host)", category: .automation)
            return false
        }
    }

    /// 文件深链：.ipa 文件经安装管线安装；.plist 文件按配对文件
    /// 导入；其他文件返回 false。
    private func handleFileDeepLink(_ url: URL) async -> Bool {
        switch url.pathExtension.lowercased() {
        case "ipa":
            return await installIPA(from: url)
        case "plist":
            return await importPairingFile(from: url)
        default:
            logger.debug("不支持的文件深链：\(url.lastPathComponent)", category: .automation)
            return false
        }
    }

    /// 受保护客人判定（默认实现）：同名 bundle 任一根下隐藏 /
    /// 锁定即受保护（保守取或）；plist 未标记时再合并数据库
    /// isHidden。找不到目标返回 false——启动核心会如实失败，
    /// 不在此假装拦截或放行受保护应用。
    private static func isProtectedGuest(
        bundleName: String,
        database: DatabaseStack?
    ) async -> Bool {
        let matches = GuestAppRecord.scanAll(paths: .standard)
            .filter { $0.relativeBundlePath == bundleName }
        if matches.contains(where: { $0.isHidden || $0.isLocked }) {
            return true
        }
        guard let database else { return false }
        for match in matches {
            if let record = try? await database.installedAppRecord(bundleID: match.id),
               record.isHidden {
                return true
            }
        }
        return false
    }

    /// 深链启动受保护应用的验证门：与三击显示相同的
    /// `.deviceOwnerAuthentication`（面容 / 指纹 + 设备密码
    /// 回退，未设密码视为通过）。失败 / 取消写
    /// `AppState.lastLaunchError`（根视图弹窗呈现），不静默。
    private func authenticateForProtectedLaunch() async -> Bool {
        switch await authenticator.authenticate(
            reason: LocalizedText.string("automation.auth.launchReason")
        ) {
        case .authenticated:
            return true
        case .cancelled:
            await reportLaunchAuthFailure(
                LocalizedText.string("automation.auth.launchCancelled")
            )
            return false
        case .failed(let detail):
            await reportLaunchAuthFailure(
                LocalizedText.string(
                    "automation.auth.launchFailed", detail ?? ""
                )
            )
            return false
        }
    }

    /// 把深链启动验证失败写进全局状态供根视图弹窗；无
    /// appState 接线时至少记日志，不静默吞掉。
    private func reportLaunchAuthFailure(_ message: String) async {
        logger.error(presentedMessage: message, context: "livestore-launch 验证未通过，未启动", category: .automation)
        guard let appState else { return }
        await MainActor.run {
            appState.lastLaunchError = message
        }
    }

    /// 经导入钩子导入配对文件；未接线或导入失败返回 false 并记
    /// 明确日志，不假装已导入。
    private func importPairingFile(from fileURL: URL) async -> Bool {
        guard let pairingImportHandler else {
            logger.debug("配对导入尚未接线，无法导入：\(fileURL.lastPathComponent)", category: .automation)
            return false
        }
        do {
            try await pairingImportHandler(fileURL)
            logger.debug("配对文件已导入：\(fileURL.lastPathComponent)", category: .automation)
            return true
        } catch {
            logger.error(error, context: "配对文件导入失败", category: .automation)
            return false
        }
    }

    /// 深链安装：先经 D-11 判定（与文件 / 链接入口同一套
    /// 判断）。直达目标时立即经安装管线安装；需要选择时
    /// 暂存待安装请求，由前台根视图呈现选择 sheet，用户
    /// 取消即放弃——深链本身已受理，返回 true。
    private func installIPA(from sourceURL: URL) async -> Bool {
        guard let installationService else {
            logger.debug("安装服务尚未接线，无法处理安装深链：\(sourceURL.absoluteString)", category: .automation)
            return false
        }
        let resolver = InstallTargetResolver(
            configuration: configuration ?? Configuration(),
            database: database
        )
        switch await resolver.decision() {
        case .needsChoice:
            guard let pendingInstallCenter else {
                logger.debug("待安装队列尚未接线，无法暂存深链安装：\(sourceURL.absoluteString)", category: .automation)
                return false
            }
            await MainActor.run {
                pendingInstallCenter.enqueue(sourceURL: sourceURL)
            }
            logger.debug("深链安装已暂存，等待用户选择目标：\(sourceURL.absoluteString)", category: .automation)
            return true
        case .direct(let target):
            do {
                let record = try await installationService.install(
                    InstallationRequest(sourceURL: sourceURL, target: target)
                )
                logger.debug("深链安装完成：\(record.bundleIdentifier)", category: .automation)
                return true
            } catch {
                logger.error(error, context: "深链安装失败", category: .automation)
                return false
            }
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
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshServiceNotWiredForRefresh"))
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
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshServiceNotWiredForRefresh"))
        }
        await setRefreshState(.running)
        do {
            let result = try await refreshService.refresh(bundleID: bundleID)
            if result.isSuccess {
                await noteRefreshCompletion(.success(RefreshAllResult(results: [result], finishedAt: result.finishedAt)))
            } else {
                await noteRefreshCompletion(.failure(AppError.runtime(reason: result.errorDescription ?? LocalizedText.string("refresh.error.failed"))))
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
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshServiceNotWiredForCancel"))
        }
        do {
            try await refreshService.cancelRefresh(bundleID: bundleID)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.cancelTaskFailed", error.localizedDescription))
        }
    }

    /// 查询一个应用的刷新状态：无进行中任务时直接返回；任务失败时抛错；
    /// 其他状态视为正常，不抛错（本协议的动作无返回值）。
    private func queryRefreshStatus(bundleID: String?) async throws {
        guard let bundleID, !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("automation.error.refreshStatusMissingBundleID"))
        }
        guard let refreshService else {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshServiceNotWiredForStatus"))
        }
        let task: UnifiedTask?
        do {
            task = try await refreshService.refreshStatus(bundleID: bundleID)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.runtime(reason: LocalizedText.string("automation.error.refreshStatusQueryFailed", error.localizedDescription))
        }
        guard let task else { return }
        if task.status == .failed {
            let message: String
            if case .failure(let failureMessage) = task.result {
                message = failureMessage
            } else {
                message = LocalizedText.string("automation.error.refreshFailedWithCode", task.errorCode ?? LocalizedText.string("automation.error.unknownError"))
            }
            throw AppError.runtime(reason: message)
        }
    }

    /// 查询网络状态：已连接时直接返回；其他状态抛错（本协议的动作无返回值）。
    private func queryNetworkStatus() async throws {
        guard let networkProvider else {
            throw AppError.network(reason: LocalizedText.string("automation.error.networkServiceNotWired"))
        }
        let status = await networkProvider.healthCheck()
        guard status == .connected else {
            throw AppError.network(reason: LocalizedText.string("automation.error.networkNotConnected", status.rawValue))
        }
    }

    /// 查询证书状态：活动证书有效时直接返回；无效或无证书时抛错
    ///（本协议的动作无返回值）。
    private func queryCertificateStatus() async throws {
        guard let certificateService else {
            throw AppError.signing(reason: LocalizedText.string("automation.error.certificateServiceNotWired"))
        }
        let certificates: [CertificateRecord]
        do {
            certificates = try await certificateService.listCertificates()
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: LocalizedText.string("automation.error.listCertificatesFailed", error.localizedDescription))
        }
        guard let active = certificates.first(where: { $0.isActive }) else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
        }
        let status: CertificateStatus
        do {
            status = try await certificateService.certificateStatus(certificateID: active.id)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: LocalizedText.string("automation.error.certificateStatusQueryFailed", error.localizedDescription))
        }
        guard status.isValid else {
            throw AppError.signing(reason: status.reason ?? LocalizedText.string("automation.error.activeCertificateUnavailable"))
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

    /// 是否为多宿主 scheme 之一（与 `AppRouter.isKnownScheme` 同款；
    /// 生产者按 runningLC 改写 launch URL 的 scheme，见文件头）。
    private static func isKnownScheme(_ scheme: String) -> Bool {
        scheme == "livestore" || scheme == "livestore2" || scheme == "livestore3"
    }

    /// 非 AppError 的异常统一转译为 `AppError.unknown`。
    private func asAppError(_ error: Error) -> AppError {
        if let appError = error as? AppError { return appError }
        return AppError.unknown(reason: error.localizedDescription)
    }
}

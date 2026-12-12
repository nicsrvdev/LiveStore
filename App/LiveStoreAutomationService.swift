// LiveStoreAutomationService.swift
//
// 自动化服务的真实实现：深链分发（`handleDeepLink`）。
// 快捷指令动作由 AppIntents 直接调用各服务与
// `CellularWorkflowCoordinator`，不经本服务。
//
// 深链认多宿主 scheme（`livestore` / `livestore2` /
// `livestore3`，与 `AppRouter.isKnownScheme` 同款）：生产者
// 会把 launch URL 的 scheme 改写为正在运行该容器的宿主，
// 故三者同等处理；未知 scheme 返回 false，不静默成功。
// 深链形态（`livestore://`，host 语义沿用旧应用）：
//   - `install?url=<ipa 链接>` / `.ipa` 文件 URL：恒直达容器
//     （P8-050 固定分流，后台无 UI 可弹选择）。
//   - `refresh[?bundle-id=<id>]`：刷新全部应用，或刷新指定应用。
//   - `source?url=<源链接>`：添加软件源并打开软件源页。
//   - `apps[/<bundleID>]`：打开我的应用页。
//   - `history`：打开刷新记录页（续签完成通知点按直达）。
//   - `settings[?category=<分类>]`：打开设置页（或指定设置分类）。
//   - 空 host（`livestore://`）：打开首页。
//   - `livestore-launch?bundle-name=…[&container-folder-name=…]`：
//     桌面图标 / 跨宿主切换启动客人应用；目标应用隐藏 /
//     锁定时先走设备主人验证门，失败 / 取消不启动并写
//     `AppState.lastLaunchError` 弹窗反馈。
//   - `pairing?url=<file URL>`：导入配对文件；`.plist`
//     文件 URL 同样导入。
//   - `enable-jit?bundle-id=<id>`：为指定应用启用 JIT。
// 导航目标（`AutomationDestination`）由路由层经
// `setNavigator` 接线；未接线时导航类深链返回 false 并记日志。

import Foundation

/// 深链导航目标：自动化服务只描述“去哪”，实际跳转由路由层接线。
///
/// 路由层经 `setNavigator` 把每个目标映射到 `AppRouter.Route`。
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
/// 全部依赖均为可选注入：`DependencyContainer` 传入真实服务；
/// 任一依赖缺失时，对应动作抛明确的 `AppError`（服务尚未接线），绝不
/// 静默成功、不写假结果。
public final class LiveStoreAutomationService: AutomationService, @unchecked Sendable {

    private let refreshService: (any RefreshService)?
    private let installationService: (any InstallationService)?
    private let database: DatabaseStack?
    private let appState: AppState?
    private let logger: UnifiedLogger

    /// 已注册的 URL Scheme 处理器（按注册顺序分发）。
    /// 导航回调（路由层接线；为 nil 时导航类深链返回 false）。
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
    /// `source?url=` 深链添加源钩子；nil 时该深链返回 false。
    private let sourceAddHandler: (@Sendable (URL) async throws -> Void)?
    /// `enable-jit?bundle-id=` 深链钩子；nil 时该深链返回 false。
    private let jitEnableHandler: (@Sendable (String) async throws -> Void)?
    /// 保护 `navigator` 的锁。
    private let stateLock = NSLock()

    /// 创建一个自动化服务。
    ///
    /// - Parameters:
    ///   - refreshService: 刷新服务；为 nil 时刷新类动作抛“服务尚未接线”。
    ///   - installationService: 安装服务；为 nil 时安装类深链返回 false。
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
        database: DatabaseStack? = nil,
        appState: AppState? = nil,
        workflowCoordinator: CellularWorkflowCoordinator? = nil,
        guestLaunchHandler: (@Sendable (URL) -> Bool)? = nil,
        authenticator: any DeviceOwnerAuthenticating = LiveDeviceOwnerAuthenticator(),
        guestProtectionLookup: (@Sendable (String) async -> Bool)? = nil,
        pairingImportHandler: (@Sendable (URL) async throws -> Void)? = nil,
        sourceAddHandler: (@Sendable (URL) async throws -> Void)? = nil,
        jitEnableHandler: (@Sendable (String) async throws -> Void)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.refreshService = refreshService
        self.installationService = installationService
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
        self.sourceAddHandler = sourceAddHandler
        self.jitEnableHandler = jitEnableHandler
        self.logger = logger
    }

    /// 接线导航回调（由路由层调用；回调内需自行处理 actor 跳转，
    /// 路由器是 `@MainActor` 隔离的）。
    public func setNavigator(_ navigator: (@Sendable (AutomationDestination) -> Void)?) {
        stateLock.withLock {
            self.navigator = navigator
        }
    }

    // MARK: - AutomationService

    /// 处理一个深链 URL。
    ///
    /// 未知 scheme / 未知 host / 依赖缺失时返回 false 并记日志。
    public func handleDeepLink(_ url: URL) async -> Bool {
        await handleBuiltInDeepLink(url)
    }

    /// 执行一个快捷指令动作（9 个动作，见文件头）。
 
    /// 注册一个 URL Scheme 处理器（保留并按注册顺序分发）。
 
    // MARK: - 蜂窝续签 Begin / Continue / Finish

    /// 开始蜂窝续签：协调员建会话并点火取文件段，立即
    /// 返回首张纸条。协调员 / 刷新服务未接线时抛错。
 
    /// 继续蜂窝续签：调用即确认已按上一张纸条设定完
    /// 蜂窝数据，返回下一张纸条；终局时同步刷新状态。
 
    /// 结束蜂窝续签：写历史 + 发一次通知并清理会话，
    /// 返回是否已收尾；会话进行中返回 false 保留会话。
 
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
            guard let sourceURLString = query["url"],
                  let sourceURL = URL(string: sourceURLString),
                  sourceURL.scheme != nil else {
                logger.debug("source 深链缺少 url 参数：\(url.absoluteString)", category: .automation)
                return false
            }
            guard let sourceAddHandler else {
                logger.debug("源管理尚未接线，无法处理 source 深链", category: .automation)
                return false
            }
            do {
                try await sourceAddHandler(sourceURL)
            } catch {
                logger.error(error, context: "source 深链添加源失败", category: .automation)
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
        case "enable-jit":
            guard let bundleID = query["bundle-id"] ?? query["bundleId"],
                  !bundleID.isEmpty else {
                logger.debug("enable-jit 深链缺少 bundle-id 参数：\(url.absoluteString)", category: .automation)
                return false
            }
            guard let jitEnableHandler else {
                logger.debug("JIT 服务尚未接线，无法处理 enable-jit 深链", category: .automation)
                return false
            }
            do {
                try await jitEnableHandler(bundleID)
                return true
            } catch {
                logger.error(error, context: "enable-jit 深链失败（\(bundleID)）", category: .automation)
                return false
            }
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

    /// 深链安装（P8-050 固定分流）：深链 / 快捷指令「安装 IPA」
    /// 恒直达容器（.guest），后台无 UI 可弹选择；失败记日志
    /// 返回 false（深链本身已受理的语义不变）。
    private func installIPA(from sourceURL: URL) async -> Bool {
        guard let installationService else {
            logger.debug("安装服务尚未接线，无法处理安装深链：\(sourceURL.absoluteString)", category: .automation)
            return false
        }
        // 文件 App 原地打开（LSSupportsOpeningDocumentsInPlace）
        // 给的是安全作用域 URL：先在作用域内拷到临时目录，
        // 再走安装管线，否则管线读不到文件。
        var effectiveURL = sourceURL
        if sourceURL.isFileURL {
            let didStart = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }
            let staged = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "shared-\(UUID().uuidString)-\(sourceURL.lastPathComponent)"
                )
            do {
                try FileManager.default.copyItem(at: sourceURL, to: staged)
                effectiveURL = staged
            } catch {
                logger.error(error, context: "分享 IPA 暂存失败", category: .automation)
                return false
            }
        }
        // 暂存副本用完即删（成功失败都删），不靠系统清临时目录。
        defer {
            if effectiveURL != sourceURL {
                try? FileManager.default.removeItem(at: effectiveURL)
            }
        }
        do {
            let record = try await installationService.install(
                InstallationRequest(sourceURL: effectiveURL, target: .guest)
            )
            logger.debug("深链安装完成：\(record.bundleIdentifier)", category: .automation)
            return true
        } catch {
            logger.error(error, context: "深链安装失败", category: .automation)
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
 
    /// 查询一个应用的刷新状态：无进行中任务时直接返回；任务失败时抛错；
    /// 其他状态视为正常，不抛错（本协议的动作无返回值）。
 
    /// 查询网络状态：已连接时直接返回；其他状态抛错（本协议的动作无返回值）。
 
    /// 查询证书状态：活动证书有效时直接返回；无效或无证书时抛错
    ///（本协议的动作无返回值）。
 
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

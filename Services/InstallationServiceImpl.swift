// InstallationServiceImpl.swift
//
// 管线顺序 receive → parse → check → sign → install → verify → record，
// 每阶段进度经 Core `TaskManager` 上报；任一阶段失败即抛 `AppError`，
// 绝不静默成功、不写假记录。
// Guest 与 ID 签名安装走同一条管线，差异见各阶段注释：
// Guest 不重签、直接落盘到应用目录；ID 签名安装重签后经设备层安装
// （设备步是 Phase 4 的 seam，见 `installSideloaded`）。
// 依赖约定：`SecureArchive` / `BundleIDValidator` 由 Wave 3 提供，
// `DatabaseStack.recordInstallation` 由 Wave 5 提供，均按约定名调用。

import Foundation

/// 统一安装服务实现。
public actor InstallationServiceImpl: InstallationService {

    /// 免费 Apple ID 在 7 天内最多注册的 App ID 数量（base `Team.maximumFreeAppIDs`）。
    ///
    /// 注意：门户 App ID 总数只能通过 DeveloperPortal 的 `fetchAppIDs` 查到，
    /// Phase 2 的协议层没有向安装层暴露该查询（`CertificateService` /
    /// `SigningEngine` 均无 App ID 列表方法），因此 `check(metadata:target:)`
    /// 只能验证门户会话与证书这两个前置条件；真正的上限在重签配给阶段由
    /// 签名引擎（DeveloperPortal 配给）强制执行，超限时门户返回 9120 错误，
    /// 由 `sign(ipaURL:options:)` 原样抛出，绝不静默成功、不写假记录。
    /// 若后续协议补上 App ID 列表查询，`check` 应在此处补齐计数校验：
    /// 已注册数达到上限时抛出点名 10 个 / 7 天上限的 `AppError`。
    public static let maximumFreeAppIDs = 10

    private let ipaService: IPAService
    private let signingEngine: SigningEngine
    private let certificateService: CertificateService
    private let database: DatabaseStack
    private let taskManager: TaskManager
    private let networkProvider: NetworkProvider?
    private let configuration: Configuration
    private let logger: UnifiedLogger
    /// 设备主人认证器（覆盖隐藏 / 锁定客人应用前的验证门，
    /// 与三击显示同口径；可注入供测试）。
    private let authenticator: any DeviceOwnerAuthenticating
    /// 自装挂起器（P8-036）：自装时在安装请求前武装挂起。
    /// DI 注入带保活停 / 恢复闭包的真机实现；nil 时首次
    /// 自装现造无保活接线的真机实现（不静默跳过挂起）。
    private var selfInstallSuspender: (any SelfInstallSuspending)?
    /// 蜂窝数据开关执行方（P8-048）：侧载设备请求前后经
    /// 单指令关 / 开蜂窝 转跳开关数据。DI 注入真机
    /// 实现；nil 时不开关、保持现状（不现造）。
    private let cellularDataToggler: (any CellularDataToggling)?
    /// 宿主 bundle ID 提供者（自装判定用；可注入供测试，
    /// 生产读 Bundle.main）。
    private let hostBundleIdentifierProvider:
        @Sendable () -> String?

    /// 测试注入：Guest 应用落盘目录（生产用 App Group 容器内目录，见 `appsDirectory()`）。
    private let appsDirectoryOverride: URL?
    /// 测试注入：临时 staging 根目录（生产用系统 tmp，见 `stagingRoot()`）。
    private let stagingRootOverride: URL?

    /// 管线阶段回调（Phase 7 Wave 2 下载步进卡接线）：阶段字符串
    /// 与步进卡模型的 advance(stage:) 同源（preparing / downloading /
    /// signing / installing / finishing），DI 接到刷新中心 Store；
    /// 本层不引用 Features 类型，只报阶段名。
    private var stageHandler: (@Sendable (String) async -> Void)?

    /// 下载进度回调（Phase 7 Wave 2）：http(s) 下载期间按任务 id
    /// 报真实字节进度（已写字节、总字节；总长未知时总字节为
    /// nil），下载结束/失败报 nil 清除；DI 写进
    /// AppState.downloadProgressByTask 供首页细线读取。
    private var downloadProgressHandler: (@Sendable (UUID, DownloadTaskProgress?) async -> Void)?

    /// 安装完成回调（批次 2 Widget 发布接线）：整条管线成功落盘
    /// 记录后调用一次，DI 接到小组件数据发布；失败 / 取消不调用。
    private var installCompletionHandler: (@Sendable () async -> Void)?

    /// 安装结果回调（通知接线）：整条管线成功报
    /// (应用名, 版本, nil)，失败（非用户取消）报
    /// (应用名?, 版本?, 失败文案)；用户取消不报（不发
    /// 噪音通知）。版本为 IPA 元数据实读的
    /// 「版本号 (构建号)」，未知为 nil 不编造。DI 接到
    /// RenewalNotificationService.handleInstallOutcome。
    private var installOutcomeHandler:
        (@Sendable (String?, String?, String?) async -> Void)?

    /// 侧载设备请求前挂点（自动回环下载推迟）：下载 / 签名
    /// 完成、真正发设备安装请求前调用；DI 接到自动回环
    /// 协调器（已 arm 时跳单指令开回环并确认，未 arm 无
    /// 操作）。抛错则诚实失败、不发设备请求。客人安装不经
    /// 此挂点（不走设备请求）。
    private var beforeSideloadDeviceInstall:
        (@Sendable () async throws -> Void)?

    /// 导入前自动获取证书回调（P8-027）：ID 签名检查发现
    /// 无可用活动证书时调用，DI 接到账户 VM 的
    /// `ensureCertificateIfNeeded(.beforeInstall)`；返回
    /// nil 表示已就绪，否则为真实原因文案（未登录 / 会话
    /// 过期 / 退避 / 同步失败）。本层不引用 Features 类型。
    private let ensureCertificateHandler:
        (@Sendable () async -> String?)?

    /// 装机槽是否被占用（P8-060：只锁真正装机那段——
    /// `installSignedIPA` → verify → record；下载/解析/检查/
    /// 签名并行跑）。为 true 时新到的装机请求进等待队列；
    /// 本次装机结束时所有权传给下一个等待者，队列空时才清掉
    /// （见 `releaseInstallSlot`）。
    private var installSlotTaken = false
    /// 等待进装机槽的安装（FIFO，先来后到）。每项的 continuation
    /// 由 `acquireInstallSlot` 在排队时挂起，轮到时由上一次装机
    /// 的 defer 恢复；等待中被取消或被 `cancelAllInstalls` 清掉时
    /// 以 `CancellationError` 恢复。数组的增删与恢复都在
    /// actor 内完成，一项只会被恢复一次。bundleIdentifier 随
    /// 排队记（前半段已解析出元数据），供源行区分「排队中」
    /// 与「安装中」（P8-050 队列标签）。
    private var installWaiters: [(taskID: UUID, bundleIdentifier: String, continuation: CheckedContinuation<Void, Error>)] = []

    /// 队列里等待进装机槽的安装数（测试与后续 UI 用；正在装机的那次不算）。
    public var queuedInstallCount: Int { installWaiters.count }

    /// 队列里等待进装机槽的安装的 bundle ID 集合（P8-050 队列标签：
    /// 源行据此把「正在安装…」换成「排队中」；正在装机的那次不算）。
    public var queuedBundleIdentifiers: Set<String> {
        Set(installWaiters.map(\.bundleIdentifier))
    }

    /// 排队集合变化回调（P8-050 队列标签）：等待集合每次变化
    /// （入队 / 轮到 / 取消）时同步调用一次；DI 接到源管理
    /// ViewModel，回调内自行跳 MainActor 写回（本层不引用
    /// Features 类型）。
    private var queuedInstallsChangedHandler: (@Sendable (Set<String>) -> Void)?
    /// 正在跑的管线任务（前半段并行下载/签名与后半段装机都算；
    /// `cancelInstall` / `cancelAllInstalls` 只对这里面的任务起作用，
    /// 已结束的任务不在其中，取消它们是无操作）。
    private var activePipelineTaskIDs: Set<UUID> = []
    /// 各任务的下载 delegate（取消时中断对应任务的网络下载）；
    /// 非下载阶段或分步调用（无任务 id）时不在其中。
    private var downloadDelegatesByTask: [UUID: DownloadProgressDelegate] = [:]
    /// 以下五项只作分步驱动/公开阶段方法的回退上下文
    /// （`receive` / `parse` / `record` / `verify` 被单独调用时用）；
    /// P8-060 起整条管线改用按任务传的局部状态，不再读写它们，
    /// 并行管线覆盖它们是无害的（回退路径没有并发生产调用方）。
    /// 当前管线（`install(_:)` 或分步驱动）的任务标识。
    private var activeTaskID: UUID?
    /// 当前管线（`install(_:)` 或分步驱动）的安装请求。
    private var activeRequest: InstallationRequest?
    /// 当前管线解析出的 IPA 元数据。
    private var activeMetadata: IPAMetadata?
    /// 当前管线（ID 签名安装）签名产物内嵌描述文件的
    /// 过期日期，供 `record` 写记录用。sign 阶段从签名
    /// 后 IPA 的 embedded.mobileprovision 实读；读不到
    /// 为 nil（天数如实未知），绝不用证书到期日冒充
    /// （免费账号描述文件约 7 天、证书约 364 天）。
    private var activeProfileExpirationDate: Date?
    /// 当前下载的 delegate（取消时中断网络下载）；非下载阶段为 nil。
    private var activeDownloadDelegate: DownloadProgressDelegate?
    /// 已请求取消的任务标识（阶段检查点据此中止管线）。
    private var cancelledTaskIDs: Set<UUID> = []

    /// 创建一个安装服务。
    ///
    /// - Parameters:
    ///   - ipaService: IPA 解析 / 打包服务。
    ///   - signingEngine: 签名引擎（仅 ID 签名安装使用）。
    ///   - certificateService: 证书服务（ID 签名安装的检查用）。
    ///   - database: 数据库栈（`record` 阶段落盘安装记录）。
    ///   - taskManager: 任务管理器（管线进度上报）。
    ///   - networkProvider: 设备网络 Provider（仅 ID 签名安装的设备步使用；
    ///     为 nil 时设备步明确报错，见 Phase 2 决策 2）。
    public init(
        ipaService: IPAService,
        signingEngine: SigningEngine,
        certificateService: CertificateService,
        database: DatabaseStack,
        taskManager: TaskManager,
        networkProvider: NetworkProvider?,
        configuration: Configuration = Configuration(),
        authenticator: any DeviceOwnerAuthenticating = LiveDeviceOwnerAuthenticator(),
        ensureCertificateHandler: (@Sendable () async -> String?)? = nil,
        selfInstallSuspender: (any SelfInstallSuspending)? = nil,
        cellularDataToggler: (any CellularDataToggling)? = nil,
        hostBundleIdentifierProvider: @escaping @Sendable () -> String? = {
            Bundle.main.bundleIdentifier
        },
        logger: UnifiedLogger = .shared
    ) {
        self.ipaService = ipaService
        self.signingEngine = signingEngine
        self.certificateService = certificateService
        self.database = database
        self.taskManager = taskManager
        self.networkProvider = networkProvider
        self.configuration = configuration
        self.authenticator = authenticator
        self.ensureCertificateHandler = ensureCertificateHandler
        self.selfInstallSuspender = selfInstallSuspender
        self.cellularDataToggler = cellularDataToggler
        self.hostBundleIdentifierProvider = hostBundleIdentifierProvider
        self.logger = logger
        self.appsDirectoryOverride = nil
        self.stagingRootOverride = nil
    }

    /// 测试专用初始化：应用目录与 staging 根目录均注入临时目录，
    /// 使测试完全 hermetic（只写 tmp，不碰 App Group 容器）。
    init(
        ipaService: IPAService,
        signingEngine: SigningEngine,
        certificateService: CertificateService,
        database: DatabaseStack,
        taskManager: TaskManager,
        networkProvider: NetworkProvider?,
        appsDirectory: URL,
        stagingRoot: URL,
        authenticator: any DeviceOwnerAuthenticating = LiveDeviceOwnerAuthenticator(),
        ensureCertificateHandler: (@Sendable () async -> String?)? = nil,
        selfInstallSuspender: (any SelfInstallSuspending)? = nil,
        cellularDataToggler: (any CellularDataToggling)? = nil,
        hostBundleIdentifierProvider: @escaping @Sendable () -> String? = {
            Bundle.main.bundleIdentifier
        },
        logger: UnifiedLogger = .shared
    ) {
        self.ipaService = ipaService
        self.signingEngine = signingEngine
        self.certificateService = certificateService
        self.database = database
        self.taskManager = taskManager
        self.networkProvider = networkProvider
        self.configuration = Configuration()
        self.authenticator = authenticator
        self.ensureCertificateHandler = ensureCertificateHandler
        self.selfInstallSuspender = selfInstallSuspender
        self.cellularDataToggler = cellularDataToggler
        self.hostBundleIdentifierProvider = hostBundleIdentifierProvider
        self.logger = logger
        self.appsDirectoryOverride = appsDirectory
        self.stagingRootOverride = stagingRoot
    }

    /// 设置管线阶段回调（下载步进卡推进用）。
    public func setStageHandler(
        _ handler: (@Sendable (String) async -> Void)?
    ) {
        stageHandler = handler
    }

    /// 设置下载进度回调（首页下载细线用）。
    public func setDownloadProgressHandler(
        _ handler: (@Sendable (UUID, DownloadTaskProgress?) async -> Void)?
    ) {
        downloadProgressHandler = handler
    }

    /// 设置安装完成回调（管线成功一次调用一次；小组件发布用）。
    public func setInstallCompletionHandler(
        _ handler: (@Sendable () async -> Void)?
    ) {
        installCompletionHandler = handler
    }

    /// 设置安装结果回调（成功 / 失败各一次；取消不调用）。
    public func setInstallOutcomeHandler(
        _ handler: (@Sendable (String?, String?, String?) async -> Void)?
    ) {
        installOutcomeHandler = handler
    }

    /// 设置侧载设备请求前挂点（自动回环下载推迟，见
    /// `beforeSideloadDeviceInstall`）。
    public func setBeforeSideloadDeviceInstallHandler(
        _ handler: (@Sendable () async throws -> Void)?
    ) {
        beforeSideloadDeviceInstall = handler
    }

    /// 设置排队集合变化回调（P8-050 队列标签；入队 / 轮到 /
    /// 取消时各调用一次，传当前等待集合）。
    public func setQueuedInstallsChangedHandler(
        _ handler: (@Sendable (Set<String>) -> Void)?
    ) {
        queuedInstallsChangedHandler = handler
    }

    /// 排队集合变化时通知 DI 接线方（源管理 ViewModel）。
    private func emitQueuedInstallsChanged() {
        queuedInstallsChangedHandler?(queuedBundleIdentifiers)
    }

    /// 通知用版本文案：「版本号 (构建号)」；构建号缺失或
    /// 与版本号相同时只报版本号；元数据无版本时 nil。
    private static func versionText(metadata: IPAMetadata?) -> String? {
        guard let version = metadata?.version, !version.isEmpty else {
            return nil
        }
        if let build = metadata?.buildNumber, !build.isEmpty, build != version {
            return "\(version) (\(build))"
        }
        return version
    }

    private func emitStage(_ stage: String) async {
        await stageHandler?(stage)
    }

    /// 取消一次进行中的安装（下载细线 ×）：下载中立即中断
    /// 对应任务的网络下载；排队等装机槽时从队列清掉；装机中
    /// 在下一个检查点中止且不落盘记录。任务已结束或标识
    /// 不在跑的任务里时无操作。
    public func cancelInstall(taskID: UUID) async {
        guard activePipelineTaskIDs.contains(taskID) else { return }
        cancelledTaskIDs.insert(taskID)
        downloadDelegatesByTask[taskID]?.cancel()
        cancelInstallWaiter(taskID: taskID)
        await taskManager.cancel(id: taskID)
        await downloadProgressHandler?(taskID, nil)
    }

    /// 取消全部安装：跑的任务逐个按 `cancelInstall` 处理
    /// （下载中、排队等装机槽、装机中都算；下载细线 × 的
    /// 语义是「取消全部进行中任务」）。等待中的 `install(_:)`
    /// 调用抛 `CancellationError`。
    public func cancelAllInstalls() async {
        for taskID in activePipelineTaskIDs {
            await cancelInstall(taskID: taskID)
        }
    }

    /// 阶段检查点：指定任务已被取消时抛 `CancellationError`。
    private func checkNotCancelled(_ taskID: UUID) throws {
        if cancelledTaskIDs.contains(taskID) {
            throw CancellationError()
        }
    }

    // MARK: - 整条管线
    //
    // P8-060：管线分两段——前半段（下载 → 解析 → 检查 → 签名）
    // 并行跑，后半段（装机 → 验证 → 落盘）串行进装机槽。
    // 各任务的状态（请求 / 元数据 / 描述文件过期日 / 下载
    // delegate）按任务 id 或局部变量传，不再共用单份变量，
    // 否则并行管线会互相覆盖（取消只能取消最后一个、完成
    // 通知拿错应用信息、落盘记录读错元数据）。

    /// 前半段产物：签好待装的 IPA 与写记录要用的信息。
    /// `receiveStagingDir` 是下载暂存目录，签名产物在其中，
    /// 须活到装机段把它拷走，全程由 `install(_:)` 的 defer 清理。
    private struct PreparedInstall {
        var signedURL: URL
        var receiveStagingDir: URL
        var metadata: IPAMetadata
        var profileExpirationDate: Date?
    }

    public func install(_ request: InstallationRequest) async throws -> InstallationRecord {
        let task = await taskManager.submit(type: .install)
        activePipelineTaskIDs.insert(task.id)
        // 禁用空闲超时（真开关）：整个安装期间阻止自动休眠。
        let idleBegan = await IdleTimeoutGuard.shared.begin(configuration: configuration)
        defer {
            Task { @MainActor in IdleTimeoutGuard.shared.end(began: idleBegan) }
            activePipelineTaskIDs.remove(task.id)
            cancelledTaskIDs.remove(task.id)
            downloadDelegatesByTask.removeValue(forKey: task.id)
        }
        await taskManager.setStatus(id: task.id, status: .running)
        await emitStage("preparing")
        var pipelineMetadata: IPAMetadata?
        do {
            let prepared = try await prepareInstall(request, taskID: task.id)
            pipelineMetadata = prepared.metadata
            defer { removeStagingDirectoryIfOurs(prepared.receiveStagingDir) }
            try await acquireInstallSlot(
                taskID: task.id,
                bundleIdentifier: prepared.metadata.bundleIdentifier
            )
            let record = try await finishInstall(prepared, request: request, taskID: task.id)
            await taskManager.setSuccess(id: task.id)
            await emitStage("finishing")
            await downloadProgressHandler?(task.id, nil)
            await installCompletionHandler?()
            await installOutcomeHandler?(
                prepared.metadata.displayName ?? record.bundleIdentifier,
                Self.versionText(metadata: prepared.metadata)
                    ?? record.appVersion,
                nil
            )
            return record
        } catch {
            await downloadProgressHandler?(task.id, nil)
            if cancelledTaskIDs.contains(task.id) {
                // 用户取消：任务记 cancelled（cancelInstall 已置位），
                // 不记失败、不落盘记录，抛 CancellationError 供 UI
                // 回到空闲态而非显示失败。
                await taskManager.cancel(id: task.id)
                throw CancellationError()
            }
            let appError = asAppError(error)
            // 安装失败统一出口：弹窗文案抛给 UI 的同时记 error
            // 日志（含错误码，P8-023；此前安装失败不进日志页）。
            logger.error(appError, context: "安装失败", category: .core)
            await taskManager.setFailure(id: task.id, errorCode: appError.code, message: appError.message)
            await installOutcomeHandler?(
                pipelineMetadata?.displayName ?? pipelineMetadata?.bundleIdentifier,
                Self.versionText(metadata: pipelineMetadata),
                appError.message
            )
            throw appError
        }
    }

    /// 前半段（并行）：下载 → 解析 → 检查 → 签名。
    /// 只用局部状态与按任务记的 delegate，不碰装机槽。
    private func prepareInstall(_ request: InstallationRequest, taskID: UUID) async throws -> PreparedInstall {
        await taskManager.setProgress(id: taskID, progress: 0.10, stage: TaskStage(rawValue: InstallationStage.receive.rawValue))
        let receivedURL = try await receive(request, progressTaskID: taskID)
        try checkNotCancelled(taskID)
        // receive 的 staging 目录在管线结束时清理（安装产物已移出）。
        let receiveStagingDir = receivedURL.deletingLastPathComponent()
        await taskManager.setProgress(id: taskID, progress: 0.25, stage: TaskStage(rawValue: InstallationStage.parse.rawValue))
        let metadata = try await parse(ipaURL: receivedURL)
        try checkNotCancelled(taskID)
        await taskManager.setProgress(id: taskID, progress: 0.40, stage: TaskStage(rawValue: InstallationStage.check.rawValue))
        try await check(metadata: metadata, target: request.target)
        try checkNotCancelled(taskID)
        await taskManager.setProgress(id: taskID, progress: 0.55, stage: TaskStage(rawValue: InstallationStage.sign.rawValue))
        await emitStage("signing")
        let signedURL: URL
        if request.target == .guest {
            // Guest 安装不重签：Guest 应用运行在 LiveContainer 容器内，
            // 由容器自身的启动机制加载，不经过系统安装器，因此不需要
            // Apple 签名；重签只会白白消耗证书与 App ID 名额。
            signedURL = receivedURL
        } else {
            signedURL = try await sign(ipaURL: receivedURL, options: request.signingOptions ?? SigningOptions())
        }
        // 描述文件过期日从签名产物实读（不用证书到期日冒充）；
        // Guest 不重签，没有描述文件，记 nil。
        let profileExpirationDate: Date? = request.target == .guest
            ? nil
            : ProfileExpiration.expirationDate(inSignedIPAAt: signedURL)
        return PreparedInstall(
            signedURL: signedURL,
            receiveStagingDir: receiveStagingDir,
            metadata: metadata,
            profileExpirationDate: profileExpirationDate
        )
    }

    /// 后半段（串行，调用方须已拿到装机槽）：装机 → 验证 → 落盘。
    /// 结束时（成功失败都算）把装机槽传给下一个等待者。
    private func finishInstall(_ prepared: PreparedInstall, request: InstallationRequest, taskID: UUID) async throws -> InstallationRecord {
        defer { releaseInstallSlot() }
        await taskManager.setProgress(id: taskID, progress: 0.75, stage: TaskStage(rawValue: InstallationStage.install.rawValue))
        await emitStage("installing")
        try checkNotCancelled(taskID)
        let bundleID = try await installSignedIPA(prepared.signedURL, target: request.target)
        try checkNotCancelled(taskID)
        await taskManager.setProgress(id: taskID, progress: 0.90, stage: TaskStage(rawValue: InstallationStage.verify.rawValue))
        try await verify(bundleID: bundleID, target: request.target)
        await taskManager.setProgress(id: taskID, progress: 1.0, stage: TaskStage(rawValue: InstallationStage.record.rawValue))
        return try await record(
            bundleID: bundleID,
            taskID: taskID,
            target: request.target,
            metadata: prepared.metadata,
            profileExpirationDate: prepared.profileExpirationDate
        )
    }

    /// 拿装机槽（FIFO）。空闲时直接占用；占用时挂起等待，
    /// 轮到时由上一次装机的 defer 恢复。bundleIdentifier 随
    /// 排队记，供源行区分「排队中」与「安装中」。
    private func acquireInstallSlot(taskID: UUID, bundleIdentifier: String) async throws {
        if !installSlotTaken {
            installSlotTaken = true
            return
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    installWaiters.append((taskID: taskID, bundleIdentifier: bundleIdentifier, continuation: continuation))
                    emitQueuedInstallsChanged()
                }
            } onCancel: {
                Task { await self.cancelInstallWaiter(taskID: taskID) }
            }
        } catch {
            // 等待中被取消（或被 cancelAllInstalls 清掉）：
            // 从未拥有装机槽，无需传给下一位。
            throw error
        }
        // 已轮到：所有权已传给本调用（installSlotTaken 仍为
        // true）。恢复与启动之间的窗口被取消时，把所有权
        // 传给下一位再抛错，否则队列会被永远卡住。
        do {
            try Task.checkCancellation()
        } catch {
            releaseInstallSlot()
            throw error
        }
    }

    /// 把装机槽传给下一个等待者；队列空时清掉占用标志。
    /// 调用方须已结束本次装机（成功失败都算）。
    private func releaseInstallSlot() {
        if let next = installWaiters.first {
            installWaiters.removeFirst()
            // installSlotTaken 保持 true：所有权传给被恢复的等待者，
            // 它的后半段会接管；不要先清掉，否则新调用会插队。
            next.continuation.resume()
            emitQueuedInstallsChanged()
        } else {
            installSlotTaken = false
        }
    }

    /// 排队里取消一项：只在仍在队列时移除并以取消恢复；
    /// 已轮到（已移除）时无操作。移除与恢复在 actor 内
    /// 原子完成，一项只会被恢复一次。
    private func cancelInstallWaiter(taskID: UUID) {
        guard let index = installWaiters.firstIndex(where: { $0.taskID == taskID }) else { return }
        let waiter = installWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
        emitQueuedInstallsChanged()
    }

    // MARK: - 阶段：receive

    public func receive(_ request: InstallationRequest) async throws -> URL {
        try await receive(request, progressTaskID: nil)
    }

    /// receive 的管线内版本：`progressTaskID` 非 nil 时 http(s) 下载
    /// 进度经 downloadProgressHandler 按该任务 id 上报。
    private func receive(
        _ request: InstallationRequest,
        progressTaskID: UUID?
    ) async throws -> URL {
        activeRequest = request
        let staging = try makeStagingDirectory()
        let stagedURL = staging.appendingPathComponent("received.ipa")
        switch request.sourceURL.scheme?.lowercased() {
        case "file":
            guard FileManager.default.isReadableFile(atPath: request.sourceURL.path) else {
                throw AppError.validation(reason: LocalizedText.string("install.error.localFileUnreadable", request.sourceURL.path))
            }
            do {
                try FileManager.default.copyItem(at: request.sourceURL, to: stagedURL)
            } catch {
                throw AppError.storage(reason: LocalizedText.string("install.error.copyToTempFailed", error.localizedDescription))
            }
            return stagedURL
        case "http", "https":
            await emitStage("downloading")
            let downloadedURL: URL
            let response: URLResponse
            do {
                (downloadedURL, response) = try await downloadWithProgress(
                    from: request.sourceURL,
                    progressTaskID: progressTaskID
                )
            } catch {
                if let progressTaskID {
                    await downloadProgressHandler?(progressTaskID, nil)
                }
                throw AppError.network(reason: LocalizedText.string("install.error.downloadFailed", error.localizedDescription))
            }
            if let progressTaskID {
                await downloadProgressHandler?(progressTaskID, nil)
            }
            guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode
                throw AppError.network(reason: LocalizedText.string("install.error.downloadStatusCode", status.map(String.init) ?? LocalizedText.string("install.error.downloadStatusUnknown")))
            }
            do {
                try FileManager.default.moveItem(at: downloadedURL, to: stagedURL)
            } catch {
                throw AppError.storage(reason: LocalizedText.string("install.error.saveDownloadFailed", error.localizedDescription))
            }
            return stagedURL
        default:
            throw AppError.validation(reason: LocalizedText.string("install.error.unsupportedSource", request.sourceURL.absoluteString))
        }
    }

    // MARK: - 阶段：parse

    public func parse(ipaURL: URL) async throws -> IPAMetadata {
        do {
            let metadata = try await ipaService.parseIPA(at: ipaURL)
            activeMetadata = metadata
            return metadata
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: LocalizedText.string("install.error.parseFailed", error.localizedDescription))
        }
    }

    // MARK: - 阶段：check

    public func check(metadata: IPAMetadata, target: InstallationTarget) async throws {
        // 两类安装共有的检查：Bundle ID 必须过 S4 白名单，系统版本必须满足最低要求。
        try validateBundleID(metadata.bundleIdentifier)
        try checkMinimumOSVersion(metadata.minimumOSVersion)
        guard target == .sideloaded else { return }

        // ID 签名安装的额外检查：必须有可用活动证书且有效。
        // 证书库为空不等于未登录（P8-027 真机：已登录删证
        // 后导入被误报「未登录 Apple ID（无门户会话）」，
        // 会话其实完好）——无可用活动证书时先自动获取
        // （已登录空库同步新证），仍无证时按真实原因报错，
        // 不拿空库冒充未登录证据。
        var certificates: [CertificateRecord]
        do {
            certificates = try await certificateService.listCertificates()
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: LocalizedText.string("install.error.listCertificatesFailed", error.localizedDescription))
        }
        var ensureFailureReason: String?
        if !certificates.contains(where: \.isActive),
           let ensureCertificateHandler {
            ensureFailureReason = await ensureCertificateHandler()
            if let refreshed = try? await certificateService
                .listCertificates() {
                certificates = refreshed
            }
        }
        guard !certificates.isEmpty else {
            if let ensureFailureReason {
                throw AppError.validation(reason: LocalizedText.string(
                    "install.error.noCertificateWithReason",
                    ensureFailureReason
                ))
            }
            throw AppError.validation(reason: LocalizedText.string(
                "install.error.noCertificate"
            ))
        }
        guard let active = certificates.first(where: { $0.isActive }) else {
            throw AppError.validation(reason: LocalizedText.string("install.error.noActiveCertificate"))
        }
        let status: CertificateStatus
        do {
            status = try await certificateService.certificateStatus(certificateID: active.id)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: LocalizedText.string("install.error.certificateStatusFailed", error.localizedDescription))
        }
        guard status.isValid else {
            throw AppError.signing(reason: LocalizedText.string("install.error.activeCertificateUnavailable", status.reason ?? LocalizedText.string("cert.status.expiredOrRevoked")))
        }
        // 注意：status.expiryDate 是证书到期日（约 364
        // 天），只用于上面的有效性校验，绝不能当作应用
        // 剩余天数落盘——那是描述文件 ExpirationDate
        // （免费账号约 7 天），sign 阶段从签名产物实读。
        // App ID 上限（免费账号 7 天内最多 maximumFreeAppIDs 个）：
        // 门户 App ID 总数只能通过 DeveloperPortal.fetchAppIDs 查到，Phase 2
        // 的协议层没有向安装层暴露该查询，因此本层无法在 check 阶段直接计数；
        // 上限由签名引擎在配给描述文件时强制执行（超限时门户返回 9120 错误），
        // sign 阶段会把该错误原样抛出，绝不静默成功、不写假记录。
        // 若后续协议补上 App ID 列表查询，应在此处补齐：已注册数达到上限时
        // 抛出点名 10 个 / 7 天上限的 AppError。
    }

    // MARK: - 阶段：sign

    /// 重签（含预签名定制）。
    ///
    /// 四个定制开关（`customizeInfoPlist` / `customizeEntitlements` /
    /// `removeAppExtensions` / `replaceAppIcon`）属于安装管线，不属于签名
    /// 引擎（引擎收到它们会直接抛错）：开关打开时先把 IPA 解到临时目录，
    /// 在解包出的 .app 上做改动，重新打包后再交给引擎；交给引擎时四个
    /// 开关已清掉，引擎只做签名本身。
    /// 注意：Guest 安装不走 sign 阶段（见 `install(_:)`），这些开关只对
    /// ID 签名安装生效。
    /// Info.plist 改写（Wave 6）：`customizeInfoPlist` 为 true 且请求携带了
    /// `newBundleIdentifier` / `displayName` 时，把改写内容写进解包出的
    /// .app（见 `applyInfoPlistCustomization`）；只开开关、不带改写内容
    /// 时仍报精确错误。
    /// Entitlements 改写未落地：旧流程把自定义 Entitlements 合并进签名器
    /// 的描述文件派生 Entitlements，新适配器没有外部 Entitlements 注入
    /// 入口（`SideSignAdapterImpl.signAppBundle` 收到外部数据即抛错），
    /// 合并语义无法在不猜测的前提下复现，故 `customizeEntitlements`
    /// 仍按旧行为报精确错误。
    public func sign(ipaURL: URL, options: SigningOptions) async throws -> URL {
        guard options.customizeInfoPlist || options.customizeEntitlements
                || options.removeAppExtensions || options.replaceAppIcon else {
            return try await signWithEngine(ipaURL: ipaURL, options: options)
        }
        // 先校验能否兑现：缺数据的开关直接报精确错误，不动包体；
        // 绝不把引擎的 throw 当作用户看到的结果。
        if options.customizeInfoPlist && options.newBundleIdentifier == nil && options.displayName == nil {
            throw AppError.validation(reason: LocalizedText.string("install.error.rewriteInfoPlistValuesMissing"))
        }
        if options.customizeEntitlements {
            throw AppError.validation(reason: LocalizedText.string("install.error.rewriteEntitlementsValuesMissing"))
        }
        let extractDir = try makeStagingDirectory()
        defer { removeStagingDirectoryIfOurs(extractDir) }
        do {
            try await SecureArchive.extract(archiveURL: ipaURL, to: extractDir)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.extractFailed", error.localizedDescription))
        }
        let appURL = try findSingleAppBundle(in: extractDir)
        if options.customizeInfoPlist {
            try applyInfoPlistCustomization(to: appURL, options: options)
        }
        if options.removeAppExtensions {
            try removeAppExtensions(from: appURL)
        }
        if options.replaceAppIcon {
            // 更换图标：请求上下文（InstallationRequest / SigningOptions）
            // 目前未携带替换图标——旧流程里图标由用户在自定义界面中选取，
            // 且只随安装记录存放、用于资料库展示，不改包内图标；因此无图
            // 标可用时保持原图标不变，不因此失败安装。后续若请求补上图标
            // 数据，在此处接线（把图标文件写入 .app 内对应位置后重打包）。
            logger.info("未携带替换图标，保持原应用图标。", category: .core)
        }
        let repackedURL: URL
        do {
            repackedURL = try await ipaService.createIPA(from: appURL)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.repackageFailed", error.localizedDescription))
        }
        // 四个定制开关已由本层兑现（或明确报出缺数据），交给引擎时清掉，
        // 否则引擎会因这些开关抛错；其余选项（证书标识、跳过预检）原样保留。
        var engineOptions = options
        engineOptions.customizeInfoPlist = false
        engineOptions.customizeEntitlements = false
        engineOptions.removeAppExtensions = false
        engineOptions.replaceAppIcon = false
        return try await signWithEngine(ipaURL: repackedURL, options: engineOptions)
    }

    /// 直接委托签名引擎（不做任何定制改动）。签名成功后
    /// 从产物 IPA 实读内嵌描述文件过期日，供 record 落盘；
    /// 每次签名都覆盖（含读不到时置 nil），不沿用上一次
    /// 管线的旧值。
    private func signWithEngine(ipaURL: URL, options: SigningOptions) async throws -> URL {
        do {
            let signedURL = try await signingEngine.signIPA(input: ipaURL, options: options)
            activeProfileExpirationDate = ProfileExpiration
                .expirationDate(inSignedIPAAt: signedURL)
            if activeProfileExpirationDate == nil {
                logger.info(
                    "签名产物内嵌描述文件过期日不可读，剩余天数记为未知（不用证书到期日冒充）。",
                    category: .core
                )
            }
            return signedURL
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.signing(reason: LocalizedText.string("install.error.signingFailed", error.localizedDescription))
        }
    }

    /// 移除 .app 内全部应用扩展：删除 PlugIns/*.appex，并同步更新
    /// SC_Info/Manifest.plist 的 SinfReplicationPaths（去掉 PlugIns/ 条目），
    /// 与旧流程 RemoveAppExtensionsOperation 的 removeAll 分支一致。
    /// 没有扩展时什么都不做，不报错。
    private func removeAppExtensions(from appURL: URL) throws {
        let fileManager = FileManager.default
        let plugInsDir = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard fileManager.fileExists(atPath: plugInsDir.path) else { return }
        let extensionURLs: [URL]
        do {
            extensionURLs = try fileManager.contentsOfDirectory(at: plugInsDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "appex" }
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.listExtensionsFailed", error.localizedDescription))
        }
        for extensionURL in extensionURLs {
            do {
                try fileManager.removeItem(at: extensionURL)
            } catch {
                throw AppError.storage(reason: LocalizedText.string("install.error.removeExtensionFailed", extensionURL.lastPathComponent, error.localizedDescription))
            }
        }
        // 同步更新 SC_Info/Manifest.plist（若存在）：去掉 PlugIns/ 条目。
        let manifestURL = appURL.appendingPathComponent("SC_Info", isDirectory: true)
            .appendingPathComponent("Manifest.plist")
        guard fileManager.fileExists(atPath: manifestURL.path),
              let manifest = NSMutableDictionary(contentsOf: manifestURL),
              let paths = manifest["SinfReplicationPaths"] as? [String] else { return }
        manifest["SinfReplicationPaths"] = paths.filter { !$0.hasPrefix("PlugIns/") }
        do {
            try manifest.write(to: manifestURL)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.updateManifestFailed"))
        }
    }

    /// 把 SigningOptions 的改写内容写进已解包的 .app（Info.plist 改写）。
    ///
    /// 语义与旧流程 ResignAppOperation.prepare 一致：CFBundleIdentifier 取
    /// 新值；BGTaskSchedulerPermittedIdentifiers 中属于旧 Bundle ID 前缀的
    /// 条目同步改写；显示名称只写 CFBundleDisplayName。
    /// Bundle ID 改变后旧的 embedded.mobileprovision 失效：主包与各扩展的
    /// 旧描述文件一并删除，签名引擎会按新 Bundle ID 从门户取新的描述文件
    ///（无门户会话时签名阶段明确报错，不用错配的旧描述文件静默签名）。
    /// 扩展（PlugIns/*.appex）的 Bundle ID 按同一前缀规则改写。
    private func applyInfoPlistCustomization(to appURL: URL, options: SigningOptions) throws {
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        guard let plist = NSMutableDictionary(contentsOf: infoPlistURL) else {
            throw AppError.validation(reason: LocalizedText.string("install.error.rewriteInfoPlistReadFailed", appURL.lastPathComponent))
        }
        guard let originalBundleID = plist["CFBundleIdentifier"] as? String, !originalBundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("install.error.rewriteInfoPlistMissingBundleIdentifier"))
        }
        if let newBundleID = options.newBundleIdentifier {
            try validateBundleID(newBundleID)
            plist["CFBundleIdentifier"] = newBundleID
            rewriteTaskSchedulerIdentifiers(in: plist, from: originalBundleID, to: newBundleID)
        }
        if let displayName = options.displayName, !displayName.isEmpty {
            plist["CFBundleDisplayName"] = displayName
        }
        do {
            try plist.write(to: infoPlistURL)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.rewriteInfoPlistWriteFailed", appURL.lastPathComponent))
        }
        guard let newBundleID = options.newBundleIdentifier else { return }
        removeEmbeddedProvisioningProfile(from: appURL)
        try rewriteExtensionBundleIDs(in: appURL, from: originalBundleID, to: newBundleID)
    }

    /// 改写 Info.plist 字典中的 BGTaskSchedulerPermittedIdentifiers：
    /// 与旧 Bundle ID 相等或以旧 Bundle ID 开头的条目改写为新前缀，
    /// 其余条目不动（与旧流程 ResignAppOperation 一致）。
    private func rewriteTaskSchedulerIdentifiers(in plist: NSMutableDictionary, from oldID: String, to newID: String) {
        guard let taskIDs = plist["BGTaskSchedulerPermittedIdentifiers"] as? [String] else { return }
        plist["BGTaskSchedulerPermittedIdentifiers"] = taskIDs.map { taskID in
            if taskID == oldID || taskID.hasPrefix(oldID + ".") {
                return newID + taskID.dropFirst(oldID.count)
            }
            return taskID
        }
    }

    /// 删除一个包内失效的 embedded.mobileprovision（不存在时不报错）。
    private func removeEmbeddedProvisioningProfile(from bundleURL: URL) {
        try? FileManager.default.removeItem(at: bundleURL.appendingPathComponent("embedded.mobileprovision"))
    }

    /// 改写各扩展的 Bundle ID：PlugIns/*.appex 的 CFBundleIdentifier 中
    /// 以旧主 Bundle ID 为前缀的部分替换为新 Bundle ID，并同步改写其
    /// BGTaskSchedulerPermittedIdentifiers、删除其旧描述文件；
    /// 不属于该前缀的扩展不动。
    private func rewriteExtensionBundleIDs(in appURL: URL, from oldID: String, to newID: String) throws {
        let plugInsDir = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard FileManager.default.fileExists(atPath: plugInsDir.path) else { return }
        let extensionURLs: [URL]
        do {
            extensionURLs = try FileManager.default.contentsOfDirectory(at: plugInsDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "appex" }
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.listExtensionsFailed", error.localizedDescription))
        }
        for extensionURL in extensionURLs {
            let infoPlistURL = extensionURL.appendingPathComponent("Info.plist")
            guard let plist = NSMutableDictionary(contentsOf: infoPlistURL),
                  let extBundleID = plist["CFBundleIdentifier"] as? String,
                  extBundleID == oldID || extBundleID.hasPrefix(oldID + ".") else { continue }
            plist["CFBundleIdentifier"] = newID + extBundleID.dropFirst(oldID.count)
            rewriteTaskSchedulerIdentifiers(in: plist, from: oldID, to: newID)
            do {
                try plist.write(to: infoPlistURL)
            } catch {
                throw AppError.storage(reason: LocalizedText.string("install.error.rewriteExtensionInfoPlistWriteFailed", extensionURL.lastPathComponent))
            }
            removeEmbeddedProvisioningProfile(from: extensionURL)
        }
    }

    /// 在解压目录中找到唯一的 Payload/*.app；不是恰好一个时抛错。
    private func findSingleAppBundle(in extractDir: URL) throws -> URL {
        let payloadDir = extractDir.appendingPathComponent("Payload", isDirectory: true)
        let appURLs: [URL]
        do {
            appURLs = try FileManager.default.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
        } catch {
            throw AppError.validation(reason: LocalizedText.string("install.error.noPayloadApp", error.localizedDescription))
        }
        guard appURLs.count == 1, let appURL = appURLs.first else {
            throw AppError.validation(reason: LocalizedText.string("install.error.appBundleCountInvalid", appURLs.count))
        }
        return appURL
    }

    // MARK: - 阶段：install

    public func installSignedIPA(_ signedIPAURL: URL, target: InstallationTarget) async throws -> String {
        let metadata: IPAMetadata
        do {
            metadata = try await ipaService.parseIPA(at: signedIPAURL)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: LocalizedText.string("install.error.parseSignedFailed", error.localizedDescription))
        }
        let bundleID = metadata.bundleIdentifier
        // S4：安装前再次校验 Bundle ID，之后所有落盘路径都由它派生。
        try validateBundleID(bundleID)
        switch target {
        case .guest:
            return try await installGuest(signedIPAURL: signedIPAURL, bundleID: bundleID)
        case .sideloaded:
            return try await installSideloaded(signedIPAURL: signedIPAURL, bundleID: bundleID)
        }
    }

    /// Guest 安装（完全本地）：经 `SecureArchive` 解压到临时目录，
    /// 校验解包出的 .app，再原子移动到应用目录。落盘后指定默认
    /// 容器（P8-016，见 `provisionGuestContainer`）：所有 guest
    /// 入口（文件 / 源 / 链接 / 深链）最终都经 `install(_:)` →
    /// `installSignedIPA` 到这里，没有旁路。
    private func installGuest(signedIPAURL: URL, bundleID: String) async throws -> String {
        let extractDir = try makeStagingDirectory()
        defer { removeStagingDirectoryIfOurs(extractDir) }
        do {
            try await SecureArchive.extract(archiveURL: signedIPAURL, to: extractDir)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.extractFailed", error.localizedDescription))
        }
        let appURL = try findSingleAppBundle(in: extractDir)
        // 解包出的 .app 的 Bundle ID 必须与 IPA 元数据一致，否则拒绝安装。
        let installedMetadata: IPAMetadata
        do {
            installedMetadata = try await ipaService.parseAppBundle(at: appURL)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: LocalizedText.string("install.error.parseUnpackedFailed", error.localizedDescription))
        }
        guard installedMetadata.bundleIdentifier == bundleID else {
            throw AppError.validation(reason: LocalizedText.string("install.error.bundleIDMismatch", bundleID, installedMetadata.bundleIdentifier))
        }
        let appsDir = try appsDirectory()
        do {
            try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.createAppDirectoryFailed", error.localizedDescription))
        }
        let component = try BundleIDValidator.sanitizedPathComponent(for: bundleID)
        let destination = appsDir.appendingPathComponent(component + ".app", isDirectory: true)
        try assertPath(destination, isUnder: appsDir)
        // 覆盖安装 / 更新：先读旧版的 LCAppInfo.plist。原子替换会
        // 删掉旧 bundle，若不带过来，旧版的容器指定与每应用设置
        // （隐藏 / 锁定 / dontSign 等）会随更新丢失——原版替换时
        // 经 `LCAppModel.copy(fromApp:toAppInfo:)` 带过来。
        let previousAppInfo = NSDictionary(
            contentsOf: destination.appendingPathComponent("LCAppInfo.plist")
        ) as? [String: Any]
        // 覆盖隐藏 / 锁定客人应用前验证（与三击显示 / 深链启动
        // 同一设备主人验证门）：否则任何安装入口（文件 / 源 /
        // 深链）都能无验证替换受保护应用、甚至借新包配置取消
        // 隐藏。失败 / 取消抛错中止，旧 bundle 原样保留。
        // 判定合并 plist isHidden / isLocked 与数据库 isHidden，
        // 与首页口径一致；全新安装与普通应用覆盖不受影响。
        let previousProtected = (previousAppInfo?["isHidden"] as? Bool ?? false)
            || (previousAppInfo?["isLocked"] as? Bool ?? false)
        let databaseHidden = (try? await database.installedAppRecord(bundleID: bundleID))??.isHidden ?? false
        if previousProtected || databaseHidden {
            switch await authenticator.authenticate(
                reason: LocalizedText.string("install.auth.overwriteReason")
            ) {
            case .authenticated:
                break
            case .cancelled:
                throw AppError.validation(
                    reason: LocalizedText.string("install.auth.overwriteCancelled")
                )
            case .failed(let detail):
                throw AppError.validation(
                    reason: LocalizedText.string(
                        "install.auth.overwriteFailed", detail ?? ""
                    )
                )
            }
        }
        try atomicallyReplaceApp(at: appURL, destination: destination)
        try provisionGuestContainer(
            at: destination,
            appsDir: appsDir,
            bundleID: bundleID,
            displayName: installedMetadata.displayName,
            previousAppInfo: previousAppInfo
        )
        return bundleID
    }

    /// Guest 落盘后指定容器（P8-016）。
    ///
    /// 此前导入只移动 .app，不写 `LCAppInfo.plist`、不建容器，
    /// 启动时 `launchGuest` 因无容器报错（引导层同样读不到
    /// `LCAppInfo.plist`）。现在：
    /// - 新包自带 `LCAppInfo.plist` 时以它为准；没有时把覆盖
    ///   安装的旧版配置带过来（容器指定与设置不丢、数据不动）；
    ///   两者都没有时从空配置开始。
    /// - `installationDate` 更新为本次安装时间（原版导入行为）。
    /// - 经 `GuestContainerProvisioner` 保证至少一个容器：已有
    ///   容器原样保留（不重复建），无容器时在应用目录同级的
    ///   `Data/Application/<uuid>` 建默认容器并写入
    ///   `LCContainers` / `LCDataUUID`。Guest 装在 App Group
    ///   `LiveStore/Applications`，容器根即同级
    ///   `LiveStore/Data/Application`（与 `RuntimePaths`
    ///   `lcGroupDataPath`、引导层 shared home 一致）。
    /// 指定失败即安装失败（抛错、不写安装记录）：装上却启动不了
    /// 的应用正是本问题本身，不能静默成功；bundle 已落盘，
    /// 重新导入覆盖即可自愈。
    private func provisionGuestContainer(
        at destination: URL,
        appsDir: URL,
        bundleID: String,
        displayName: String?,
        previousAppInfo: [String: Any]?
    ) throws {
        let appInfoURL = destination.appendingPathComponent("LCAppInfo.plist")
        var appInfo = (NSDictionary(contentsOf: appInfoURL) as? [String: Any])
            ?? previousAppInfo
            ?? [:]
        // P8-040：bundle 已被原子替换，新可执行文件是未 patch 的
        // MH_EXECUTE；旧版带过来的 LCPatchRevision=7 会让启动时
        // patchExecAndSignIfNeed 跳过 LCPatchExecSlice（该步才把
        // MH_EXECUTE 改成 MH_DYLIB），dlopen 直接报
        // "cannot dlopen a main executable"。丢弃 patch 衍生键，
        // 下次启动重新 patch + 签名；容器指定 / 设置等其他键保留。
        for key in ["LCPatchRevision", "LCTweakLoaderCantInject", "segCountMismatch"] {
            appInfo.removeValue(forKey: key)
        }
        // 新包自带配置但没带容器指定、旧版有：带旧版的容器指定
        // 过来，避免更新把应用打回无容器（数据还在旧容器里）。
        let hasContainers = (appInfo["LCContainers"] as? [[String: Any]])?
            .contains { ($0["folderName"] as? String)?.isEmpty == false } == true
        // 新包自带配置但没带隐藏 / 锁定标记、旧版有：带旧版
        // 标记过来，覆盖安装不借缺键取消隐藏 / 解锁（显式写
        // false 时以新包为准，覆盖前已过验证门）。
        if let previousAppInfo {
            for key in ["isHidden", "isLocked"] where appInfo[key] == nil {
                if let value = previousAppInfo[key] {
                    appInfo[key] = value
                }
            }
        }
        if !hasContainers, let previousAppInfo {
            if let containers = previousAppInfo["LCContainers"] {
                appInfo["LCContainers"] = containers
            }
            if appInfo["LCDataUUID"] == nil, let dataUUID = previousAppInfo["LCDataUUID"] {
                appInfo["LCDataUUID"] = dataUUID
            }
        }
        appInfo["installationDate"] = Date()
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: appInfo, format: .binary, options: 0
            )
            try data.write(to: appInfoURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.writeInfoFailed", error.localizedDescription))
        }
        let dataRoot = appsDir.deletingLastPathComponent()
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Application", isDirectory: true)
        _ = try GuestContainerProvisioner.ensureDefaultContainer(
            bundlePath: destination,
            bundleID: bundleID,
            displayName: displayName,
            isShared: true,
            dataRoot: dataRoot
        )
    }

    /// ID 签名安装：已签名 IPA 先暂存到 tmp，再经 `NetworkProvider.execute`
    /// 发安装命令给设备（Phase 2 决策 2：设备传输与安装是 Phase 4 的工作，
    /// 本阶段只负责把安装请求发过去）。
    /// 没有 Provider 时明确报错，绝不把未装到设备的安装记为成功。
    ///
    /// 自装（P8-036，目标即宿主自身，判定见 SelfInstallDetection）：
    /// 前台发安装请求会卡在系统安装阶段（手动上划回桌面才装）。
    /// 对齐原版 SideStore：先把 IPA 经 AFC 上传到设备（前台，
    /// `sendIpaAfc`），上传完成后武装挂起（停保活 + background
    /// task + 延时 suspend，见 SelfInstallSuspender），再发安装
    /// 请求（`installUploadedIpa`）在后台等系统 Complete。
    /// 武装点选在上传之后而非合并命令之前：上传耗时不可控，
    /// background task 的有限窗口只应覆盖安装等待（原版
    /// sendApp 同样在武装之前）。普通应用走原合并命令，行为
    /// 不变；Guest 目标不经此路径，永不武装。
    private func installSideloaded(signedIPAURL: URL, bundleID: String) async throws -> String {
        let stageDir = try makeStagingDirectory()
        defer { removeStagingDirectoryIfOurs(stageDir) }
        let stagedURL = stageDir.appendingPathComponent(bundleID + ".ipa")
        do {
            try FileManager.default.copyItem(at: signedIPAURL, to: stagedURL)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.stageSignedFailed", error.localizedDescription))
        }
        guard let provider = networkProvider else {
            throw AppError.network(reason: LocalizedText.string("install.error.deviceLayerUnavailable"))
        }
        let hostBundleID = hostBundleIdentifierProvider()
        let isSelfInstall = SelfInstallDetection.isSelfInstall(
            targetBundleID: bundleID,
            hostBundleID: hostBundleID
        )
        logger.info(
            "自装判定：target=\(bundleID) host=\(hostBundleID ?? "nil") selfInstall=\(isSelfInstall)",
            category: .core
        )
        // 自动回环下载推迟挂点：下载 / 签名已完成、设备
        // 请求未发，此时才跳开回环（蜂窝数据开关包法在其
        // 内层 withInstallCellularToggleIfNeeded，不动）。
        // 挂点抛错（开回环未确认）诚实失败，不发设备请求。
        try await beforeSideloadDeviceInstall?()
        guard isSelfInstall else {
            return try await withInstallCellularToggleIfNeeded {
                let request = DeviceRequest(
                    command: "installIpa",
                    parameters: ["bundleID": bundleID, "ipaPath": stagedURL.path],
                    timeoutSeconds: 300
                )
                let response = try await executeDevice(provider, request: request)
                guard response.isSuccess else {
                    throw AppError.network(reason: LocalizedText.string("install.error.deviceInstallFailed", response.errorDescription ?? LocalizedText.string("install.error.deviceNoErrorDescription")))
                }
                return bundleID
            }
        }
        return try await withInstallCellularToggleIfNeeded {
            try await installSelfUpdate(
                provider: provider,
                stagedURL: stagedURL,
                bundleID: bundleID
            )
        }
    }

    /// 蜂窝数据开关包住侧载设备请求（P8-048）。
    ///
    /// 只在蜂窝且无进行中快捷指令蜂窝会话时开关：Wi-Fi 与
    /// unknown 一律不开关、按现状继续（unknown 不猜，回环
    /// 探活真失败再如实报）；会话进行中时数据由快捷指令
    /// 会话负责（只限管线内判定，不动续签“App 不判网络”
    /// 的决定）。toggler 为 nil 时不开关、保持现状。
    /// 关数据未确认时不发设备请求（P8-038：不得丢弃返回
    /// 值无条件继续），仍调一次 turnOnDataIfNeeded 清
    /// turnOff 置起的 in-flight 守卫，否则后续回前台恢复
    /// 会被一直延后。成功 / 失败 / 取消路径都调
    /// turnOnDataIfNeeded 再返回 / 抛错（defer 里不能
    /// await，不用 defer 做 turnOn）。
    private func withInstallCellularToggleIfNeeded<T>(
        operation: () async throws -> T
    ) async throws -> T {
        guard let toggler = cellularDataToggler else {
            return try await operation()
        }
        let environment = await toggler.environment()
        guard environment.networkKind == .cellular else {
            return try await operation()
        }
        if environment.hasActiveWorkflowSession {
            logger.info(
                "安装管线：蜂窝续签会话进行中，数据由快捷指令会话负责，不开关。",
                category: .core
            )
            return try await operation()
        }
        logger.info("安装管线：蜂窝网络，关数据后发设备请求。", category: .core)
        let turnedOff = await toggler.turnOffDataIfNeeded(mode: .shortcutJumps)
        guard turnedOff else {
            await toggler.turnOnDataIfNeeded()
            logger.warning(
                "安装管线：关闭蜂窝数据未确认，不发设备请求。",
                category: .core
            )
            throw AppError.network(
                reason: LocalizedText.string(
                    "install.error.deviceInstallFailed",
                    LocalizedText.string("install.error.dataTurnOffFailed")
                )
            )
        }
        do {
            let result = try await operation()
            await toggler.turnOnDataIfNeeded()
            return result
        } catch {
            await toggler.turnOnDataIfNeeded()
            throw error
        }
    }

    /// 自装安装：上传（前台）→ 武装挂起 → 发安装请求（后台
    /// 等 Complete）→ 解除武装。任一步失败诚实报错并记原文，
    /// 失败 / 完成都解除武装恢复保活（进程被系统替换则新
    /// 进程启动自恢复，本方法后半段可能根本不执行）。
    private func installSelfUpdate(
        provider: NetworkProvider,
        stagedURL: URL,
        bundleID: String
    ) async throws -> String {
        // 1) 上传 IPA 到设备（前台完成，武装不覆盖上传耗时）。
        let uploadResponse: DeviceResponse
        do {
            uploadResponse = try await executeDevice(
                provider,
                request: DeviceRequest(
                    command: "sendIpaAfc",
                    parameters: [
                        "bundleID": bundleID,
                        "ipaPath": stagedURL.path,
                    ],
                    timeoutSeconds: 300
                )
            )
        } catch {
            logger.error(
                "自装安装上传失败原文：\(error.localizedDescription)",
                category: .core
            )
            throw error
        }
        guard uploadResponse.isSuccess else {
            let detail = uploadResponse.errorDescription
                ?? LocalizedText.string("install.error.deviceNoErrorDescription")
            logger.error(
                "自装安装上传失败原文：\(detail)",
                category: .core
            )
            throw AppError.network(reason: LocalizedText.string("install.error.deviceInstallFailed", detail))
        }
        logger.info(
            "自装安装：IPA 已上传设备，武装挂起后发安装请求。",
            category: .core
        )
        // 2) 武装挂起（停保活 + background task + 延时 suspend）。
        let suspender = resolvedSelfInstallSuspender()
        let outcome = await suspender.arm()
        logger.info(
            "自装挂起武装结果：\(outcome.rawValue)",
            category: .core
        )
        if outcome == .unavailable {
            // selector 不可用：步进卡文案提示用户上划回桌面，
            // 不弹阻塞弹窗挡安装。
            await emitStage("installingSelfInstallFallback")
        }
        // 3) 发安装请求，后台等系统 Complete。
        logger.info(
            "自装安装：安装请求已发（installUploadedIpa）bundleID=\(bundleID)",
            category: .core
        )
        let response: DeviceResponse
        do {
            response = try await executeDevice(
                provider,
                request: DeviceRequest(
                    command: "installUploadedIpa",
                    parameters: ["bundleID": bundleID],
                    timeoutSeconds: 300
                )
            )
        } catch {
            await suspender.disarm()
            logger.error(
                "自装安装失败原文：\(error.localizedDescription)",
                category: .core
            )
            throw error
        }
        await suspender.disarm()
        guard response.isSuccess else {
            let detail = response.errorDescription
                ?? LocalizedText.string("install.error.deviceNoErrorDescription")
            logger.error(
                "自装安装失败原文：\(detail)",
                category: .core
            )
            throw AppError.network(reason: LocalizedText.string("install.error.deviceInstallFailed", detail))
        }
        logger.info(
            "自装安装完成：bundleID=\(bundleID)",
            category: .core
        )
        return bundleID
    }

    /// 自装挂起器：DI 注入优先；未注入时现造真机实现并
    /// 缓存（无保活停 / 恢复接线，但挂起本身不跳过）。
    private func resolvedSelfInstallSuspender()
        -> any SelfInstallSuspending {
        if let selfInstallSuspender {
            return selfInstallSuspender
        }
        let created = LiveSelfInstallSuspender(logger: logger)
        selfInstallSuspender = created
        return created
    }

    // MARK: - 阶段：verify

    public func verify(bundleID: String) async throws {
        try await verify(
            bundleID: bundleID,
            target: activeRequest?.target ?? inferredTarget(bundleID: bundleID)
        )
    }

    /// 管线内版本：目标由调用方按任务传，不读共用回退变量
    /// （P8-060；并行管线会互相覆盖它）。
    func verify(bundleID: String, target: InstallationTarget) async throws {
        try validateBundleID(bundleID)
        switch target {
        case .guest:
            let appURL = try guestAppURL(for: bundleID)
            guard FileManager.default.fileExists(atPath: appURL.path) else {
                throw AppError.validation(reason: LocalizedText.string("install.error.verifyAppNotFound", bundleID))
            }
            let installed: IPAMetadata
            do {
                installed = try await ipaService.parseAppBundle(at: appURL)
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError.validation(reason: LocalizedText.string("install.error.verifyParseFailed", error.localizedDescription))
            }
            guard installed.bundleIdentifier == bundleID else {
                throw AppError.validation(reason: LocalizedText.string("install.error.verifyBundleIDMismatch", installed.bundleIdentifier, bundleID))
            }
        case .sideloaded:
            guard let provider = networkProvider else {
                throw AppError.network(reason: LocalizedText.string("install.error.verifyDeviceLayerUnavailable"))
            }
            let response = try await executeDevice(
                provider,
                request: DeviceRequest(command: "isAppInstalled", parameters: ["bundleID": bundleID])
            )
            guard response.isSuccess, response.payload["installed"] == "true" else {
                throw AppError.network(reason: LocalizedText.string("install.error.verifyNotConfirmed", bundleID, response.errorDescription ?? LocalizedText.string("install.error.deviceNoConfirmation")))
            }
        }
    }

    // MARK: - 阶段：record

    public func record(bundleID: String) async throws -> InstallationRecord {
        try validateBundleID(bundleID)
        // 分步驱动时若没有管线任务，为本次记录新建一个任务，保证
        // InstallationRecord.taskIdentifier 始终对应一个真实任务。
        // 注意：`??` 右侧是 autoclosure，不能在里面 `await`，先把 await 提出来。
        let taskID: UUID
        if let activeTaskID {
            taskID = activeTaskID
        } else {
            taskID = (await taskManager.submit(type: .install)).id
        }
        return try await record(
            bundleID: bundleID,
            taskID: taskID,
            target: activeRequest?.target ?? inferredTarget(bundleID: bundleID),
            metadata: activeMetadata,
            profileExpirationDate: activeProfileExpirationDate
        )
    }

    /// 管线内版本：目标、元数据与描述文件过期日由调用方按任务传，
    /// 不读共用回退变量（P8-060；并行管线会互相覆盖它们）。
    func record(
        bundleID: String,
        taskID: UUID,
        target: InstallationTarget,
        metadata: IPAMetadata?,
        profileExpirationDate: Date?
    ) async throws -> InstallationRecord {
        try validateBundleID(bundleID)
        let record = InstallationRecord(
            taskIdentifier: taskID.uuidString,
            bundleIdentifier: bundleID,
            target: target,
            installedAt: Date(),
            profileExpirationDate: target == .sideloaded ? profileExpirationDate : nil,
            appName: metadata?.displayName,
            appVersion: metadata?.version,
            appBuildVersion: metadata?.buildNumber,
            iconData: metadata?.iconData,
            // 扩展行只对侧载落盘（刷新续签用）；客人刷新
            // 不经描述文件管线。无元数据（分步记录）传
            // nil，不动已有扩展行。
            extensionBundleIdentifiers: target == .sideloaded
                ? metadata?.appExtensionBundleIDs : nil
        )
        do {
            try await database.recordInstallation(record)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("install.error.saveRecordFailed", error.localizedDescription))
        }
        return record
    }

    // MARK: - 目录

    /// Guest 应用落盘目录：App Group 容器内 `LiveStore/Applications`
    ///（与 base `LCPath.lcGroupBundlePath` 同位置）。
    /// App Group 不可用时抛错，不回落到沙盒私目录（与 `DatabaseStack` 同款策略）。
    private func appsDirectory() throws -> URL {
        if let override = appsDirectoryOverride { return override }
        guard let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) else {
            throw AppError.storage(reason: LocalizedText.string("install.error.appGroupUnavailable", Configuration.appGroupIdentifier))
        }
        return groupURL
            .appendingPathComponent("LiveStore", isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true)
    }

    /// 临时 staging 根目录：系统 tmp（测试时可注入独立目录）。
    private func stagingRoot() -> URL {
        stagingRootOverride ?? FileManager.default.temporaryDirectory
    }

    /// 在 staging 根目录下建一个唯一的本次安装专用的临时目录。
    private func makeStagingDirectory() throws -> URL {
        let directory = stagingRoot()
            .appendingPathComponent("LiveStore-Install-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("common.error.createTempDirectoryFailed", error.localizedDescription))
        }
        return directory
    }

    /// 只删除我们自己的 staging 目录（必须是 staging 根目录的直接子目录），
    /// 绝不碰其它路径。
    private func removeStagingDirectoryIfOurs(_ directory: URL) {
        // 同 P8-012：包含判定走 PathContainment，避免符号链接
        // 不对称时误判为非自有目录而漏删 staging。
        guard PathContainment.isPath(directory, under: stagingRoot()) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Guest 应用在应用目录下的落盘位置（`<bundleID>.app`），带 S4 前缀断言。
    private func guestAppURL(for bundleID: String) throws -> URL {
        let appsDir = try appsDirectory()
        let component = try BundleIDValidator.sanitizedPathComponent(for: bundleID)
        let appURL = appsDir.appendingPathComponent(component + ".app", isDirectory: true)
        try assertPath(appURL, isUnder: appsDir)
        return appURL
    }

    /// 无管线上下文时按落盘位置推断目标：应用目录里有同名 .app 即 Guest，
    /// 否则按 ID 签名安装处理（走设备确认）。
    private func inferredTarget(bundleID: String) -> InstallationTarget {
        guard let appURL = try? guestAppURL(for: bundleID) else { return .sideloaded }
        return FileManager.default.fileExists(atPath: appURL.path) ? .guest : .sideloaded
    }

    // MARK: - 校验与工具

    /// S4：Bundle ID 白名单校验（`BundleIDValidator`），非 AppError 的异常统一转译。
    private func validateBundleID(_ bundleID: String) throws {
        do {
            try BundleIDValidator.validate(bundleID)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: LocalizedText.string("install.error.bundleIDInvalid", bundleID, error.localizedDescription))
        }
    }

    /// S4：断言目标路径位于指定目录之下，防止 Bundle ID 派生路径
    /// 逃逸出应用目录。包含判定走 PathContainment（先解析已存在
    /// 部分的符号链接再比较），不用 standardizedFileURL 前缀断言
    /// ——真机 /var 与 /private/var 不对称会误杀合法落盘路径
    /// （P8-012）。
    private func assertPath(_ path: URL, isUnder directory: URL) throws {
        guard PathContainment.isPath(path, under: directory) else {
            throw AppError.validation(reason: LocalizedText.string("install.error.pathEscapes", path.path, directory.path))
        }
    }

    /// 最低系统版本检查：IPA 要求的版本不得高于当前设备系统版本。
    private func checkMinimumOSVersion(_ minimumOSVersion: String?) throws {
        guard let minimumOSVersion else { return }
        let required = parseVersion(minimumOSVersion)
        let current = ProcessInfo.processInfo.operatingSystemVersion
        let currentTuple = (current.majorVersion, current.minorVersion, current.patchVersion)
        guard currentTuple >= required else {
            throw AppError.validation(reason: LocalizedText.string("install.error.minimumOSVersion", minimumOSVersion, current.majorVersion, current.minorVersion, current.patchVersion))
        }
    }

    /// 把 "17.0" / "17.0.1" 解析为三元组；解析失败的段按 0 处理。
    private func parseVersion(_ version: String) -> (Int, Int, Int) {
        let parts = version.split(separator: ".").map { Int($0) ?? 0 }
        return (
            parts.count > 0 ? parts[0] : 0,
            parts.count > 1 ? parts[1] : 0,
            parts.count > 2 ? parts[2] : 0
        )
    }

    /// 原子替换已安装应用：旧版先移到一旁，失败时恢复，成功后删除备份；
    /// 绝不先删旧版再装新版（删完装失败就两头落空）。
    private func atomicallyReplaceApp(at source: URL, destination: URL) throws {
        let fileManager = FileManager.default
        var backupURL: URL?
        if fileManager.fileExists(atPath: destination.path) {
            backupURL = destination.deletingLastPathComponent()
                .appendingPathComponent(destination.lastPathComponent + ".old-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.moveItem(at: destination, to: backupURL!)
            } catch {
                throw AppError.storage(reason: LocalizedText.string("install.error.moveOldVersionFailed", error.localizedDescription))
            }
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            if let backupURL {
                try? fileManager.moveItem(at: backupURL, to: destination)
            }
            throw AppError.storage(reason: LocalizedText.string("install.error.installFailed", error.localizedDescription))
        }
        if let backupURL {
            try? fileManager.removeItem(at: backupURL)
        }
    }

    /// 经 `NetworkProvider` 执行一次设备请求：先确认连接可用，再执行；
    /// 传输层异常统一转译为 `AppError.network`。
    private func executeDevice(_ provider: NetworkProvider, request: DeviceRequest) async throws -> DeviceResponse {
        if await provider.healthCheck() != .connected {
            do {
                try await provider.connect()
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError.network(reason: LocalizedText.string("install.error.deviceConnectFailed", error.localizedDescription))
            }
        }
        do {
            return try await provider.execute(request: request)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.network(reason: LocalizedText.string("install.error.deviceRequestFailed", error.localizedDescription))
        }
    }

    /// 非 AppError 的异常统一转译为 `AppError.unknown`，保证管线只抛 AppError。
    private func asAppError(_ error: Error) -> AppError {
        if let appError = error as? AppError { return appError }
        return AppError.unknown(reason: error.localizedDescription)
    }

    /// 带进度的 http(s) 下载：delegate 报真实字节进度（总长未知时
    /// 不报假进度），完成文件先搬到自有临时位置再返回（系统临时
    /// 文件在 delegate 回调返回后即被删除）。
    private func downloadWithProgress(
        from url: URL,
        progressTaskID: UUID?
    ) async throws -> (URL, URLResponse) {
        let handler = downloadProgressHandler
        if let progressTaskID {
            await handler?(
                progressTaskID,
                DownloadTaskProgress(writtenBytes: 0, totalBytes: nil)
            )
        }
        let delegate = DownloadProgressDelegate { written, expected in
            guard let progressTaskID else { return }
            Task {
                await handler?(
                    progressTaskID,
                    DownloadTaskProgress(
                        writtenBytes: written,
                        totalBytes: expected > 0 ? expected : nil
                    )
                )
            }
        }
        let session = URLSession(
            configuration: .ephemeral,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }
        // 注册为该任务的下载，cancelInstall 按任务 id 中断对应
        // 下载；无任务 id 的分步调用沿用单份回退变量。
        if let progressTaskID {
            downloadDelegatesByTask[progressTaskID] = delegate
            defer { downloadDelegatesByTask.removeValue(forKey: progressTaskID) }
        } else {
            activeDownloadDelegate = delegate
            defer { activeDownloadDelegate = nil }
        }
        return try await delegate.download(from: url, session: session)
    }
}

/// URLSession 下载 delegate：把回调桥成 async，进度按
/// totalBytesWritten / totalBytesExpectedToWrite 上报已写字节与
/// 总字节（总长未知即 -1 时只报已写字节、总长记 nil，不报假
/// 进度）。continuation 只 resume 一次：
/// didFinishDownloadingTo 与 didCompleteWithError 都会到，先到者胜。
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {

    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var finishedFileURL: URL?
    private var finishedResponse: URLResponse?

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    private var downloadTask: URLSessionDownloadTask?

    func download(from url: URL, session: URLSession) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: url)
            lock.withLock {
                self.continuation = continuation
                self.downloadTask = task
            }
            task.resume()
        }
    }

    /// 中断下载；完成回调带 cancelled 错误 resume continuation，
    /// 管线据取消标记抛 CancellationError。
    func cancel() {
        let task: URLSessionDownloadTask? = lock.withLock { downloadTask }
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // 总长未知（-1）也上报已写字节，由调用方记为总长未知、
        // 不计入总进度；不报假进度。
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // 系统临时文件在回调返回后删除，必须同步搬走。
        let movedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-download-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.moveItem(at: location, to: movedURL)
        } catch {
            resume(throwing: error)
            return
        }
        lock.withLock {
            finishedFileURL = movedURL
            finishedResponse = downloadTask.response
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            resume(throwing: error)
            return
        }
        let finished: (URL, URLResponse)? = lock.withLock {
            guard let finishedFileURL, let finishedResponse else { return nil }
            return (finishedFileURL, finishedResponse)
        }
        if let finished {
            resume(returning: finished)
        } else {
            resume(throwing: AppError.network(reason: LocalizedText.string("install.error.downloadNoFile")))
        }
    }

    private func resume(returning value: (URL, URLResponse)) {
        let continuation: CheckedContinuation<(URL, URLResponse), Error>? = lock.withLock {
            let current = self.continuation
            self.continuation = nil
            return current
        }
        continuation?.resume(returning: value)
    }

    private func resume(throwing error: Error) {
        let continuation: CheckedContinuation<(URL, URLResponse), Error>? = lock.withLock {
            let current = self.continuation
            self.continuation = nil
            return current
        }
        continuation?.resume(throwing: error)
    }
}

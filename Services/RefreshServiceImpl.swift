// RefreshServiceImpl.swift — LiveStore Phase 5
//
// 统一刷新管线：
// - 侧载应用：取新描述文件（门户）→ 数据开关判定 → 回环探针 →
//   注入描述文件 → 恢复数据 → 落盘 + 历史。不重装、不本地重签冒充。
// - 客人应用：就地重签 bundle + tweaks（Phase 2 SPI），不注入、
//   不占侧载名额、不开关数据。
// - refreshAll：活动侧载应用过期日升序串行；描述文件整批先取，
//   数据开关整批只开关一次；单应用失败不中断其余。
// - 单飞：所有批次串行排队，手动 / 快捷指令 / 自动续签不并发竞态。
// - 取消协作式：应用之间与注入前检查；取消也恢复数据、写历史。
//
// 诚实接缝（不伪造成功）：门户会话未接线时取描述文件明确失败
// （未登录）；注入前先 connect（Wave 1a：有配对文件时启动 core），
// connect 失败整批如实失败；未导入配对文件时注入明确失败。

import Foundation

/// 统一刷新服务实现。
public actor RefreshServiceImpl: RefreshService {

    private let database: DatabaseStack
    private let adapter: any SideSignServiceProvider
    private let certificateService: any CertificateService
    private let loopbackProvider: any LoopbackProvider
    private let toggler: any CellularDataToggling
    private let taskManager: any TaskManager
    private let guestBundleRoots: [URL]
    private let tweakRoots: [URL]
    private let logger: UnifiedLogger
    private let configuration: Configuration
    /// 宿主自描述提供者（自条目生成原料；测试注入固定值或 nil）。
    private let hostDescriptorProvider: @Sendable () -> HostAppDescriptor?

    /// 批次完成回调（续签完成通知用，Wave 3 接线）。
    private var completionHandler: (@Sendable (RefreshAllResult, RefreshMethod) async -> Void)?

    /// 管线阶段回调（Phase 7 Wave 2 步进卡接线）：阶段字符串与
    /// 步进卡模型的 advance(stage:) 同源，DI 把它接到刷新中心
    /// Store；本层不引用 Features 类型，只报阶段名。
    private var stageHandler: (@Sendable (String) async -> Void)?

    /// 串行链尾（单飞排队）。
    private var tail: Task<Void, Never>?
    /// 当前批次的任务句柄（取消用）。
    private var runningBatch: Task<RefreshAllResult, Error>?
    /// 当前批次包含的 Bundle ID（状态查询 / 取消定位用）。
    private var runningBundleIDs: Set<String> = []
    /// 当前批次的 UnifiedTask id（进度卡 / 状态查询用）。
    private var runningTaskID: UUID?

    public init(
        database: DatabaseStack,
        adapter: any SideSignServiceProvider,
        certificateService: any CertificateService,
        loopbackProvider: any LoopbackProvider,
        toggler: any CellularDataToggling,
        taskManager: any TaskManager,
        guestBundleRoots: [URL],
        tweakRoots: [URL],
        logger: UnifiedLogger = .shared,
        configuration: Configuration = Configuration(),
        hostDescriptorProvider: @escaping @Sendable () -> HostAppDescriptor? = {
            HostSelfEntry.currentDescriptor()
        }
    ) {
        self.database = database
        self.adapter = adapter
        self.certificateService = certificateService
        self.loopbackProvider = loopbackProvider
        self.toggler = toggler
        self.taskManager = taskManager
        self.guestBundleRoots = guestBundleRoots
        self.tweakRoots = tweakRoots
        self.logger = logger
        self.configuration = configuration
        self.hostDescriptorProvider = hostDescriptorProvider
    }

    /// 设置批次完成回调（通知层）。
    public func setCompletionHandler(
        _ handler: (@Sendable (RefreshAllResult, RefreshMethod) async -> Void)?
    ) {
        completionHandler = handler
    }

    /// 设置管线阶段回调（步进卡推进用）。
    public func setStageHandler(
        _ handler: (@Sendable (String) async -> Void)?
    ) {
        stageHandler = handler
    }

    /// 上报一个管线阶段（无回调时无操作）。
    private func emitStage(_ stage: String) async {
        await stageHandler?(stage)
    }

    public var isRefreshing: Bool {
        runningBatch != nil
    }

    // MARK: - RefreshService

    public func refresh(bundleID: String, method: RefreshMethod) async throws -> RefreshResult {
        // 宿主自刷新（自续签）：先确保自条目记录存在，再走
        // 与普通侧载应用同一管线。无此步时宿主无记录、误走
        // 客人路径报「应用未找到」（快捷指令「刷新主应用」
        // 与 ID 签列表单刷同根因）。
        let descriptor = hostDescriptorProvider()
        if HostSelfEntry.isHost(bundleID: bundleID, descriptor: descriptor),
           let hostRecord = try await HostSelfEntry.ensureRecord(
               database: database, descriptor: descriptor
           ) {
            let result = try await enqueueBatch { [self] in
                await runSideloadedBatch(records: [hostRecord], method: method)
            }
            return result.results.first ?? failureResult(
                bundleID: bundleID, method: method, message: LocalizedText.string("refresh.message.notExecuted")
            )
        }
        let record = try await database.installedAppRecord(bundleID: bundleID)
        if let record, record.target == "sideloaded" {
            let result = try await enqueueBatch { [self] in
                await runSideloadedBatch(records: [record], method: method)
            }
            return result.results.first ?? failureResult(
                bundleID: bundleID, method: method, message: LocalizedText.string("refresh.message.notExecuted")
            )
        }
        // 客人应用（含无 DB 行但磁盘上有 guest bundle 的情况）。
        return try await enqueueSingle { [self] in
            await runGuestRefresh(bundleID: bundleID, method: method)
        }
    }

    public func refreshAll(method: RefreshMethod) async throws -> RefreshAllResult {
        // 全部刷新包含宿主自身（自续签，原版语义）：先确保
        // 自条目记录存在且活动，再读活动侧载列表。自条目
        // 生成失败不拖垮整批——记日志，其余应用照常刷新，
        // 宿主缺席在日志中可见，不静默冒充已包含。
        let descriptor = hostDescriptorProvider()
        do {
            _ = try await HostSelfEntry.ensureRecord(
                database: database, descriptor: descriptor
            )
        } catch {
            logger.error(
                error, context: "宿主自条目生成失败，全部刷新不含宿主",
                category: .refresh
            )
        }
        let records = HostSelfEntry.overlayingHostExtensions(
            try await database.activeSideloadedApps(),
            descriptor: descriptor
        )
        return try await enqueueBatch { [self] in
            await runSideloadedBatch(records: records, method: method)
        }
    }

    public func refreshStatus(bundleID: String) async throws -> UnifiedTask? {
        guard runningBundleIDs.contains(bundleID), let runningTaskID else { return nil }
        return await taskManager.task(id: runningTaskID)
    }

    public func cancelRefresh(bundleID: String) async throws {
        guard runningBundleIDs.contains(bundleID) else { return }
        runningBatch?.cancel()
        if let runningTaskID {
            await taskManager.cancel(id: runningTaskID)
        }
        logger.info("刷新取消已请求：\(bundleID)", category: .refresh)
    }

    // MARK: - 单飞排队

    private func enqueueBatch(
        _ work: @escaping @Sendable () async -> RefreshAllResult
    ) async throws -> RefreshAllResult {
        let previous = tail
        let task = Task<RefreshAllResult, Error> {
            if let previous { await previous.value }
            return await work()
        }
        tail = Task { _ = try? await task.value }
        runningBatch = task
        defer {
            if runningBatch == task {
                runningBatch = nil
                runningBundleIDs = []
                runningTaskID = nil
            }
        }
        return try await task.value
    }

    private func enqueueSingle(
        _ work: @escaping @Sendable () async -> RefreshResult
    ) async throws -> RefreshResult {
        let previous = tail
        let task = Task<RefreshResult, Error> {
            if let previous { await previous.value }
            return await work()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: - 侧载批次

    private func runSideloadedBatch(
        records: [InstalledAppRecord],
        method: RefreshMethod
    ) async -> RefreshAllResult {
        let task = await taskManager.submit(type: .refresh)
        runningTaskID = task.id
        runningBundleIDs = Set(records.map(\.bundleIdentifier))
        await taskManager.setStatus(id: task.id, status: .running)
        await taskManager.setProgress(id: task.id, progress: 0.05, stage: .preparing)
        await emitStage("preparing")

        let environment = await toggler.environment()
        let mode = RefreshModeDecision.decide(environment)
        let historyMethod = mode.historyMethod(callerMethod: method)
        // 整批拦截（不取描述文件、不开关数据、逐应用记失败历史）：
        // - 网络环境不可知（探测超时 / 无可识别接口）：不猜蜂窝
        //   转跳（后台 intent 里乱转跳 TurnOffData 大概率失败），
        //   也不猜 Wi-Fi 直刷（可能真是蜂窝，与 srv 决定冲突），
        //   诚实失败等下次触发重新探测。
        // - 蜂窝转跳刷新总开关关（Wave 4a 定语义）：应用内蜂窝
        //   刷新明确失败，不执行 TurnOffData / TurnOnData 转跳，
        //   更不恢复直刷。Wi-Fi 直刷与四步工作流不受影响。
        let blockedMessage: String?
        if mode == .unknownNetwork {
            blockedMessage = LocalizedText.string(
                "refresh.message.networkEnvironmentUnknown"
            )
            logger.warning(
                "网络环境不可知，整批不执行（不转跳、不直刷）",
                category: .refresh
            )
        } else if mode == .shortcutJumps,
                  !configuration.isCellularRefreshEnabled {
            blockedMessage = LocalizedText.string(
                "refresh.message.cellularJumpDisabled"
            )
        } else {
            blockedMessage = nil
        }
        if let message = blockedMessage {
            var blocked: [RefreshResult] = []
            for record in records {
                let result = failureResult(
                    bundleID: record.bundleIdentifier,
                    method: historyMethod,
                    message: message,
                    displayName: record.name
                )
                blocked.append(result)
                await recordHistory(result, expirationDate: nil)
            }
            await taskManager.setProgress(id: task.id, progress: 1.0, stage: .finishing)
            await emitStage("finishing")
            await taskManager.setFailure(
                id: task.id, errorCode: "refresh", message: message
            )
            let summary = RefreshAllResult(results: blocked, finishedAt: Date())
            if let completionHandler {
                await completionHandler(summary, historyMethod)
            }
            return summary
        }
        // 禁用空闲超时（真开关）：批次期间阻止自动休眠。
        let idleBegan = await IdleTimeoutGuard.shared.begin(configuration: configuration)
        defer {
            Task { @MainActor in IdleTimeoutGuard.shared.end(began: idleBegan) }
        }
        logger.info(
            "刷新批次开始：\(records.count) 个应用，模式 \(mode.rawValue)，方式 \(historyMethod.rawValue)，网络 \(environment.networkKind.rawValue)",
            category: .refresh
        )

        var resultsByBundleID: [String: RefreshResult] = [:]

        // 1) 整批先取描述文件（数据还开着，门户请求走正常网络）。
        await taskManager.setProgress(
            id: task.id, progress: 0.15, stage: TaskStage(rawValue: "fetchingProfiles")
        )
        await emitStage("fetchingProfiles")
        var ready: [(record: InstalledAppRecord, profiles: [FetchedProvisioningProfile])] = []
        // 扩展模式识别（共用主 profile / 单独注册 /
        // 未知保守）在管线层统一决策：目标在此按证据
        // 组装、适配器按模式注册 / 复用 / 跳过，应用内
        // 与快捷指令（Wi-Fi / 四步）共用同一路径（见
        // HostSelfEntry.profileFetchTargets）。
        let hostDescriptor = hostDescriptorProvider()
        for record in records {
            if Task.isCancelled {
                let result = cancelledResult(
                    bundleID: record.bundleIdentifier, method: historyMethod,
                    displayName: record.name
                )
                resultsByBundleID[record.bundleIdentifier] = result
                await recordHistory(result, expirationDate: nil)
                continue
            }
            // 逐应用取 profile 阶段计时（串行）：与门户
            // 请求日志对齐判别耗时花在现拉、门户还是
            // 进程挂起间隔。
            let fetchStarted = Date()
            do {
                let targets = HostSelfEntry.profileFetchTargets(
                    record: record, descriptor: hostDescriptor
                )
                logger.info(
                    "取描述文件开始：\(record.bundleIdentifier)（网络 \(environment.networkKind.rawValue)，模式 \(mode.rawValue)）",
                    category: .refresh
                )
                let profiles = try await adapter.fetchProvisioningProfiles(
                    targets: targets
                )
                logger.info(
                    "取描述文件完成：\(record.bundleIdentifier)，\(profiles.count) 份，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(fetchStarted)))",
                    category: .refresh
                )
                ready.append((record, profiles))
            } catch {
                // 阶段判别日志：阶段 / 网络 / 模式 / 耗时 /
                // 底层原文齐全。侧载刷新不本地重签（无
                // CMS / 时间戳 / OCSP 网络依赖），失败若
                // 发生在此阶段即门户取 profile 阶段——数据
                // 尚未关闭（整批先取、后关数据注入），与
                // 关数据后的回环注入无关；原文区分 Apple
                // 拒绝 / 网络错误 / profile 解析失败。
                logger.warning(
                    "取描述文件失败：\(record.bundleIdentifier)，阶段 fetchingProfiles，网络 \(environment.networkKind.rawValue)，模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(fetchStarted)))，原文 \(SigningErrorMapping.underlyingDetail(error))",
                    category: .refresh
                )
                let result = failureResult(
                    bundleID: record.bundleIdentifier,
                    method: historyMethod,
                    message: error.localizedDescription,
                    displayName: record.name
                )
                resultsByBundleID[record.bundleIdentifier] = result
                await recordHistory(result, expirationDate: nil)
            }
        }

        // 2) 数据开关（整批一次）→ 探针 → 注入 → 恢复数据。
        if !ready.isEmpty {
            await taskManager.setProgress(
                id: task.id, progress: 0.4, stage: TaskStage(rawValue: "togglingDataOff")
            )
            await emitStage("togglingDataOff")
            let toggleOffStarted = Date()
            _ = await toggler.turnOffDataIfNeeded(mode: mode)
            logger.info(
                "关数据阶段完成：模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(toggleOffStarted)))（取描述文件已在此前完成，注入只走回环、无外网依赖）",
                category: .refresh
            )
            do {
                await taskManager.setProgress(
                    id: task.id, progress: 0.5, stage: TaskStage(rawValue: "injectingProfiles")
                )
                await emitStage("injectingProfiles")
                // 注入前补 connect：绑定配置 + 有已存配对文件时
                // 幂等启动 core；失败抛错走整批失败，不伪造。
                try await loopbackProvider.connect()
                // 注入前就绪门：真连上才放行；被拒绝（守护进程未
                // 监听，蜂窝冷启动）先一次重新发现 + 等待重试，仍
                // 不通抛诚实错误（未监听含开一次 Wi-Fi 的提示）。
                try await loopbackProvider.ensureLoopbackReadyForInstall()
                for (record, profiles) in ready {
                    if Task.isCancelled {
                        let result = cancelledResult(
                            bundleID: record.bundleIdentifier, method: historyMethod,
                            displayName: record.name
                        )
                        resultsByBundleID[record.bundleIdentifier] = result
                        await recordHistory(result, expirationDate: nil)
                        continue
                    }
                    let injectStarted = Date()
                    do {
                        for profile in profiles {
                            let response = try await loopbackProvider.execute(
                                request: DeviceRequest(
                                    command: "installProvisioningProfile",
                                    parameters: ["profileBase64": profile.data.base64EncodedString()]
                                )
                            )
                            guard response.isSuccess else {
                                throw AppError.network(reason: LocalizedText.string("refresh.error.injectProfileFailed", profile.bundleIdentifier))
                            }
                        }
                        let expiration = profiles.first?.expirationDate
                        let result = RefreshResult(
                            bundleIdentifier: record.bundleIdentifier,
                            isSuccess: true,
                            method: historyMethod,
                            finishedAt: Date(),
                            daysRemaining: expiration.map(daysRemaining(until:)),
                            displayName: record.name,
                            expirationDate: expiration
                        )
                        resultsByBundleID[record.bundleIdentifier] = result
                        await recordHistory(result, expirationDate: expiration)
                        logger.info(
                            "注入描述文件完成：\(record.bundleIdentifier)，阶段 injectingProfiles，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(injectStarted)))",
                            category: .refresh
                        )
                    } catch {
                        logger.warning(
                            "注入描述文件失败：\(record.bundleIdentifier)，阶段 injectingProfiles，网络 \(environment.networkKind.rawValue)，模式 \(mode.rawValue)，耗时 \(String(format: "%.2fs", Date().timeIntervalSince(injectStarted)))，原文 \(SigningErrorMapping.underlyingDetail(error))",
                            category: .refresh
                        )
                        let result = failureResult(
                            bundleID: record.bundleIdentifier,
                            method: historyMethod,
                            message: error.localizedDescription,
                            displayName: record.name
                        )
                        resultsByBundleID[record.bundleIdentifier] = result
                        await recordHistory(result, expirationDate: nil)
                    }
                }
            } catch {
                // 探针失败等整批错误：尚未出结果的应用全部记失败。
                logger.warning(
                    "注入前整批失败：阶段 injectingProfiles（connect/回环探针），网络 \(environment.networkKind.rawValue)，模式 \(mode.rawValue)，原文 \(SigningErrorMapping.underlyingDetail(error))",
                    category: .refresh
                )
                for (record, _) in ready where resultsByBundleID[record.bundleIdentifier] == nil {
                    let result = failureResult(
                        bundleID: record.bundleIdentifier,
                        method: historyMethod,
                        message: error.localizedDescription,
                        displayName: record.name
                    )
                    resultsByBundleID[record.bundleIdentifier] = result
                    await recordHistory(result, expirationDate: nil)
                }
            }
            await taskManager.setProgress(
                id: task.id, progress: 0.9, stage: TaskStage(rawValue: "togglingDataOn")
            )
            await emitStage("togglingDataOn")
            await toggler.turnOnDataIfNeeded()
        }

        let results = records.compactMap { resultsByBundleID[$0.bundleIdentifier] }
        let summary = RefreshAllResult(results: results, finishedAt: Date())
        await taskManager.setProgress(id: task.id, progress: 1.0, stage: .finishing)
        await emitStage("finishing")
        if summary.failureCount == 0 {
            await taskManager.setSuccess(id: task.id)
        } else {
            await taskManager.setFailure(
                id: task.id,
                errorCode: "refresh",
                message: LocalizedText.string("refresh.message.appsFailed", summary.failureCount)
            )
        }
        logger.info(
            "刷新批次完成：成功 \(summary.successCount)，失败 \(summary.failureCount)",
            category: .refresh
        )
        if let completionHandler {
            await completionHandler(summary, historyMethod)
        }
        return summary
    }

    // MARK: - 客人刷新

    private func runGuestRefresh(bundleID: String, method: RefreshMethod) async -> RefreshResult {
        await emitStage("preparing")
        guard let guest = locateGuest(bundleID: bundleID) else {
            let result = failureResult(
                bundleID: bundleID,
                method: method,
                message: LocalizedText.string("refresh.message.appNotFound", bundleID)
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
        if guest.dontSign || configuration.lcDontSignApp {
            // dontSign 客人按设计跳过签名；如实记成功（无需刷新），
            // 不假装签过。
            let result = RefreshResult(
                bundleIdentifier: bundleID,
                isSuccess: true,
                method: method,
                finishedAt: Date(),
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
        do {
            let records = try await certificateService.listCertificates()
            guard let active = records.first(where: \.isActive) else {
                throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
            }
            await emitStage("signing")
            // 客人重签走客人签名入口（宿主描述文件 / 不依赖门户
            // 登录，P8-020 同根因）：侧载入口 signAppBundle 收到
            // 外部 entitlements 即抛错、且要求门户会话，客人误走
            // 会在未登录时刷新失败。
            try await adapter.signGuestAppBundle(
                appURL: guest.bundleURL,
                certificateIdentifier: active.id
            )
            if let tweakFolder = guest.tweakFolder {
                for root in tweakRoots {
                    let folder = root.appendingPathComponent(tweakFolder, isDirectory: true)
                    if FileManager.default.fileExists(atPath: folder.path) {
                        _ = try await TweakSigner.signTweaks(
                            tweakFolderURL: folder,
                            force: true,
                            hasCertificate: { true },
                            fileSigner: { [adapter] urls in
                                try await adapter.signFiles(
                                    fileURLs: urls, certificateIdentifier: active.id
                                )
                            }
                        )
                        break
                    }
                }
            }
            let status = try await certificateService.certificateStatus(certificateID: active.id)
            let result = RefreshResult(
                bundleIdentifier: bundleID,
                isSuccess: true,
                method: method,
                finishedAt: Date(),
                daysRemaining: status.daysRemaining,
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        } catch {
            let result = failureResult(
                bundleID: bundleID, method: method,
                message: error.localizedDescription,
                displayName: guest.displayName
            )
            await recordHistory(result, expirationDate: nil)
            await emitStage("finishing")
            return result
        }
    }

    private struct GuestLocation {
        var bundleURL: URL
        var dontSign: Bool
        var tweakFolder: String?
        /// 客人应用显示名（Info.plist 实读，未知为 nil）。
        var displayName: String?
    }

    private func locateGuest(bundleID: String) -> GuestLocation? {
        let fileManager = FileManager.default
        for root in guestBundleRoots {
            let contents = (try? fileManager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for candidate in contents where candidate.pathExtension.lowercased() == "app" {
                let appInfo = NSDictionary(
                    contentsOf: candidate.appendingPathComponent("LCAppInfo.plist")
                ) as? [String: Any] ?? [:]
                let info = NSDictionary(
                    contentsOf: candidate.appendingPathComponent("Info.plist")
                ) as? [String: Any] ?? [:]
                let candidateID = appInfo["LCBundleIdentifier"] as? String
                    ?? info["CFBundleIdentifier"] as? String
                guard candidateID == bundleID else { continue }
                return GuestLocation(
                    bundleURL: candidate,
                    dontSign: appInfo["dontSign"] as? Bool ?? false,
                    tweakFolder: appInfo["LCTweakFolder"] as? String,
                    displayName: info["CFBundleDisplayName"] as? String
                        ?? info["CFBundleName"] as? String
                )
            }
        }
        return nil
    }

    // MARK: - 结果与历史

    private func failureResult(
        bundleID: String, method: RefreshMethod, message: String,
        logFailure: Bool = true, displayName: String? = nil
    ) -> RefreshResult {
        // 刷新失败的统一出口：结果进历史与弹窗的同时记 error
        // 日志（P8-023；此前只有批次 info，失败原因进不了
        // 错误日志页）。相同文案由日志层去重限频。
        if logFailure {
            logger.error(
                presentedMessage: message,
                context: "刷新失败（\(bundleID)）",
                category: .refresh
            )
        }
        return RefreshResult(
            bundleIdentifier: bundleID,
            isSuccess: false,
            method: method,
            finishedAt: Date(),
            errorDescription: message,
            displayName: displayName
        )
    }

    private func cancelledResult(
        bundleID: String, method: RefreshMethod, displayName: String? = nil
    ) -> RefreshResult {
        // 用户取消不是失败，不记 error 日志。
        failureResult(
            bundleID: bundleID, method: method,
            message: LocalizedText.string("refresh.message.cancelled"),
            logFailure: false, displayName: displayName
        )
    }

    private func recordHistory(_ result: RefreshResult, expirationDate: Date?) async {
        do {
            try await database.recordRefreshResult(
                bundleID: result.bundleIdentifier,
                succeeded: result.isSuccess,
                method: result.method,
                errorMessage: result.errorDescription,
                expirationDate: expirationDate,
                date: result.finishedAt
            )
        } catch {
            // 历史落盘失败不改刷新结论，但必须可见于日志。
            logger.error(
                "刷新历史落盘失败（\(result.bundleIdentifier)）：\(error.localizedDescription)",
                category: .refresh
            )
        }
    }

    private func daysRemaining(until date: Date) -> Int {
        // 向上取整（见 Date.remainingDays(asOf:)）：刚刷新约
        // 6.x 天报 7，与列表显示一致。
        max(0, date.remainingDays(asOf: Date()))
    }
}

// RefreshTests.swift — LiveStore Phase 5 Wave 1 测试
//
// 覆盖：模式判定矩阵（base 顺序）、数据库刷新历史、侧载批次管线
// （整批取描述文件、数据开关整批一次、探针失败、单应用失败不中断）、
// 客人重签、未知应用。设备/门户步骤用注入替身测编排；生产路径接
// 真实服务（替身不冒充功能完成）。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

/// 一次性闸门：wait 挂起直到 open（open 后直通），供
/// 运行登记 / 排队取消定位测试控制批次时序。
private final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldWait = lock.withLock { () -> Bool in
                if isOpen { return false }
                waiters.append(continuation)
                return true
            }
            if !shouldWait { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            let value = waiters
            waiters = []
            return value
        }
        pending.forEach { $0.resume() }
    }
}

/// 后台保活替身：计数 begin/end 配对。
private final class FakeBackgroundTask: RefreshBackgroundTaskKeeping, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var beginCount = 0
    private(set) var endCount = 0
    func begin() async { lock.withLock { beginCount += 1 } }
    func end() async { lock.withLock { endCount += 1 } }
}

private final class FakeAdapter: SideSignServiceProvider, @unchecked Sendable {
    var profileError: Error?
    var expiration = Date().addingTimeInterval(7 * 24 * 3600)
    private(set) var fetchedIdentifiers: [[String]] = []
    private(set) var fetchedTargets: [[ProvisioningProfileFetchTarget]] = []
    private(set) var signedBundles: [URL] = []
    /// 侧载入口与客人入口分开记录：客人刷新误走侧载入口
    /// （P8-020 同根因）时断言能抓住。
    private(set) var sideloadedSignedBundles: [URL] = []
    private(set) var guestSignedBundles: [URL] = []
    /// 取描述文件 / 客人签名闸门（时序测试用，默认直通）。
    var fetchGate: TestGate?
    var guestSignGate: TestGate?
    private let lock = NSLock()

    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {
        lock.withLock {
            signedBundles.append(appURL)
            sideloadedSignedBundles.append(appURL)
        }
    }
    func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws {
        if let guestSignGate { await guestSignGate.wait() }
        lock.withLock {
            signedBundles.append(appURL)
            guestSignedBundles.append(appURL)
        }
    }
    func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws {}
    func validateCertificate(certificateIdentifier: String) async throws -> Bool { true }
    func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus {
        CertificateStatus(isValid: true, serialNumber: "1", teamIdentifier: nil,
                          expiryDate: nil, daysRemaining: nil, reason: nil)
    }
    func fetchProvisioningProfiles(
        targets: [ProvisioningProfileFetchTarget]
    ) async throws -> [FetchedProvisioningProfile] {
        // 替身镜像管线规划：共用主 profile 的扩展跳过不取，
        // 其余（主 / 单独 / 未知已注册）逐个返回。
        let fetched = targets.filter {
            $0.extensionMode != .sharedMainProfile
        }.map(\.bundleIdentifier)
        lock.withLock {
            fetchedIdentifiers.append(fetched)
            fetchedTargets.append(targets)
        }
        if let fetchGate { await fetchGate.wait() }
        if let profileError { throw profileError }
        return fetched.map {
            FetchedProvisioningProfile(
                bundleIdentifier: $0, data: Data($0.utf8), expirationDate: expiration
            )
        }
    }
}

private final class FakeCertificateService: CertificateService, @unchecked Sendable {
    func listCertificates() async throws -> [CertificateRecord] {
        [CertificateRecord(id: "cert-1", isActive: true)]
    }
    func listSignableCertificates() async throws -> [CertificateRecord] { try await listCertificates() }
    func certificateStatus(certificateID: String) async throws -> CertificateStatus {
        CertificateStatus(isValid: true, serialNumber: certificateID, teamIdentifier: nil,
                          expiryDate: Date().addingTimeInterval(7 * 24 * 3600),
                          daysRemaining: 7, reason: nil)
    }
    func nextCertificateExpiry() async throws -> Date? { nil }
    func generateCertificate() async throws -> CertificateRecord { throw AppError.signing(reason: "n/a") }
    func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateRecord {
        throw AppError.signing(reason: "n/a")
    }
    func exportCertificate(certificateID: String) async throws -> URL { throw AppError.signing(reason: "n/a") }
    func deleteCertificate(certificateID: String) async throws {}
    func setActiveCertificate(certificateID: String) async throws {}
    func revokeCertificate(certificateID: String) async throws {}
}

private final class FakeLoopbackProvider: LoopbackProvider, @unchecked Sendable {
    let identifier = "fake"
    var loopbackEndpoint = LoopbackEndpoint.default
    var overridePeerIP: String?
    var excludedPeerIPs: [String] = []
    var ready = true
    var injectError: Error?
    /// 设备拒绝注入时回的原文（errorDescription）。
    var injectFailureDetail: String?
    private(set) var injectedCommands: [String] = []
    private let lock = NSLock()

    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { ready ? .connected : .unreachable }
    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        lock.withLock { injectedCommands.append(request.command) }
        if let injectError { throw injectError }
        if let injectFailureDetail {
            return DeviceResponse(isSuccess: false, errorDescription: injectFailureDetail)
        }
        return DeviceResponse(isSuccess: true)
    }
    func isLoopbackReady(timeout: TimeInterval) async -> Bool { ready }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws { loopbackEndpoint = endpoint }
}

private final class FakeToggler: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(isWiFiSatisfied: true)
    /// 关数据结论覆盖（nil = 按模式默认：开关模式成功）。
    var turnOffResult: Bool?
    private(set) var turnOffModes: [RefreshMode] = []
    private(set) var turnOnCount = 0
    private let lock = NSLock()

    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool {
        lock.withLock { turnOffModes.append(mode) }
        return turnOffResult ?? mode.requiresDataToggle
    }
    func turnOnDataIfNeeded() async { lock.withLock { turnOnCount += 1 } }
    func restoreDataIfLeftOff() async {}
}

// MARK: - 测试

final class RefreshTests: XCTestCase {

    private func makeService(
        adapter: FakeAdapter = FakeAdapter(),
        provider: FakeLoopbackProvider = FakeLoopbackProvider(),
        toggler: FakeToggler = FakeToggler(),
        guestRoots: [URL] = [],
        backgroundTask: FakeBackgroundTask = FakeBackgroundTask()
    ) throws -> (RefreshServiceImpl, DatabaseStack) {
        let database = try DatabaseStack(inMemory: true)
        let service = RefreshServiceImpl(
            database: database,
            adapter: adapter,
            certificateService: FakeCertificateService(),
            loopbackProvider: provider,
            toggler: toggler,
            taskManager: InMemoryTaskManager(),
            guestBundleRoots: guestRoots,
            tweakRoots: [],
            // 宿主自条目单独测（HostSelfEntryTests）；此处关掉，
            // 批次计数只含种子应用。
            hostDescriptorProvider: { nil },
            backgroundTaskFactory: { backgroundTask }
        )
        return (service, database)
    }

    private func seedSideloaded(
        _ database: DatabaseStack, bundleID: String, expiresInDays: Double
    ) async throws {
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: bundleID,
            target: .sideloaded,
            installedAt: Date().addingTimeInterval(-3600),
            profileExpirationDate: Date().addingTimeInterval(expiresInDays * 24 * 3600)
        ))
    }

    // MARK: 模式判定

    func testModeDecisionMatrix() {
        // 蜂窝会话优先于 Wi-Fi 直刷：三步进行中应用内
        // 批次拦截、自动续签让路，不与会话重复刷。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isWiFiSatisfied: true, hasActiveWorkflowSession: true)),
            .workflowToggle
        )
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                hasActiveWorkflowSession: true)),
            .workflowToggle
        )
        // 蜂窝应用内必转跳：无 Silent / override 直刷分支，
        // 也无「直接尝试」回退。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment()),
            .shortcutJumps
        )
        XCTAssertTrue(RefreshMode.shortcutJumps.requiresDataToggle)
        XCTAssertTrue(RefreshMode.workflowToggle.requiresDataToggle)
        XCTAssertFalse(RefreshMode.directWiFi.requiresDataToggle)
    }

    func testHistoryMethodRefinement() {
        // 应用内手动蜂窝转跳如实记应用内，不冒充快捷指令蜂窝；
        // intentCellular 只属于四步工作流入口显式传入。
        XCTAssertEqual(RefreshMode.shortcutJumps.historyMethod(callerMethod: .inAppManual), .inAppManual)
        XCTAssertEqual(RefreshMode.workflowToggle.historyMethod(callerMethod: .inAppManual), .inAppManual)
        XCTAssertEqual(RefreshMode.directWiFi.historyMethod(callerMethod: .inAppManual), .inAppManual)
        // 环境不可知被拦截时同样保留来源口径，不改写方式。
        XCTAssertEqual(RefreshMode.unknownNetwork.historyMethod(callerMethod: .inAppManual), .inAppManual)
        XCTAssertEqual(RefreshMode.unknownNetwork.historyMethod(callerMethod: .intentCellular), .intentCellular)
        // 调用方已标注来源时不改写。
        XCTAssertEqual(RefreshMode.shortcutJumps.historyMethod(callerMethod: .autoRefresh), .autoRefresh)
        XCTAssertEqual(RefreshMode.workflowToggle.historyMethod(callerMethod: .intentCellular), .intentCellular)
        XCTAssertEqual(RefreshMode.directWiFi.historyMethod(callerMethod: .intentWiFi), .intentWiFi)
    }

    // MARK: 侧载批次

    func testRefreshAllSuccessWritesHistoryAndExpiry() async throws {
        let adapter = FakeAdapter()
        let provider = FakeLoopbackProvider()
        let toggler = FakeToggler()
        let (service, database) = try makeService(adapter: adapter, provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 3)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.successCount, 2)
        XCTAssertEqual(summary.failureCount, 0)
        // 过期日升序：a 先刷。
        XCTAssertEqual(adapter.fetchedIdentifiers, [["com.example.a"], ["com.example.b"]])
        XCTAssertEqual(provider.injectedCommands, ["installProvisioningProfile", "installProvisioningProfile"])
        // 数据开关整批一次（Wi-Fi 模式不真开关，但判定点只过一次）。
        XCTAssertEqual(toggler.turnOffModes, [.directWiFi])
        XCTAssertEqual(toggler.turnOnCount, 1)

        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(history.allSatisfy { $0.succeeded && $0.method == RefreshMethod.inAppManual.rawValue })
        let record = try await database.installedAppRecord(bundleID: "com.example.a")
        XCTAssertNotNil(record?.expirationDate)
        XCTAssertGreaterThan(record?.expirationDate ?? .distantPast, Date().addingTimeInterval(6 * 24 * 3600))
    }

    func testProfileFetchFailureIsRecordedAndDoesNotToggle() async throws {
        let adapter = FakeAdapter()
        adapter.profileError = AppError.signing(reason: "未登录 Apple 开发者账号")
        let toggler = FakeToggler()
        let (service, database) = try makeService(adapter: adapter, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let result = try await service.refresh(bundleID: "com.example.a")
        XCTAssertFalse(result.isSuccess)
        XCTAssertTrue(result.errorDescription?.contains("未登录") ?? false)
        XCTAssertTrue(toggler.turnOffModes.isEmpty, "取描述文件全失败时不应开关数据")

        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.succeeded, false)
        // 失败不推进过期日。
        let record = try await database.installedAppRecord(bundleID: "com.example.a")
        XCTAssertLessThan(record?.expirationDate ?? .distantFuture, Date().addingTimeInterval(2 * 24 * 3600))
    }

    func testLoopbackUnreachableFailsBatchAndRestoresData() async throws {
        let provider = FakeLoopbackProvider()
        provider.ready = false
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment()
        let (service, database) = try makeService(provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 2)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.failureCount, 2)
        XCTAssertEqual(toggler.turnOffModes, [.shortcutJumps])
        XCTAssertEqual(toggler.turnOnCount, 1, "探针失败也必须恢复数据")
        XCTAssertTrue(provider.injectedCommands.isEmpty)
    }

    func testCellularInAppRefreshJumpsAndKeepsInAppMethod() async throws {
        // srv 2026-12-08 决定：应用内蜂窝刷新走转跳，不直刷；
        // 历史方式如实记应用内，不冒充快捷指令蜂窝。
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment()
        let (service, database) = try makeService(toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let result = try await service.refresh(bundleID: "com.example.a")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.method, .inAppManual)
        XCTAssertEqual(toggler.turnOffModes, [.shortcutJumps])
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.first?.method, RefreshMethod.inAppManual.rawValue)
    }

    func testUnknownNetworkFailsBatchWithoutJumpOrDirect() async throws {
        // 环境不可知：不转跳 TurnOffData、不直刷，整批诚实
        // 失败写历史，数据开关一次都不碰。
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(networkKind: .unknown)
        let (service, database) = try makeService(toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 2)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.failureCount, 2)
        XCTAssertEqual(summary.successCount, 0)
        XCTAssertTrue(toggler.turnOffModes.isEmpty, "不可知时不应开关数据 / 转跳")
        XCTAssertEqual(toggler.turnOnCount, 0)
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(history.allSatisfy { !$0.succeeded })
    }

    // MARK: 客人 / 未知

    func testGuestRefreshResignsBundle() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refresh-tests-\(UUID().uuidString)", isDirectory: true)
        let appURL = root.appendingPathComponent("Guest.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.guest"]
        try (info as NSDictionary).write(to: appURL.appendingPathComponent("Info.plist"))

        let adapter = FakeAdapter()
        let (service, database) = try makeService(adapter: adapter, guestRoots: [root])
        let result = try await service.refresh(bundleID: "com.example.guest")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(adapter.signedBundles, [appURL])
        // 客人刷新必须走客人签名入口，不走侧载入口。
        XCTAssertEqual(adapter.guestSignedBundles, [appURL])
        XCTAssertTrue(adapter.sideloadedSignedBundles.isEmpty)
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.first?.bundleIdentifier, "com.example.guest")
        XCTAssertEqual(history.first?.succeeded, true)
    }

    func testUnknownAppFailsWithHistory() async throws {
        let (service, database) = try makeService()
        let result = try await service.refresh(bundleID: "com.example.missing")
        XCTAssertFalse(result.isSuccess)
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.succeeded, false)
    }

    func testRefreshAllWithNoAppsIsEmptySuccess() async throws {
        let (service, _) = try makeService()
        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.results.count, 0)
        XCTAssertEqual(summary.failureCount, 0)
    }

    // MARK: 关数据失败 / 注入原文 / 保活 / 运行登记

    /// 轮询等条件成立（上限约 5 秒），时序测试用。
    private func waitUntil(
        _ condition: @escaping () async -> Bool
    ) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    func testTurnOffFailureSkipsInjectionRecordsHistoryAndRestores() async throws {
        // P8-038：开关模式关数据未确认（turnOff=false）整批
        // 不注入，ready 应用逐个记失败历史（文案明示关数据
        // 失败），仍尝试恢复数据。
        let provider = FakeLoopbackProvider()
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment()
        toggler.turnOffResult = false
        let (service, database) = try makeService(provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 2)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.successCount, 0)
        XCTAssertEqual(summary.failureCount, 2)
        XCTAssertTrue(provider.injectedCommands.isEmpty, "关数据失败不得注入")
        XCTAssertEqual(toggler.turnOffModes, [.shortcutJumps])
        XCTAssertEqual(toggler.turnOnCount, 1, "关数据失败仍必须尝试恢复数据")
        let expected = LocalizedText.string("refresh.message.dataTurnOffFailed")
        XCTAssertTrue(summary.results.allSatisfy { $0.errorDescription == expected })
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(history.allSatisfy { !$0.succeeded && $0.errorMessage == expected })
    }

    func testActiveCellularSessionBlocksInAppBatch() async throws {
        // 快捷指令蜂窝会话进行中：应用内批次整批拦截
        // （不取文件、不注入、不开关数据），历史如实记
        // 失败，文案明示会话进行中不误导查 TurnOffData。
        let adapter = FakeAdapter()
        let provider = FakeLoopbackProvider()
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(hasActiveWorkflowSession: true)
        let (service, database) = try makeService(
            adapter: adapter, provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.failureCount, 1)
        XCTAssertTrue(adapter.fetchedIdentifiers.isEmpty, "拦截不得取文件")
        XCTAssertTrue(provider.injectedCommands.isEmpty)
        XCTAssertTrue(toggler.turnOffModes.isEmpty, "拦截不得开关数据")
        XCTAssertEqual(toggler.turnOnCount, 0)
        let expected = LocalizedText.string(
            "refresh.message.cellularWorkflowActive")
        XCTAssertEqual(summary.results.first?.errorDescription, expected)
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.succeeded, false)
    }

    func testDirectWiFiTurnOffFalseStillInjects() async throws {
        // Wi-Fi 直刷不需要开关：turnOff=false 视为通过，
        // 不得误拦注入。
        let provider = FakeLoopbackProvider()
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(isWiFiSatisfied: true)
        toggler.turnOffResult = false
        let (service, database) = try makeService(provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.successCount, 1)
        XCTAssertEqual(provider.injectedCommands, ["installProvisioningProfile"])
    }

    func testInjectFailureSurfacesDeviceErrorDetail() async throws {
        // 设备拒绝注入的原文进失败文案与历史，不只给通用句。
        let provider = FakeLoopbackProvider()
        provider.injectFailureDetail = "device said no (42)"
        let (service, database) = try makeService(provider: provider)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let result = try await service.refresh(bundleID: "com.example.a")
        XCTAssertFalse(result.isSuccess)
        XCTAssertTrue(
            result.errorDescription?.contains("device said no (42)") ?? false,
            "失败文案应含设备原文，实际：\(result.errorDescription ?? "nil")"
        )
        let history = try await database.refreshHistory()
        XCTAssertTrue(history.first?.errorMessage?.contains("device said no (42)") ?? false)
    }

    func testBackgroundTaskPairedForBatchAndGuest() async throws {
        // 批次与客人刷新都 begin/end 配对保活。
        let backgroundTask = FakeBackgroundTask()
        let (service, database) = try makeService(backgroundTask: backgroundTask)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        _ = try await service.refreshAll()
        XCTAssertEqual(backgroundTask.beginCount, 1)
        XCTAssertEqual(backgroundTask.endCount, 1)
        // 客人路径（未知应用也走客人管线）同样配对。
        _ = try await service.refresh(bundleID: "com.example.missing")
        XCTAssertEqual(backgroundTask.beginCount, 2)
        XCTAssertEqual(backgroundTask.endCount, 2)
    }

    func testRunningRegistrationOnlyForExecutingBatch() async throws {
        // 入队不登记：第二批排队时 refreshStatus 查不到它，
        // cancelRefresh 打不到排队批、也不误杀运行批。
        let adapter = FakeAdapter()
        let gate = TestGate()
        adapter.fetchGate = gate
        let (service, database) = try makeService(adapter: adapter)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 2)

        let first = Task { try await service.refresh(bundleID: "com.example.a") }
        let firstRunning = await waitUntil { adapter.fetchedIdentifiers.count == 1 }
        XCTAssertTrue(firstRunning)
        let refreshingWhileRunning = await service.isRefreshing
        XCTAssertTrue(refreshingWhileRunning)
        let firstStatus = try await service.refreshStatus(bundleID: "com.example.a")
        XCTAssertNotNil(firstStatus)

        let second = Task { try await service.refresh(bundleID: "com.example.b") }
        // 给第二批入队时间；它只能排队（tail 串行），不得登记。
        try? await Task.sleep(nanoseconds: 300_000_000)
        let queuedStatus = try await service.refreshStatus(bundleID: "com.example.b")
        XCTAssertNil(queuedStatus, "排队批不得冒充运行中")
        try await service.cancelRefresh(bundleID: "com.example.b")

        gate.open()
        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertTrue(firstResult.isSuccess, "取消排队批不得误杀运行批")
        XCTAssertTrue(secondResult.isSuccess, "排队批未被取消，轮到它应正常执行")
        let refreshingAfter = await service.isRefreshing
        XCTAssertFalse(refreshingAfter, "批次结束登记必须清除")
        let statusAfter = try await service.refreshStatus(bundleID: "com.example.a")
        XCTAssertNil(statusAfter)
    }

    func testGuestRefreshRegistersRunningAndCancellable() async throws {
        // 客人单刷同样登记：isRefreshing 可见、refreshStatus
        // 可查、cancelRefresh 可定位（任务转 cancelled）。
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refresh-tests-\(UUID().uuidString)", isDirectory: true)
        let appURL = root.appendingPathComponent("Guest.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.guest"]
        try (info as NSDictionary).write(to: appURL.appendingPathComponent("Info.plist"))

        let adapter = FakeAdapter()
        let gate = TestGate()
        adapter.guestSignGate = gate
        let (service, _) = try makeService(adapter: adapter, guestRoots: [root])

        let refresh = Task { try await service.refresh(bundleID: "com.example.guest") }
        let registered = await waitUntil {
            ((try? await service.refreshStatus(bundleID: "com.example.guest")) ?? nil) != nil
        }
        XCTAssertTrue(registered, "客人单刷运行中应可查状态")
        let refreshing = await service.isRefreshing
        XCTAssertTrue(refreshing, "客人单刷运行中 isRefreshing 应可见")

        try await service.cancelRefresh(bundleID: "com.example.guest")
        let cancelledStatus = try await service.refreshStatus(bundleID: "com.example.guest")
        XCTAssertEqual(cancelledStatus?.status, .cancelled)

        gate.open()
        _ = try await refresh.value
        let refreshingAfter = await service.isRefreshing
        XCTAssertFalse(refreshingAfter)
    }

    // MARK: 刷新记录删除（左划单条 / 清除全部）

    func testDeleteSingleHistoryEntryKeepsAppAndOtherEntries() async throws {
        let (_, database) = try makeService()
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 3)
        try await database.recordRefreshResult(
            bundleID: "com.example.a", succeeded: true, method: .inAppManual,
            errorMessage: nil, expirationDate: nil,
            date: Date().addingTimeInterval(-120)
        )
        try await database.recordRefreshResult(
            bundleID: "com.example.a", succeeded: false, method: .inAppManual,
            errorMessage: "boom", expirationDate: nil,
            date: Date().addingTimeInterval(-60)
        )
        let before = try await database.refreshHistory()
        XCTAssertEqual(before.count, 2)
        let target = try XCTUnwrap(before.first)

        let deleted = try await database.deleteRefreshHistoryEntry(id: target.id)
        XCTAssertTrue(deleted)
        let after = try await database.refreshHistory()
        XCTAssertEqual(after.count, 1)
        XCTAssertNotEqual(after.first?.id, target.id)
        // 只删记录：应用记录仍在。
        let record = try await database.installedAppRecord(bundleID: "com.example.a")
        XCTAssertNotNil(record)
        // 再删同一条：如实返回 false，不误删剩余记录。
        let deletedAgain = try await database.deleteRefreshHistoryEntry(id: target.id)
        XCTAssertFalse(deletedAgain)
        let remaining = try await database.refreshHistory()
        XCTAssertEqual(remaining.count, 1)
    }

    func testClearRefreshHistoryKeepsApps() async throws {
        let (_, database) = try makeService()
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 3)
        for offset in [-120.0, -60.0] {
            try await database.recordRefreshResult(
                bundleID: "com.example.a", succeeded: true, method: .inAppManual,
                errorMessage: nil, expirationDate: nil,
                date: Date().addingTimeInterval(offset)
            )
        }
        let cleared = try await database.clearRefreshHistory()
        XCTAssertEqual(cleared, 2)
        let history = try await database.refreshHistory()
        XCTAssertTrue(history.isEmpty)
        let latest = try await database.latestRefreshAttempt()
        XCTAssertNil(latest)
        // 只删记录：应用记录仍在；空历史再清为 0 条。
        let record = try await database.installedAppRecord(bundleID: "com.example.a")
        XCTAssertNotNil(record)
        let clearedAgain = try await database.clearRefreshHistory()
        XCTAssertEqual(clearedAgain, 0)
    }
    // MARK: 快捷指令分段管线（srv 2026-12-11 改版）

    func testShortcutWiFiForcesDirectRefreshWithoutProbing() async throws {
        // 快捷指令已判 Wi-Fi：管线不探测（toggler 环境为
        // 蜂窝也不分流 / 转跳），强制直刷、历史记 intentWiFi。
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(isWiFiSatisfied: false)
        let (service, database) = try makeService(toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        let summary = try await service.refreshAllForShortcutWiFi()
        XCTAssertEqual(summary.successCount, 1)
        XCTAssertEqual(toggler.turnOffModes, [.directWiFi],
                       "强制直刷模式，不按探测结论转跳")
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.first?.method, RefreshMethod.intentWiFi.rawValue)
    }

    func testCellularPhasesDeferHistoryAndNotificationToFinalize() async throws {
        // Begin 取文件 / Continue 注入都不写历史不发通知；
        // Finish finalize 才落盘 + 完成回调一次。
        let adapter = FakeAdapter()
        let provider = FakeLoopbackProvider()
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(isWiFiSatisfied: false)
        let (service, database) = try makeService(
            adapter: adapter, provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        final class CompletionBox: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var methods: [RefreshMethod] = []
            func record(_ method: RefreshMethod) {
                lock.withLock { methods.append(method) }
            }
        }
        let completions = CompletionBox()
        await service.setCompletionHandler { _, method in
            completions.record(method)
        }

        let batch = try await service.prepareCellularRefreshAll()
        XCTAssertTrue(batch.hasReadyApps)
        XCTAssertEqual(batch.apps.count, 1)
        XCTAssertTrue(provider.injectedCommands.isEmpty,
                      "取文件段不得注入")
        var history = try await database.refreshHistory()
        XCTAssertTrue(history.isEmpty, "取文件段不得写历史")
        XCTAssertTrue(completions.methods.isEmpty, "取文件段不得发通知")
        XCTAssertTrue(toggler.turnOffModes.isEmpty, "分段管线不开关数据")

        let snapshots = await service.injectPreparedCellularRefresh(batch)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertTrue(snapshots[0].isSuccess)
        XCTAssertEqual(provider.injectedCommands, ["installProvisioningProfile"])
        history = try await database.refreshHistory()
        XCTAssertTrue(history.isEmpty, "注入段不得写历史")
        XCTAssertTrue(completions.methods.isEmpty, "注入段不得发通知")

        let summary = await service.finalizeCellularRefresh(results: snapshots)
        XCTAssertEqual(summary.successCount, 1)
        history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 1, "结束步必落盘")
        XCTAssertEqual(history.first?.method, RefreshMethod.intentCellular.rawValue)
        XCTAssertEqual(completions.methods, [.intentCellular],
                       "结束步完成回调只发一次")
    }

    func testCellularPrepareFetchFailureCarriedToFinalize() async throws {
        let adapter = FakeAdapter()
        adapter.profileError = AppError.signing(reason: "portal down")
        let (service, database) = try makeService(adapter: adapter)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        let batch = try await service.prepareCellularRefreshAll()
        XCTAssertFalse(batch.hasReadyApps, "取文件失败不要求关数据")
        let snapshots = await service.injectPreparedCellularRefresh(batch)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertFalse(snapshots[0].isSuccess)
        XCTAssertTrue(snapshots[0].errorMessage?.contains("portal down") ?? false)
        _ = await service.finalizeCellularRefresh(results: snapshots)
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.succeeded, false)
    }

}

// MARK: - P8-039 应用内蜂窝恢复转跳

/// 蜂窝接口存在性探测替身（恢复转跳判别用）。
private final class RestoreProbe: NetworkEnvironmentProbing, @unchecked Sendable {
    enum Presence { case present, absent, unknown }
    private let lock = NSLock()
    private var _presence: Presence = .present
    var presence: Presence {
        get { lock.withLock { _presence } }
        set { lock.withLock { _presence = newValue } }
    }
    func probeNetworkEnvironment(
        timeout: TimeInterval
    ) async -> NetworkEnvironmentProbeResult {
        switch presence {
        case .present:
            return NetworkEnvironmentProbeResult(
                kind: .cellular, interfaceKinds: [.cellular])
        case .absent:
            return NetworkEnvironmentProbeResult(
                kind: .unknown, interfaceKinds: [.other])
        case .unknown:
            return NetworkEnvironmentProbeResult(
                kind: .unknown, interfaceKinds: nil, timedOut: true)
        }
    }
}

private final class RestoreOpenedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [String] = []
    var urls: [String] { lock.withLock { _urls } }
    func append(_ url: String) { lock.withLock { _urls.append(url) } }

}

final class InAppCellularRestoreTests: XCTestCase {

    private func makeManager(
        configuration: Configuration,
        probe: RestoreProbe,
        opened: RestoreOpenedBox,
        opener: @escaping @Sendable (URL) -> Bool
    ) -> CellularDataToggleManager {
        CellularDataToggleManager(
            configuration: configuration,
            provider: FakeLoopbackProvider(),
            coordinator: CellularWorkflowCoordinator(
                sessionFileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("restore-tests-\(UUID().uuidString).json")
            ),
            networkProbe: probe,
            shortcutOpener: { url in
                opened.append(url.absoluteString)
                return opener(url)
            },
            turnOffBaseDelay: 0,
            turnOnBaseDelay: 0,
            toggleVerificationTimeout: 0.3,
            toggleVerificationPollInterval: 0.05
        )
    }

    private func makeConfiguration() -> (Configuration, String) {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        return (Configuration(standard: suite, appGroup: suite), suiteName)
    }

    func testForegroundRetryJumpsTurnOnAfterBackgroundOpenFailure() async {
        // P8-039：批次终局在后台打开 TurnOnData 失败后，
        // 回前台重试必须仍能转跳（授权不得随终局清掉），
        // 数据不得停在关闭。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = RestoreProbe()
        let opened = RestoreOpenedBox()
        let turnOnAttempts = RestoreOpenedBox()
        let manager = makeManager(
            configuration: configuration, probe: probe, opened: opened
        ) { url in
            if url.absoluteString.contains("TurnOffData") {
                probe.presence = .absent
                return true
            }
            turnOnAttempts.append(url.absoluteString)
            // 首次（后台终局）打开失败；回前台重试打开成功
            // 且数据真恢复。
            if turnOnAttempts.urls.count == 1 { return false }
            probe.presence = .present
            return true
        }
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff,
                      "后台打开失败镜像必须保留")
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(turnOnAttempts.urls.count, 2,
                       "回前台重试必须再转跳 TurnOnData")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff,
                       "重试恢复成功必须清镜像")
    }

    func testAlreadyOffVerifiedBatchStillJumpsTurnOn() async {
        // 镜像残留 + 数据确已关：本批跳过 TurnOffData 早退，
        // 终局仍欠 TurnOnData 转跳（P8-039 第二入口）。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.cellularRefreshDataTurnedOff = true
        let probe = RestoreProbe()
        probe.presence = .absent
        let opened = RestoreOpenedBox()
        let manager = makeManager(
            configuration: configuration, probe: probe, opened: opened
        ) { url in
            if url.absoluteString.contains("TurnOnData") {
                probe.presence = .present
            }
            return true
        }
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        XCTAssertTrue(opened.urls.isEmpty, "已关核实不得重复转跳 TurnOffData")
        await manager.turnOnDataIfNeeded()
        XCTAssertEqual(opened.urls.count, 1)
        XCTAssertTrue(opened.urls[0].contains("TurnOnData"),
                      "终局必须转跳 TurnOnData 恢复数据")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }

    func testStaleMirrorWithoutBatchNeverJumpsOnForeground() async {
        // 隔离回归：无本轮确认批次的陈旧镜像，打开 App /
        // 回前台永不自动转跳（上一批 ShortcutJumpGate）。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        configuration.cellularRefreshDataTurnedOff = true
        let probe = RestoreProbe()
        probe.presence = .absent
        let opened = RestoreOpenedBox()
        let manager = makeManager(
            configuration: configuration, probe: probe, opened: opened
        ) { _ in true }
        await manager.restoreDataIfLeftOff()
        XCTAssertTrue(opened.urls.isEmpty, "无授权前台恢复不得转跳")
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff,
                      "数据仍关着镜像保留待下一次确认恢复")
    }

    func testRetrySkipsJumpWhenDataManuallyRestored() async {
        // 终局转跳未核实后用户手动开数据：回前台重试探针
        // 核实已恢复，清镜像不惊跳。
        let (configuration, suiteName) = makeConfiguration()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let probe = RestoreProbe()
        let opened = RestoreOpenedBox()
        let manager = makeManager(
            configuration: configuration, probe: probe, opened: opened
        ) { url in
            if url.absoluteString.contains("TurnOffData") {
                probe.presence = .absent
            }
            // TurnOnData 打开但数据未真恢复（核实不过）。
            return true
        }
        let turnedOff = await manager.turnOffDataIfNeeded(mode: .shortcutJumps)
        XCTAssertTrue(turnedOff)
        await manager.turnOnDataIfNeeded()
        XCTAssertEqual(opened.urls.count, 2)
        XCTAssertTrue(configuration.cellularRefreshDataTurnedOff)
        probe.presence = .present
        await manager.restoreDataIfLeftOff()
        XCTAssertEqual(opened.urls.count, 2, "数据已手动恢复不得再惊跳")
        XCTAssertFalse(configuration.cellularRefreshDataTurnedOff)
    }
}

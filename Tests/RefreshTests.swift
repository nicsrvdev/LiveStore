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
    private let lock = NSLock()

    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {
        lock.withLock {
            signedBundles.append(appURL)
            sideloadedSignedBundles.append(appURL)
        }
    }
    func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws {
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
    private(set) var injectedCommands: [String] = []
    private let lock = NSLock()

    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { ready ? .connected : .unreachable }
    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        lock.withLock { injectedCommands.append(request.command) }
        if let injectError { throw injectError }
        return DeviceResponse(isSuccess: true)
    }
    func isLoopbackReady(timeout: TimeInterval) async -> Bool { ready }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws { loopbackEndpoint = endpoint }
}

private final class FakeToggler: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(isWiFiSatisfied: true)
    private(set) var turnOffModes: [RefreshMode] = []
    private(set) var turnOnCount = 0
    private let lock = NSLock()

    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool {
        lock.withLock { turnOffModes.append(mode) }
        return mode.requiresDataToggle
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
        guestRoots: [URL] = []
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
            hostDescriptorProvider: { nil }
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
        // srv 2026-12-08 决定：蜂窝不做直刷。Wi-Fi 直刷压过工作流。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isWiFiSatisfied: true, hasActiveWorkflowSession: true)),
            .directWiFi
        )
        // 工作流会话次之（快捷指令负责开关，锁屏续签）。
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
        XCTAssertEqual(RefreshMode.shortcutJumps.historyMethod(callerMethod: .inAppManual), .intentCellular)
        XCTAssertEqual(RefreshMode.workflowToggle.historyMethod(callerMethod: .inAppManual), .intentCellular)
        XCTAssertEqual(RefreshMode.directWiFi.historyMethod(callerMethod: .inAppManual), .inAppManual)
        // 调用方已标注来源时不改写。
        XCTAssertEqual(RefreshMode.shortcutJumps.historyMethod(callerMethod: .autoRefresh), .autoRefresh)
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

    func testCellularInAppRefreshJumpsAndStampsIntentMethod() async throws {
        // srv 2026-12-08 决定：应用内蜂窝刷新走转跳，不直刷。
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment()
        let (service, database) = try makeService(toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let result = try await service.refresh(bundleID: "com.example.a")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.method, .intentCellular)
        XCTAssertEqual(toggler.turnOffModes, [.shortcutJumps])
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
}

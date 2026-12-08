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
    private(set) var signedBundles: [URL] = []
    private let lock = NSLock()

    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {
        lock.withLock { signedBundles.append(appURL) }
    }
    func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws {}
    func validateCertificate(certificateIdentifier: String) async throws -> Bool { true }
    func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus {
        CertificateStatus(isValid: true, serialNumber: "1", teamIdentifier: nil,
                          expiryDate: nil, daysRemaining: nil, reason: nil)
    }
    func fetchProvisioningProfiles(bundleIdentifiers: [String]) async throws -> [FetchedProvisioningProfile] {
        lock.withLock { fetchedIdentifiers.append(bundleIdentifiers) }
        if let profileError { throw profileError }
        return bundleIdentifiers.map {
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
            tweakRoots: []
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
            certificateExpiryDate: Date().addingTimeInterval(expiresInDays * 24 * 3600)
        ))
    }

    // MARK: 模式判定

    func testModeDecisionMatrix() {
        // Silent 压过一切（含工作流会话）。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isSilent: true, hasActiveWorkflowSession: true,
                isCellularRefreshEnabled: true)),
            .directSilent
        )
        // Wi-Fi 次之。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isWiFiSatisfied: true, hasActiveWorkflowSession: true,
                isCellularRefreshEnabled: true)),
            .directWiFi
        )
        // 工作流会话压过 override（快捷指令负责开关）。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                hasActiveWorkflowSession: true, isOverridePeerSet: true,
                isOverridePeerReachable: true, isCellularRefreshEnabled: true)),
            .workflowToggle
        )
        // override 已设且可达 → 直连；已设不可达 → 不回退，走跳转。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isOverridePeerSet: true, isOverridePeerReachable: true,
                isCellularRefreshEnabled: true)),
            .directOverride
        )
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                isOverridePeerSet: true, isOverridePeerReachable: false,
                isCellularRefreshEnabled: true)),
            .shortcutJumps
        )
        // 蜂窝刷新关 → 直接尝试（工作流会话也不开关）。
        XCTAssertEqual(
            RefreshModeDecision.decide(RefreshEnvironment(
                hasActiveWorkflowSession: true, isCellularRefreshEnabled: false)),
            .direct
        )
        XCTAssertEqual(RefreshModeDecision.decide(RefreshEnvironment()), .direct)
    }

    func testHistoryMethodRefinement() {
        XCTAssertEqual(RefreshMode.directSilent.historyMethod(callerMethod: .inAppManual), .silentCellular)
        XCTAssertEqual(RefreshMode.directOverride.historyMethod(callerMethod: .inAppManual), .directLoopback)
        XCTAssertEqual(RefreshMode.workflowToggle.historyMethod(callerMethod: .inAppManual), .intentCellular)
        // 调用方已标注来源时不改写。
        XCTAssertEqual(RefreshMode.directSilent.historyMethod(callerMethod: .autoRefresh), .autoRefresh)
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
        toggler.env = RefreshEnvironment(isCellularRefreshEnabled: true)
        let (service, database) = try makeService(provider: provider, toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)
        try await seedSideloaded(database, bundleID: "com.example.b", expiresInDays: 2)

        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.failureCount, 2)
        XCTAssertEqual(toggler.turnOffModes, [.shortcutJumps])
        XCTAssertEqual(toggler.turnOnCount, 1, "探针失败也必须恢复数据")
        XCTAssertTrue(provider.injectedCommands.isEmpty)
    }

    func testSilentModeStampsSilentMethod() async throws {
        let toggler = FakeToggler()
        toggler.env = RefreshEnvironment(isSilent: true, isCellularRefreshEnabled: true)
        let (service, database) = try makeService(toggler: toggler)
        try await seedSideloaded(database, bundleID: "com.example.a", expiresInDays: 1)

        let result = try await service.refresh(bundleID: "com.example.a")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.method, .silentCellular)
        XCTAssertEqual(toggler.turnOffModes, [.directSilent])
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
}

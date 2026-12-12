// Phase7Wave2Tests.swift — LiveStore Phase 7 Wave 2 测试
//
// 覆盖：步进卡阶段映射（下载 4 / Wi-Fi·直连 4 / 跳转 6）、
// 健康 verdict 映射与 AppState 同源写入、历史批次分组与刷新头
// 格式化、设置折叠持久化、版本派生、证书横幅状态、单行内联
// 判定、步进卡生命周期（finish 清卡 / 新卡不被旧计时清掉）、
// 刷新管线阶段发射。设备/门户步骤用注入替身测编排；
// 生产路径接真实服务（替身不冒充功能完成）。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class FakeHealthService: HealthCheckService, @unchecked Sendable {
    var verdict: HealthBannerVerdict = .green
    var error: Error?

    func runHealthCheck() async throws -> HealthCheckResult {
        if let error { throw error }
        return HealthCheckResult(verdict: verdict, items: [], checkedAt: Date())
    }

    func checkItem(_ item: HealthCheckItem) async throws -> HealthCheckItemResult {
        HealthCheckItemResult(item: item, isPassing: true)
    }

    func evaluateOverallHealth(items: [HealthCheckItemResult]) -> HealthBannerVerdict {
        verdict
    }
}

private final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var stages: [String] = []

    func record(_ stage: String) {
        lock.withLock { stages.append(stage) }
    }
}

private final class FakeAdapter: SideSignServiceProvider, @unchecked Sendable {
    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws {}
    func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws {}
    func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws {}
    func validateCertificate(certificateIdentifier: String) async throws -> Bool { true }
    func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus {
        CertificateStatus(isValid: true, serialNumber: "1", teamIdentifier: nil,
                          expiryDate: nil, daysRemaining: nil, reason: nil)
    }
    func fetchProvisioningProfiles(
        targets: [ProvisioningProfileFetchTarget]
    ) async throws -> [FetchedProvisioningProfile] {
        targets.filter { $0.extensionMode != .sharedMainProfile }.map {
            FetchedProvisioningProfile(
                bundleIdentifier: $0.bundleIdentifier,
                data: Data($0.bundleIdentifier.utf8),
                expirationDate: Date().addingTimeInterval(7 * 24 * 3600)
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

    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { .connected }
    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        DeviceResponse(isSuccess: true)
    }
    func isLoopbackReady(timeout: TimeInterval) async -> Bool { true }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws { loopbackEndpoint = endpoint }
}

private final class FakeToggler: CellularDataToggling, @unchecked Sendable {
    var env = RefreshEnvironment(isWiFiSatisfied: true)
    var hasActiveWorkflowSession: Bool { env.hasActiveWorkflowSession }
    func environment() async -> RefreshEnvironment { env }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool { mode.requiresDataToggle }
    func turnOnDataIfNeeded() async {}
    func restoreDataIfLeftOff() async {}
}

// MARK: - 测试

final class Phase7Wave2Tests: XCTestCase {

    // MARK: 步进卡阶段映射

    func testStepProgressDownloadStages() {
        var card = StepProgressState(kind: .download)
        XCTAssertEqual(card.kind.steps.map(\.id), ["prepare", "download", "sign", "install"])
        card.advance(stage: "preparing")
        XCTAssertEqual(card.currentIndex, 0)
        card.advance(stage: "downloading")
        XCTAssertEqual(card.currentIndex, 1)
        card.advance(stage: "signing")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "installing")
        XCTAssertEqual(card.currentIndex, 3)
        XCTAssertFalse(card.isFinished)
        card.complete()
        XCTAssertTrue(card.isFinished)
    }

    func testStepProgressWiFiRefreshStages() {
        var card = StepProgressState(kind: .refreshWiFi)
        XCTAssertEqual(
            card.kind.steps.map(\.id),
            ["prepare", "fetchProfiles", "injectProfiles", "finish"]
        )
        card.advance(stage: "fetchingProfiles")
        XCTAssertEqual(card.currentIndex, 1)
        // Wi-Fi 不开关数据：toggling 阶段映射到注入/完成，不出现开关步。
        card.advance(stage: "togglingDataOff")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "togglingDataOn")
        XCTAssertEqual(card.currentIndex, 3)
        card.advance(stage: "finishing")
        XCTAssertEqual(card.currentIndex, 3)
    }

    func testStepProgressJumpsRefreshStages() {
        var card = StepProgressState(kind: .refreshJumps)
        XCTAssertEqual(
            card.kind.steps.map(\.id),
            ["prepare", "fetchProfiles", "toggleOff", "injectProfiles", "toggleOn", "finish"]
        )
        card.advance(stage: "fetchingProfiles")
        XCTAssertEqual(card.currentIndex, 1)
        card.advance(stage: "togglingDataOff")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "injectingProfiles")
        XCTAssertEqual(card.currentIndex, 3)
        card.advance(stage: "togglingDataOn")
        XCTAssertEqual(card.currentIndex, 4)
        card.advance(stage: "finishing")
        XCTAssertEqual(card.currentIndex, 5)
    }

    func testStepProgressNeverRegressesAndIgnoresUnknownStage() {
        var card = StepProgressState(kind: .refreshWiFi)
        card.advance(stage: "injectingProfiles")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "preparing")
        XCTAssertEqual(card.currentIndex, 2)
        card.advance(stage: "no-such-stage")
        XCTAssertEqual(card.currentIndex, 2)
        card.fail()
        XCTAssertTrue(card.isFailed)
        XCTAssertEqual(card.currentIndex, 2)
    }

    func testStepProgressKindFromMode() {
        XCTAssertEqual(StepProgressKind(mode: .directWiFi), .refreshWiFi)
        XCTAssertEqual(StepProgressKind(mode: .workflowToggle), .refreshJumps)
        XCTAssertEqual(StepProgressKind(mode: .shortcutJumps), .refreshJumps)
    }

    // MARK: 健康 verdict 映射与同源写入

    func testHealthVerdictMapping() {
        XCTAssertEqual(HealthVerdict(bannerVerdict: .green), .healthy)
        XCTAssertEqual(HealthVerdict(bannerVerdict: .orange), .degraded)
        XCTAssertEqual(HealthVerdict(bannerVerdict: .red), .unhealthy)
        XCTAssertEqual(HealthVerdict(bannerVerdict: .grey), .unknown)
    }

    @MainActor
    func testHealthCheckWritesAppStateVerdict() async {
        let health = FakeHealthService()
        let store = RefreshCenterStoreImpl(
            refreshService: nil, healthService: health, database: nil
        )
        let appState = AppState()
        let viewModel = RefreshCenterViewModel(store: store, appState: appState)
        // 首次未检查：灰色，不假绿。
        XCTAssertEqual(appState.healthVerdict, .unknown)
        XCTAssertNil(viewModel.healthResult)

        health.verdict = .green
        await viewModel.runHealthCheck()
        XCTAssertEqual(appState.healthVerdict, .healthy)
        XCTAssertEqual(viewModel.healthResult?.verdict, .green)

        health.verdict = .red
        await viewModel.runHealthCheck()
        XCTAssertEqual(appState.healthVerdict, .unhealthy)

        // 检查抛错：保留上次结论并发布错误，不伪装成未检查。
        health.error = AppError.network(reason: "probe failed")
        await viewModel.runHealthCheck()
        XCTAssertEqual(appState.healthVerdict, .unhealthy)
        XCTAssertNotNil(viewModel.healthErrorMessage)
    }

    // MARK: 历史批次分组与刷新头

    private func entry(
        _ bundleID: String,
        minutesAgo: Double,
        succeeded: Bool = true,
        method: String? = RefreshMethod.inAppManual.rawValue,
        error: String? = nil
    ) -> RefreshHistoryEntry {
        RefreshHistoryEntry(
            id: UUID().uuidString,
            bundleIdentifier: bundleID,
            date: Date().addingTimeInterval(-minutesAgo * 60),
            succeeded: succeeded,
            errorMessage: error,
            method: method
        )
    }

    func testHistoryBatchGrouping() {
        // 同一分钟同方式归一批；不同分钟或不同方式拆批。
        // base 对齐到分钟中段，避免 -20 秒跨分钟边界（CI 实挂）。
        let base = Date(timeIntervalSince1970: 1_700_000_070)
        func at(_ seconds: TimeInterval, _ id: String, method: String? = "inAppManual",
                succeeded: Bool = true) -> RefreshHistoryEntry {
            RefreshHistoryEntry(
                id: id, bundleIdentifier: id,
                date: base.addingTimeInterval(seconds),
                succeeded: succeeded, errorMessage: nil, method: method
            )
        }
        let entries = [
            at(0, "com.example.c"),
            at(-10, "com.example.b", succeeded: false),
            at(-20, "com.example.a"),
            at(-3600, "com.example.old"),
            at(-3700, "com.example.bg", method: "background"),
        ]
        let batches = RefreshHistoryBatch.group(entries)
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(batches[0].appCount, 3)
        XCTAssertEqual(batches[0].successCount, 2)
        XCTAssertEqual(batches[0].failureCount, 1)
        XCTAssertFalse(batches[0].isSuccess)
        XCTAssertEqual(batches[1].appCount, 1)
        XCTAssertEqual(batches[2].method, "background")
        XCTAssertTrue(RefreshHistoryBatch.group([]).isEmpty)
    }

    func testHistoryHeaderFormatting() {
        let none = RefreshHistoryText.header(entry: nil)
        XCTAssertEqual(none.status, .unknown)
        XCTAssertFalse(none.title.isEmpty)

        let success = RefreshHistoryText.header(entry: entry("com.example.a", minutesAgo: 5))
        XCTAssertEqual(success.status, .success)
        XCTAssertTrue(success.title.contains(RefreshHistoryText.methodLabel(rawValue: "inAppManual")))
        XCTAssertTrue(success.subtitle.contains("com.example.a"))

        let failure = RefreshHistoryText.header(
            entry: entry("com.example.b", minutesAgo: 5, succeeded: false,
                         method: "silentCellular", error: "boom")
        )
        XCTAssertEqual(failure.status, .failure)
        XCTAssertTrue(failure.subtitle.contains("boom"))

        XCTAssertEqual(
            RefreshHistoryText.methodLabel(rawValue: "no-such-method"),
            RefreshHistoryText.methodLabel(rawValue: nil)
        )
    }

    // MARK: 记录详情到期时间（srv 2026-12-10 19:42）

    /// 成功存新 profile 到期、失败存未变的现到期、客人
    /// 成功未知留空；记录行文案有到期才显示。
    func testHistoryEntryExpirationPersistenceAndText() async throws {
        let database = try DatabaseStack(inMemory: true)
        let oldExpiry = Date(timeIntervalSince1970: 1_800_000_000)
        let newExpiry = oldExpiry.addingTimeInterval(7 * 86_400)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.a",
            target: .sideloaded,
            installedAt: Date().addingTimeInterval(-3600),
            profileExpirationDate: oldExpiry
        ))
        // 失败：到期未变，记录存现到期。
        try await database.recordRefreshResult(
            bundleID: "com.example.a", succeeded: false,
            method: .intentCellular, errorMessage: "boom",
            expirationDate: nil, date: Date().addingTimeInterval(-120)
        )
        // 成功：记录存新到期。
        try await database.recordRefreshResult(
            bundleID: "com.example.a", succeeded: true,
            method: .intentWiFi, errorMessage: nil,
            expirationDate: newExpiry, date: Date().addingTimeInterval(-60)
        )
        // 无应用行的客人成功：到期未知，如实留空。
        try await database.recordRefreshResult(
            bundleID: "com.example.guest", succeeded: true,
            method: .inAppManual, errorMessage: nil,
            expirationDate: nil, date: Date()
        )
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.count, 3)
        let guest = try XCTUnwrap(history.first {
            $0.bundleIdentifier == "com.example.guest"
        })
        XCTAssertNil(guest.expirationDate)
        XCTAssertNil(RefreshHistoryText.expirationLine(entry: guest))
        let succeeded = try XCTUnwrap(history.first {
            $0.bundleIdentifier == "com.example.a" && $0.succeeded
        })
        XCTAssertEqual(succeeded.expirationDate, newExpiry)
        XCTAssertEqual(succeeded.method, RefreshMethod.intentWiFi.rawValue)
        let line = try XCTUnwrap(
            RefreshHistoryText.expirationLine(entry: succeeded))
        XCTAssertTrue(line.contains(
            newExpiry.formatted(date: .abbreviated, time: .shortened)))
        let failed = try XCTUnwrap(history.first {
            $0.bundleIdentifier == "com.example.a" && !$0.succeeded
        })
        XCTAssertEqual(failed.expirationDate, oldExpiry)
        XCTAssertEqual(failed.method, RefreshMethod.intentCellular.rawValue)
    }

    // MARK: 历史删除（左划单条 / 清除全部，Store 层）

    @MainActor
    func testStoreDeleteAndClearHistory() async throws {
        let database = try DatabaseStack(inMemory: true)
        for (bundleID, offset) in [("com.example.a", -120.0), ("com.example.b", -60.0)] {
            try await database.recordRefreshResult(
                bundleID: bundleID, succeeded: true, method: .inAppManual,
                errorMessage: nil, expirationDate: nil,
                date: Date().addingTimeInterval(offset)
            )
        }
        let store = RefreshCenterStoreImpl(
            refreshService: nil, healthService: FakeHealthService(), database: database
        )
        await store.reloadHistory()
        XCTAssertEqual(store.history.count, 2)
        XCTAssertEqual(store.historyHeader?.bundleIdentifier, "com.example.b")

        // 左划删最新一条：列表与历史头同步退到剩余最新一条。
        let latest = try XCTUnwrap(store.history.first)
        try await store.deleteHistoryEntry(id: latest.id)
        XCTAssertEqual(store.history.count, 1)
        XCTAssertEqual(store.historyHeader?.bundleIdentifier, "com.example.a")

        // 删不存在的记录：抛错且列表恢复真实状态，不假装成功。
        do {
            try await store.deleteHistoryEntry(id: latest.id)
            XCTFail("deleting a missing entry must throw")
        } catch {
            XCTAssertEqual(store.history.count, 1)
        }

        // 清除全部：列表与历史头清空。
        try await store.clearHistory()
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertNil(store.historyHeader)
    }

    // MARK: 单行内联判定（两大类不支持折叠，始终展开）

    func testSingleRowInlineJudgement() {
        // 两大类重组（2026-12-11）：容器 7 + 侧载 6 子分类，
        // 另有隐藏诊断（解锁后显示）；当前无单行子分类。
        XCTAssertEqual(CategoryDetailKind.allCases.count, 14)
        XCTAssertEqual(
            CategoryDetailKind.containerKinds,
            [.multi, .jit, .silent, .appearance, .keepalive, .storage, .dev]
        )
        XCTAssertEqual(
            CategoryDetailKind.sideloadKinds,
            [.account, .cert, .renew, .connection, .cache, .beta, .diag]
        )
        // 旧杂物筐分类不再存在；旧路由 rawValue 兼容映射。
        for legacy in ["advanced", "tech", "autorefresh"] {
            XCTAssertFalse(
                CategoryDetailKind.allCases.contains { $0.rawValue == legacy }
            )
        }
        XCTAssertEqual(CategoryDetailKind(routeID: "autorefresh"), .renew)
        XCTAssertEqual(CategoryDetailKind(routeID: "tech"), .connection)
        XCTAssertEqual(CategoryDetailKind(routeID: "advanced"), .connection)
        XCTAssertEqual(CategoryDetailKind(routeID: "cert"), .cert)
        XCTAssertNil(CategoryDetailKind(routeID: "nope"))
        for kind in CategoryDetailKind.allCases {
            XCTAssertGreaterThan(kind.settingRowCount, 1, "\(kind) 行数应 > 1")
            XCTAssertFalse(kind.isSingleRowInline, "\(kind) 当前不应内联")
        }
        XCTAssertEqual(CategoryDetailKind.silent.settingRowCount, 2)
        XCTAssertEqual(CategoryDetailKind.multi.settingRowCount, 15)
    }

    // MARK: 版本派生 / 证书横幅

    func testAppVersionTextDerivation() {
        XCTAssertEqual(AppVersionText.make(shortVersion: "1.0", build: "53"), "Version 1.0 (53)")
        XCTAssertEqual(AppVersionText.make(shortVersion: "1.0", build: nil), "Version 1.0")
        XCTAssertEqual(AppVersionText.make(shortVersion: nil, build: "53"), "Version (53)")
        XCTAssertEqual(AppVersionText.make(shortVersion: "", build: " "), "Version —")
        XCTAssertEqual(AppVersionText.make(shortVersion: nil, build: nil), "Version —")
    }

    func testCertBannerState() {
        // 固定基准时刻（年中正午，避开夏令时切换日），保证向上
        // 取整结果与运行日期/时区无关。
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 15
        components.hour = 12
        let now = Calendar.current.date(from: components) ?? Date()
        let day: TimeInterval = 24 * 3600

        // 无数据：隐藏。
        XCTAssertEqual(CertBannerState.make(expiryDate: nil, now: now), .hidden)
        // 刚过期 / 到期时刻正好等于现在：已过期（红色）。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(-60), now: now),
            .expired
        )
        XCTAssertEqual(CertBannerState.make(expiryDate: now, now: now), .expired)
        // 今天内到期（24 小时内）：至少显示 1 天，不误报已过期。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(3600), now: now),
            .warning(daysRemaining: 1)
        )
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(2 * day), now: now),
            .warning(daysRemaining: 2)
        )
        // 正好 3 天：警告（3 天），阈值含边界；2.9 天向上取整
        // 同样显示 3 天，与列表徽章一致。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(3 * day), now: now),
            .warning(daysRemaining: 3)
        )
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(2.9 * day), now: now),
            .warning(daysRemaining: 3)
        )
        // 3 天多 1 分钟向上取整为 4：超过阈值，隐藏（横幅天数
        // 必须与列表一致，不能列表 4 天、横幅 3 天）。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(3 * day + 60), now: now),
            .hidden
        )
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(4 * day - 60), now: now),
            .hidden
        )
        // 正好 4 天起：超过阈值，隐藏。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(4 * day), now: now),
            .hidden
        )
        // P8-004 回归：剩余 349 天不得再警告「请及时续签」。
        XCTAssertEqual(
            CertBannerState.make(expiryDate: now.addingTimeInterval(349 * day), now: now),
            .hidden
        )
    }

    /// 列表 / 自条目天数与 Widget / 横幅同口径（向上取整）：
    /// 刚刷新剩余 6.9 天显示 7（真机回归：旧截断显示 6），
    /// 已过期夹到 0，无到期日为 nil。
    func testListItemDaysRemainingRounding() {
        let day: TimeInterval = 24 * 3600
        func item(_ offset: TimeInterval?) -> InstalledAppListItem {
            InstalledAppListItem(
                id: "com.example.a", name: "A", version: "",
                expirationDate: offset.map { Date().addingTimeInterval($0) },
                isActive: true, target: "sideloaded"
            )
        }
        XCTAssertEqual(item(6.9 * day).daysRemaining, 7)
        XCTAssertEqual(item(0.1 * day).daysRemaining, 1)
        XCTAssertEqual(item(-3600).daysRemaining, 0)
        XCTAssertNil(item(nil).daysRemaining)
    }

    // MARK: 步进卡生命周期

    @MainActor
    func testStepCardLifecycleClearsAfterFinish() async {
        let store = RefreshCenterStoreImpl(
            refreshService: nil, healthService: FakeHealthService(), database: nil
        )
        store.cardClearDelaySeconds = 0.05
        XCTAssertNil(store.stepCard)
        store.beginDownloadCard()
        XCTAssertEqual(store.stepCard?.kind, .download)
        store.advanceStepCard(stage: "downloading")
        XCTAssertEqual(store.stepCard?.currentIndex, 1)
        store.finishDownloadCard(success: true)
        XCTAssertEqual(store.stepCard?.isFinished, true)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(store.stepCard)
    }

    @MainActor
    func testStepCardNewTaskNotClearedByOldTimer() async {
        let store = RefreshCenterStoreImpl(
            refreshService: nil, healthService: FakeHealthService(), database: nil
        )
        store.cardClearDelaySeconds = 0.05
        store.beginDownloadCard()
        store.finishDownloadCard(success: false)
        XCTAssertEqual(store.stepCard?.isFailed, true)
        // 旧卡清除计时未到时新任务建卡：旧计时不得清掉新卡。
        store.beginDownloadCard()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNotNil(store.stepCard)
        XCTAssertEqual(store.stepCard?.isFailed, false)
    }

    // MARK: 刷新管线阶段发射

    func testRefreshPipelineEmitsStages() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.a",
            target: .sideloaded,
            installedAt: Date().addingTimeInterval(-3600),
            profileExpirationDate: Date().addingTimeInterval(24 * 3600)
        ))
        let service = RefreshServiceImpl(
            database: database,
            adapter: FakeAdapter(),
            certificateService: FakeCertificateService(),
            loopbackProvider: FakeLoopbackProvider(),
            toggler: FakeToggler(),
            taskManager: InMemoryTaskManager(),
            guestBundleRoots: [],
            tweakRoots: []
        )
        let recorder = StageRecorder()
        await service.setStageHandler { stage in recorder.record(stage) }
        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.failureCount, 0)
        XCTAssertEqual(
            recorder.stages,
            ["preparing", "mode:directWiFi", "fetchingProfiles", "togglingDataOff",
             "injectingProfiles", "togglingDataOn", "finishing"]
        )
    }

    // MARK: 设置搜索目录（两大类重组，2026-12-11）

    func testSettingsSearchCatalogCoversTaxonomy() {
        let entries = SettingsSearchCatalog.entries
        // 13 子分类 + 诊断各有子分类条目（anchor 为 nil）。
        for kind in CategoryDetailKind.allCases {
            XCTAssertTrue(
                entries.contains {
                    $0.destination == .category(kind) && $0.anchor == nil
                },
                "\(kind) 缺子分类搜索条目"
            )
        }
        // 条目 id 唯一（同页锚点不重复）。
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        // 证书条目全在侧载 › 证书，JIT 条目全在容器 › JIT。
        for key in ["cert.generate.title", "cert.import.title",
                    "cat.account.certificates.reload",
                    "cat.dev.export.cert", "cat.advanced.profiles"] {
            XCTAssertEqual(
                entries.first { $0.titleKey == key }?.destination,
                .category(.cert), key
            )
        }
        for key in ["cat.jit.tool", "cat.advanced.sidejitserver",
                    "cat.dev.ignore.jit", "cat.cert.jitless.diagnose"] {
            XCTAssertEqual(
                entries.first { $0.titleKey == key }?.destination,
                .category(.jit), key
            )
        }
        // 续签通知只出现一次（原用户自定义重复项已删）。
        XCTAssertEqual(
            entries.filter {
                $0.titleKey == "cat.renew.notification.enabled"
            }.count, 1
        )
        // 快捷指令导入四项全在侧载 › 续签 · 刷新。
        for key in ["settings.shortcut.import.title",
                    "settings.shortcut.import.auto",
                    "settings.shortcut.import.turnoff",
                    "settings.shortcut.import.turnon"] {
            XCTAssertEqual(
                entries.first { $0.titleKey == key }?.destination,
                .category(.renew), key
            )
        }
        // 权限四项（通知/面容 ID/本地网络/定位）+ 关于。
        XCTAssertEqual(
            entries.filter { $0.destination == .permission }.count, 4
        )
        XCTAssertTrue(entries.contains { $0.destination == .about })
    }

    func testSettingsSearchMatching() {
        // 纯匹配：忽略大小写/空格/间隔号，中英均可。
        XCTAssertTrue(SettingsSearchCatalog.matches(
            query: "续签刷新", candidates: ["续签 · 刷新"]
        ))
        XCTAssertTrue(SettingsSearchCatalog.matches(
            query: "sidejit", candidates: ["SideJITServer"]
        ))
        XCTAssertTrue(SettingsSearchCatalog.matches(
            query: "证书", candidates: ["Certificates", "证书"]
        ))
        XCTAssertFalse(SettingsSearchCatalog.matches(
            query: "不存在的词", candidates: ["证书", "Certificates"]
        ))
        XCTAssertFalse(SettingsSearchCatalog.matches(
            query: "  ", candidates: ["证书"]
        ))
        // 过滤：空查询无结果；诊断未解锁不出现诊断条目。
        XCTAssertTrue(SettingsSearchCatalog.filter(
            query: "", diagnosticsUnlocked: true
        ).isEmpty)
        let locked = SettingsSearchCatalog.filter(
            query: "诊断", diagnosticsUnlocked: false
        )
        XCTAssertFalse(locked.contains { $0.requiresDiagnostics })
        let unlocked = SettingsSearchCatalog.filter(
            query: "诊断", diagnosticsUnlocked: true
        )
        XCTAssertTrue(unlocked.contains { $0.destination == .category(.diag) })
    }
}

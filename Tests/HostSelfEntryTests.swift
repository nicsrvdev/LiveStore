// HostSelfEntryTests.swift — 宿主自条目（ID 签列表）测试
//
// 覆盖：自条目生成（embedded 描述文件到期日 → 数据库行）、
// 幂等与只进不退同步、停用自愈、列表置顶与菜单过滤、
// 单刷宿主与全部刷新包含宿主（同一管线；宿主扩展模式
// 按内嵌 profile 证据识别：共用主 profile 只取主描述
// 文件不单独注册，单独注册逐个取，无证据保守未知）。
// 设备 / 门户步骤用注入替身测编排；生产路径接真实服务。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class SelfEntryFakeAdapter: SideSignServiceProvider, @unchecked Sendable {
    var expiration = Date().addingTimeInterval(7 * 24 * 3600)
    private(set) var fetchedIdentifiers: [[String]] = []
    private(set) var fetchedTargets: [[ProvisioningProfileFetchTarget]] = []
    private let lock = NSLock()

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
        // 替身镜像管线规划：共用主 profile 的扩展跳过不取，
        // 其余逐个返回（未知模式按已注册复用）。
        let fetched = targets.filter {
            $0.extensionMode != .sharedMainProfile
        }.map(\.bundleIdentifier)
        lock.withLock {
            fetchedIdentifiers.append(fetched)
            fetchedTargets.append(targets)
        }
        return fetched.map {
            FetchedProvisioningProfile(
                bundleIdentifier: $0, data: Data($0.utf8), expirationDate: expiration
            )
        }
    }
}

private final class SelfEntryFakeCertificateService: CertificateService, @unchecked Sendable {
    func listCertificates() async throws -> [CertificateRecord] {
        [CertificateRecord(id: "cert-1", isActive: true)]
    }
    func listSignableCertificates() async throws -> [CertificateRecord] { try await listCertificates() }
    func certificateStatus(certificateID: String) async throws -> CertificateStatus {
        CertificateStatus(isValid: true, serialNumber: certificateID, teamIdentifier: nil,
                          expiryDate: nil, daysRemaining: nil, reason: nil)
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

private final class SelfEntryFakeLoopbackProvider: LoopbackProvider, @unchecked Sendable {
    let identifier = "fake"
    var loopbackEndpoint = LoopbackEndpoint.default
    var overridePeerIP: String?
    var excludedPeerIPs: [String] = []
    private(set) var injectedCount = 0
    private let lock = NSLock()

    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { .connected }
    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        lock.withLock { injectedCount += 1 }
        return DeviceResponse(isSuccess: true)
    }
    func isLoopbackReady(timeout: TimeInterval) async -> Bool { true }
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws { loopbackEndpoint = endpoint }
}

private final class SelfEntryFakeToggler: CellularDataToggling, @unchecked Sendable {
    var hasActiveWorkflowSession: Bool { false }
    func environment() async -> RefreshEnvironment {
        RefreshEnvironment(isWiFiSatisfied: true)
    }
    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool { false }
    func turnOnDataIfNeeded() async {}
    func restoreDataIfLeftOff() async {}
}

// MARK: - 测试

final class HostSelfEntryTests: XCTestCase {

    /// 默认宿主描述：扩展内嵌 profile 与主相同，即侧载时
    /// 选了 Keep App Extensions（共用主 profile）。
    /// `extensionProfileID` 传扩展自身 ID 模拟单独注册，
    /// 传 nil 模拟扩展无内嵌 profile（证据缺失）。
    private func hostDescriptor(
        expiresInDays: Double = 364,
        extensionProfileID: String? = "com.livestore.app"
    ) -> HostAppDescriptor {
        HostAppDescriptor(
            bundleIdentifier: "com.livestore.app",
            name: "LiveStore",
            version: "1.0",
            profileExpirationDate: Date().addingTimeInterval(expiresInDays * 24 * 3600),
            extensionBundleIdentifiers: ["com.livestore.app.widget"],
            profileBundleIdentifier: "com.livestore.app",
            extensionProfileBundleIdentifiers: extensionProfileID.map {
                ["com.livestore.app.widget": $0]
            } ?? [:]
        )
    }

    private func makeService(
        database: DatabaseStack,
        adapter: SelfEntryFakeAdapter,
        provider: SelfEntryFakeLoopbackProvider,
        descriptor: HostAppDescriptor?
    ) -> RefreshServiceImpl {
        RefreshServiceImpl(
            database: database,
            adapter: adapter,
            certificateService: SelfEntryFakeCertificateService(),
            loopbackProvider: provider,
            toggler: SelfEntryFakeToggler(),
            taskManager: InMemoryTaskManager(),
            guestBundleRoots: [],
            tweakRoots: [],
            hostDescriptorProvider: { descriptor }
        )
    }

    // MARK: 生成 / 同步

    func testEnsureRecordCreatesSideloadedHostRow() async throws {
        let database = try DatabaseStack(inMemory: true)
        let descriptor = hostDescriptor()
        let record = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: descriptor
        )
        XCTAssertEqual(record?.bundleIdentifier, "com.livestore.app")
        XCTAssertEqual(record?.name, "LiveStore")
        XCTAssertEqual(record?.target, "sideloaded")
        XCTAssertEqual(record?.isActive, true)
        XCTAssertEqual(
            record?.expirationDate?.timeIntervalSince1970 ?? 0,
            descriptor.profileExpirationDate?.timeIntervalSince1970 ?? -1,
            accuracy: 1
        )
        XCTAssertEqual(
            record?.extensionBundleIdentifiers, ["com.livestore.app.widget"]
        )
        // 进活动侧载列表（全部刷新 / ID 签列表数据源）。
        let active = try await database.activeSideloadedApps()
        XCTAssertEqual(active.map(\.bundleIdentifier), ["com.livestore.app"])
    }

    func testEnsureRecordIsIdempotentAndNeverRegressesExpiry() async throws {
        let database = try DatabaseStack(inMemory: true)
        let descriptor = hostDescriptor(expiresInDays: 2)
        _ = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: descriptor
        )
        // 模拟自刷新成功：数据库过期日被推进到 7 天后，
        // embedded 仍是安装时的 2 天——再次 ensure 不许回退。
        let refreshedExpiry = Date().addingTimeInterval(7 * 24 * 3600)
        try await database.recordRefreshResult(
            bundleID: "com.livestore.app", succeeded: true,
            method: .inAppManual, errorMessage: nil,
            expirationDate: refreshedExpiry, date: Date()
        )
        let record = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: descriptor
        )
        XCTAssertEqual(
            record?.expirationDate?.timeIntervalSince1970 ?? 0,
            refreshedExpiry.timeIntervalSince1970, accuracy: 1
        )
        let all = try await database.allInstalledApps()
        XCTAssertEqual(all.count, 1, "重复 ensure 不产生重复行")
    }

    func testEnsureRecordSyncsNewerEmbeddedAndReactivates() async throws {
        let database = try DatabaseStack(inMemory: true)
        _ = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: hostDescriptor(expiresInDays: 2)
        )
        _ = try await database.setAppActive(
            bundleID: "com.livestore.app", active: false
        )
        // 重装 / 更新宿主后 embedded 更新：同步过期日并重新启用。
        let updated = hostDescriptor(expiresInDays: 364)
        let record = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: updated
        )
        XCTAssertEqual(record?.isActive, true)
        XCTAssertEqual(
            record?.expirationDate?.timeIntervalSince1970 ?? 0,
            updated.profileExpirationDate?.timeIntervalSince1970 ?? -1,
            accuracy: 1
        )
    }

    func testEnsureRecordWithoutDescriptorIsNil() async throws {
        let database = try DatabaseStack(inMemory: true)
        let record = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: nil
        )
        XCTAssertNil(record)
        let all = try await database.allInstalledApps()
        XCTAssertTrue(all.isEmpty)
    }

    func testShouldSyncExpirationMatrix() {
        let now = Date()
        let later = now.addingTimeInterval(3600)
        XCTAssertTrue(HostSelfEntry.shouldSyncExpiration(existing: nil, embedded: later))
        XCTAssertTrue(HostSelfEntry.shouldSyncExpiration(existing: now, embedded: later))
        XCTAssertFalse(HostSelfEntry.shouldSyncExpiration(existing: later, embedded: now))
        XCTAssertFalse(HostSelfEntry.shouldSyncExpiration(existing: now, embedded: now))
        XCTAssertFalse(HostSelfEntry.shouldSyncExpiration(existing: now, embedded: nil))
        XCTAssertFalse(HostSelfEntry.shouldSyncExpiration(existing: nil, embedded: nil))
    }

    /// 回归（剩余天数按描述文件算）：宿主记录若被旧版
    /// 安装管线误存证书到期日（约 364 天），而 embedded
    /// 描述文件有效期只有约 7 天，ensure 必须纠正回
    /// embedded 过期日；自刷新推进的过期日（在有效期
    /// 窗口内）则只进不退、不被纠正误伤。
    func testEnsureRecordCorrectsStoredCertificateExpiry() async throws {
        let database = try DatabaseStack(inMemory: true)
        // 误存：记录过期日为证书到期（364 天后）。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.livestore.app",
            target: .sideloaded,
            installedAt: Date(),
            profileExpirationDate: Date().addingTimeInterval(364 * 24 * 3600),
            appName: "LiveStore",
            appVersion: "1.0"
        ))
        // embedded：免费账号描述文件，创建于现在、
        // 7 天后过期（有效期约 7 天）。
        let embeddedExpiry = Date().addingTimeInterval(7 * 24 * 3600)
        let descriptor = HostAppDescriptor(
            bundleIdentifier: "com.livestore.app",
            name: "LiveStore",
            version: "1.0",
            profileExpirationDate: embeddedExpiry,
            profileCreationDate: Date(),
            extensionBundleIdentifiers: ["com.livestore.app.widget"]
        )
        let corrected = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: descriptor
        )
        XCTAssertEqual(
            corrected?.expirationDate?.timeIntervalSince1970 ?? 0,
            embeddedExpiry.timeIntervalSince1970, accuracy: 1
        )

        // 自刷新推进：新描述文件把过期日推到 7 天后
        // （embedded 仍是旧的、2 天后过期，有效期 7 天），
        // ensure 不许回退到 embedded。
        let refreshedExpiry = Date().addingTimeInterval(7 * 24 * 3600)
        try await database.recordRefreshResult(
            bundleID: "com.livestore.app", succeeded: true,
            method: .inAppManual, errorMessage: nil,
            expirationDate: refreshedExpiry, date: Date()
        )
        let staleEmbedded = HostAppDescriptor(
            bundleIdentifier: "com.livestore.app",
            name: "LiveStore",
            version: "1.0",
            profileExpirationDate: Date().addingTimeInterval(2 * 24 * 3600),
            profileCreationDate: Date().addingTimeInterval(-5 * 24 * 3600),
            extensionBundleIdentifiers: ["com.livestore.app.widget"]
        )
        let kept = try await HostSelfEntry.ensureRecord(
            database: database, descriptor: staleEmbedded
        )
        XCTAssertEqual(
            kept?.expirationDate?.timeIntervalSince1970 ?? 0,
            refreshedExpiry.timeIntervalSince1970, accuracy: 1
        )
    }

    // MARK: bundle 实读

    func testCurrentDescriptorReadsBundleProfileAndExtensions() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("host-entry-\(UUID().uuidString).app", isDirectory: true)
        let plugIns = root.appendingPathComponent("PlugIns", isDirectory: true)
        let appex = plugIns.appendingPathComponent("Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let expiry = Date().addingTimeInterval(364 * 24 * 3600)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.livestore.app",
            "CFBundleName": "LiveStore",
            "CFBundleDisplayName": "LiveStore",
            "CFBundleShortVersionString": "1.0",
            "CFBundlePackageType": "APPL",
        ]
        try (info as NSDictionary).write(
            to: root.appendingPathComponent("Info.plist")
        )
        let profile: [String: Any] = [
            "UUID": "00000000-0000-0000-0000-000000000001",
            "Name": "iOS Team Provisioning Profile: com.livestore.app",
            "ExpirationDate": expiry,
            "Entitlements": [
                "application-identifier": "TEAMID1234.com.livestore.app"
            ],
        ]
        let profileData = try PropertyListSerialization.data(
            fromPropertyList: profile, format: .xml, options: 0
        )
        try profileData.write(
            to: root.appendingPathComponent("embedded.mobileprovision")
        )
        let appexInfo: [String: Any] = [
            "CFBundleIdentifier": "com.livestore.app.widget",
            "CFBundlePackageType": "XPC!",
        ]
        try (appexInfo as NSDictionary).write(
            to: appex.appendingPathComponent("Info.plist")
        )
        // 扩展内嵌与主相同的 profile：共用主 profile 证据。
        try profileData.write(
            to: appex.appendingPathComponent("embedded.mobileprovision")
        )

        let bundle = try XCTUnwrap(Bundle(path: root.path))
        let descriptor = try XCTUnwrap(
            HostSelfEntry.currentDescriptor(bundle: bundle)
        )
        XCTAssertEqual(descriptor.bundleIdentifier, "com.livestore.app")
        XCTAssertEqual(descriptor.name, "LiveStore")
        XCTAssertEqual(descriptor.version, "1.0")
        XCTAssertEqual(
            descriptor.profileExpirationDate?.timeIntervalSince1970 ?? 0,
            expiry.timeIntervalSince1970, accuracy: 1
        )
        XCTAssertEqual(
            descriptor.extensionBundleIdentifiers, ["com.livestore.app.widget"]
        )
        XCTAssertEqual(
            descriptor.profileBundleIdentifier, "com.livestore.app"
        )
        XCTAssertEqual(
            descriptor.extensionProfileBundleIdentifiers,
            ["com.livestore.app.widget": "com.livestore.app"]
        )
    }

    // MARK: 列表生成 / 过滤

    @MainActor
    func testLoadAppsShowsHostFirstWithDaysRemaining() async throws {
        let database = try DatabaseStack(inMemory: true)
        // 名称序在宿主之前的普通侧载应用，验证置顶而非名称序。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.aaa",
            target: .sideloaded,
            installedAt: Date(),
            profileExpirationDate: Date().addingTimeInterval(364 * 24 * 3600),
            appName: "AAA",
            appVersion: "2.0"
        ))
        // 364.5 天：剩余天数向上取整显示 365（加载耗时不影响，
        // 仍在 (364, 365] 区间内）。
        let descriptor = hostDescriptor(expiresInDays: 364.5)
        let viewModel = MyAppsViewModel(hostDescriptorProvider: { descriptor })
        await viewModel.loadApps(database: database)
        XCTAssertEqual(
            viewModel.signedApps.map(\.id),
            ["com.livestore.app", "com.example.aaa"]
        )
        let host = try XCTUnwrap(viewModel.signedApps.first)
        XCTAssertEqual(host.name, "LiveStore")
        XCTAssertEqual(host.daysRemaining, 365)
        XCTAssertTrue(host.isActive)
        XCTAssertTrue(viewModel.isHostApp(host))
    }

    func testHostMenuRefreshAndImportUpdate() {
        // 宿主行：刷新 + 导入更新（srv 2026-12-12 长按选包
        // 自更新）；安装服务未接线时只有刷新。
        XCTAssertEqual(
            MyAppsViewModel.menuActions(
                isHost: true, isHidden: false, isActive: true,
                canRefresh: true, canModify: true,
                canImportUpdate: true
            ),
            [.refresh, .importUpdate]
        )
        XCTAssertEqual(
            MyAppsViewModel.menuActions(
                isHost: true, isHidden: false, isActive: true,
                canRefresh: true, canModify: true
            ),
            [.refresh]
        )
        XCTAssertEqual(
            MyAppsViewModel.menuActions(
                isHost: false, isHidden: false, isActive: true,
                canRefresh: true, canModify: true
            ),
            [.refresh, .info, .deactivate, .deleteRecord]
        )
    }

    @MainActor
    func testHostCannotBeDeactivatedOrDeleted() async throws {
        let database = try DatabaseStack(inMemory: true)
        let descriptor = hostDescriptor()
        let viewModel = MyAppsViewModel(hostDescriptorProvider: { descriptor })
        await viewModel.loadApps(database: database)
        let host = try XCTUnwrap(viewModel.signedApps.first)
        await viewModel.setActive(host, active: false, database: database)
        await viewModel.deleteRecord(host, database: database)
        let record = try await database.installedAppRecord(
            bundleID: "com.livestore.app"
        )
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.isActive, true)
    }

    func testPinningHostFirst() {
        func item(_ id: String) -> InstalledAppListItem {
            InstalledAppListItem(
                id: id, name: id, version: "", expirationDate: nil,
                isActive: true, target: "sideloaded"
            )
        }
        let apps = [item("a"), item("host"), item("b")]
        XCTAssertEqual(
            MyAppsViewModel.pinningHostFirst(apps, hostBundleID: "host").map(\.id),
            ["host", "a", "b"]
        )
        XCTAssertEqual(
            MyAppsViewModel.pinningHostFirst(apps, hostBundleID: nil).map(\.id),
            ["a", "host", "b"]
        )
        XCTAssertEqual(
            MyAppsViewModel.pinningHostFirst(apps, hostBundleID: "missing").map(\.id),
            ["a", "host", "b"]
        )
    }

    // MARK: 刷新管线

    func testRefreshHostWithoutPriorRecordUsesSideloadedPipeline() async throws {
        let database = try DatabaseStack(inMemory: true)
        let adapter = SelfEntryFakeAdapter()
        let provider = SelfEntryFakeLoopbackProvider()
        let service = makeService(
            database: database, adapter: adapter, provider: provider,
            descriptor: hostDescriptor(expiresInDays: 2)
        )
        // 无预置记录：此前误走客人路径报「应用未找到」。
        let result = try await service.refresh(bundleID: "com.livestore.app")
        XCTAssertTrue(result.isSuccess)
        // 替身过期日为创建时 +7 天，刷新完成时剩余 6.x 天，
        // 向上取整回 7（真机回归：旧截断口径显示 6）。
        XCTAssertEqual(result.daysRemaining, 7)
        // 宿主扩展与主 App 共用主 profile（Keep App
        // Extensions 语义）：只取、只注入主描述文件，
        // 不为扩展单独注册 App ID 占名额。
        XCTAssertEqual(
            adapter.fetchedIdentifiers,
            [["com.livestore.app"]]
        )
        XCTAssertEqual(provider.injectedCount, 1)
        // 自条目落盘且过期日推进。
        let record = try await database.installedAppRecord(
            bundleID: "com.livestore.app"
        )
        XCTAssertGreaterThan(
            record?.expirationDate ?? .distantPast,
            Date().addingTimeInterval(6 * 24 * 3600)
        )
        let history = try await database.refreshHistory()
        XCTAssertEqual(history.first?.bundleIdentifier, "com.livestore.app")
        XCTAssertEqual(history.first?.succeeded, true)
    }

    func testRefreshAllIncludesHost() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.a",
            target: .sideloaded,
            installedAt: Date(),
            profileExpirationDate: Date().addingTimeInterval(24 * 3600),
            appName: "A"
        ))
        let adapter = SelfEntryFakeAdapter()
        let provider = SelfEntryFakeLoopbackProvider()
        let service = makeService(
            database: database, adapter: adapter, provider: provider,
            descriptor: hostDescriptor(expiresInDays: 364)
        )
        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.successCount, 2)
        XCTAssertEqual(summary.failureCount, 0)
        XCTAssertEqual(
            Set(summary.results.map(\.bundleIdentifier)),
            ["com.example.a", "com.livestore.app"]
        )
        // 宿主只取主 profile（扩展共用，不单独注册）；
        // 普通应用照旧取自身。
        XCTAssertTrue(adapter.fetchedIdentifiers.contains(
            ["com.livestore.app"]
        ))
        XCTAssertFalse(adapter.fetchedIdentifiers.contains(
            ["com.livestore.app", "com.livestore.app.widget"]
        ))
    }

    /// 取描述文件目标：宿主按内嵌证据识别模式——共用
    /// 主 profile 扩展记 shared（管线跳过不注册）、单独
    /// 注册记 separate（逐个取）、无证据记 unknown
    /// （管线只复用已注册）；普通侧载应用包不在本地，
    /// 扩展一律 unknown；无宿主描述同普通应用。
    func testProfileFetchTargetsByExtensionModeEvidence() {
        func record(_ id: String, extensions: [String]) -> InstalledAppRecord {
            InstalledAppRecord(
                bundleIdentifier: id, name: id, target: "sideloaded",
                isActive: true, expirationDate: nil, refreshedDate: Date(),
                extensionBundleIdentifiers: extensions
            )
        }
        let hostRecord = record(
            "com.livestore.app",
            extensions: ["com.livestore.app.widget"]
        )
        XCTAssertEqual(
            HostSelfEntry.profileFetchTargets(
                record: hostRecord, descriptor: hostDescriptor()
            ),
            [
                .mainApp("com.livestore.app"),
                .appExtension(
                    "com.livestore.app.widget", mode: .sharedMainProfile
                ),
            ]
        )
        XCTAssertEqual(
            HostSelfEntry.profileFetchTargets(
                record: hostRecord,
                descriptor: hostDescriptor(
                    extensionProfileID: "com.livestore.app.widget"
                )
            ),
            [
                .mainApp("com.livestore.app"),
                .appExtension(
                    "com.livestore.app.widget", mode: .separate
                ),
            ]
        )
        XCTAssertEqual(
            HostSelfEntry.profileFetchTargets(
                record: hostRecord,
                descriptor: hostDescriptor(extensionProfileID: nil)
            ),
            [
                .mainApp("com.livestore.app"),
                .appExtension(
                    "com.livestore.app.widget", mode: .unknown
                ),
            ]
        )
        XCTAssertEqual(
            HostSelfEntry.profileFetchTargets(
                record: record(
                    "com.example.a",
                    extensions: ["com.example.a.widget"]
                ),
                descriptor: hostDescriptor()
            ),
            [
                .mainApp("com.example.a"),
                .appExtension("com.example.a.widget", mode: .unknown),
            ]
        )
        XCTAssertEqual(
            HostSelfEntry.profileFetchTargets(
                record: hostRecord, descriptor: nil
            ),
            [
                .mainApp("com.livestore.app"),
                .appExtension(
                    "com.livestore.app.widget", mode: .unknown
                ),
            ]
        )
    }

    /// 宿主单独注册模式刷新：主 + 扩展逐个取描述文件
    /// 并注入（与共用模式只取主相对照）。
    func testRefreshHostSeparateExtensionModeFetchesExtensionProfile() async throws {
        let database = try DatabaseStack(inMemory: true)
        let adapter = SelfEntryFakeAdapter()
        let provider = SelfEntryFakeLoopbackProvider()
        let service = makeService(
            database: database, adapter: adapter, provider: provider,
            descriptor: hostDescriptor(
                expiresInDays: 2,
                extensionProfileID: "com.livestore.app.widget"
            )
        )
        let result = try await service.refresh(bundleID: "com.livestore.app")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(
            adapter.fetchedTargets,
            [[
                .mainApp("com.livestore.app"),
                .appExtension(
                    "com.livestore.app.widget", mode: .separate
                ),
            ]]
        )
        XCTAssertEqual(
            adapter.fetchedIdentifiers,
            [["com.livestore.app", "com.livestore.app.widget"]]
        )
        XCTAssertEqual(provider.injectedCount, 2)
    }

    func testRefreshAllHostOnlyWhenNoOtherApps() async throws {
        let database = try DatabaseStack(inMemory: true)
        let adapter = SelfEntryFakeAdapter()
        let provider = SelfEntryFakeLoopbackProvider()
        let service = makeService(
            database: database, adapter: adapter, provider: provider,
            descriptor: hostDescriptor()
        )
        let summary = try await service.refreshAll()
        XCTAssertEqual(summary.results.map(\.bundleIdentifier), ["com.livestore.app"])
        XCTAssertEqual(summary.failureCount, 0)
    }
}

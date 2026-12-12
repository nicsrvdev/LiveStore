// Phase7Wave3Tests.swift — LiveStore Phase 7 Wave 3 测试
//
// 覆盖：P8-050 侧载门控（健康红 / 免费帐户 3 上限 / 付费不限）、
// hidden 过滤与计数、数据库显隐 / 停用 / 删除记录与图标落盘、
// 长按菜单动作可用性、
// 客人 bundle 图标 / plist 显隐同步 / 删除、安装真取消
//（阶段检查点中止、任务记 cancelled、不落盘记录）。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class SlowIPAService: IPAService, @unchecked Sendable {
    func parseIPA(at ipaURL: URL) async throws -> IPAMetadata {
        // 慢解析：给取消留出窗口，检查点在 parse 之后。
        try await Task.sleep(nanoseconds: 600_000_000)
        return IPAMetadata(bundleIdentifier: "com.example.slow", displayName: "Slow", version: "1.0")
    }
    func parseAppBundle(at appURL: URL) async throws -> IPAMetadata {
        IPAMetadata(bundleIdentifier: "com.example.slow")
    }
    func createIPA(from appURL: URL) async throws -> URL { appURL }
    func exportSignedIPA(bundleID: String) async throws -> URL {
        throw AppError.runtime(reason: "n/a")
    }
}

private final class UnusedSigningEngine: SigningEngine, @unchecked Sendable {
    func signIPA(input: URL, options: SigningOptions) async throws -> URL { input }
    func validateCertificate() async throws -> CertificateStatus {
        throw AppError.signing(reason: "n/a")
    }
    func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateStatus {
        throw AppError.signing(reason: "n/a")
    }
    func refreshApplication(bundleID: String) async throws -> RefreshResult {
        throw AppError.runtime(reason: "n/a")
    }
}

private final class UnusedCertificateService: CertificateService, @unchecked Sendable {
    func listCertificates() async throws -> [CertificateRecord] { [] }
    func listSignableCertificates() async throws -> [CertificateRecord] { [] }
    func certificateStatus(certificateID: String) async throws -> CertificateStatus {
        throw AppError.signing(reason: "n/a")
    }
    func nextCertificateExpiry() async throws -> Date? { nil }
    func generateCertificate() async throws -> CertificateRecord {
        throw AppError.signing(reason: "n/a")
    }
    func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateRecord {
        throw AppError.signing(reason: "n/a")
    }
    func exportCertificate(certificateID: String) async throws -> URL {
        throw AppError.signing(reason: "n/a")
    }
    func deleteCertificate(certificateID: String) async throws {}
    func setActiveCertificate(certificateID: String) async throws {}
    func revokeCertificate(certificateID: String) async throws {}
}

// MARK: - 测试

final class Phase7Wave3Tests: XCTestCase {

    private var tempDirs: [URL] = []
    private var suiteNames: [String] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-wave3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeConfiguration() -> Configuration {
        let name = "livestore-wave3-\(UUID().uuidString)"
        suiteNames.append(name)
        return Configuration(
            standard: UserDefaults(suiteName: name)!,
            appGroup: nil
        )
    }

    private func seedSideloaded(_ database: DatabaseStack, count: Int) async throws {
        for index in 0..<count {
            try await database.recordInstallation(InstallationRecord(
                taskIdentifier: UUID().uuidString,
                bundleIdentifier: "com.example.side\(index)",
                target: .sideloaded,
                installedAt: Date()
            ))
        }
    }

    // MARK: P8-050 侧载门控

    /// 门控矩阵：健康红一律锁住；健康非红时免费/未知帐户
    /// <3 放行、≥3 锁住（上限）；付费帐户不限；计数未知
    /// （无数据库）时放行，只剩健康检查兜底。
    func testSideloadGateMatrix() async throws {
        // 健康红：无论帐户类型与计数都锁住。
        for isFree in [true, false, nil] {
            for count in [0, 3] {
                let configuration = makeConfiguration()
                configuration.accountTeamIsFree = isFree
                let database = try DatabaseStack(inMemory: true)
                try await seedSideloaded(database, count: count)
                let resolver = InstallTargetResolver(
                    configuration: configuration, database: database
                )
                let gate = await resolver.sideloadGate(healthVerdict: .unhealthy)
                XCTAssertEqual(
                    gate,
                    SideloadGate(allowed: false, reason: .healthRed),
                    "isFree=\(String(describing: isFree)) count=\(count)"
                )
            }
        }
        // 健康非红 + 免费 / 未知（nil 保守按免费）：
        // <3 放行，≥3 锁住。
        for isFree in [true, nil] {
            for count in [0, 1, 2] {
                let configuration = makeConfiguration()
                configuration.accountTeamIsFree = isFree
                let database = try DatabaseStack(inMemory: true)
                try await seedSideloaded(database, count: count)
                let resolver = InstallTargetResolver(
                    configuration: configuration, database: database
                )
                for verdict in [HealthVerdict.healthy, .degraded, .unknown] {
                    let gate = await resolver.sideloadGate(healthVerdict: verdict)
                    XCTAssertEqual(
                        gate,
                        SideloadGate(allowed: true),
                        "isFree=\(String(describing: isFree)) count=\(count) verdict=\(verdict)"
                    )
                }
            }
            for count in [3, 4, 10] {
                let configuration = makeConfiguration()
                configuration.accountTeamIsFree = isFree
                let database = try DatabaseStack(inMemory: true)
                try await seedSideloaded(database, count: count)
                let resolver = InstallTargetResolver(
                    configuration: configuration, database: database
                )
                let gate = await resolver.sideloadGate(healthVerdict: .healthy)
                XCTAssertEqual(
                    gate,
                    SideloadGate(allowed: false, reason: .limitReached),
                    "isFree=\(String(describing: isFree)) count=\(count)"
                )
            }
        }
        // 付费（P8-046）：无 3 个上限，健康非红时始终放行。
        for count in [0, 3, 10] {
            let configuration = makeConfiguration()
            configuration.accountTeamIsFree = false
            let database = try DatabaseStack(inMemory: true)
            try await seedSideloaded(database, count: count)
            let resolver = InstallTargetResolver(
                configuration: configuration, database: database
            )
            let gate = await resolver.sideloadGate(healthVerdict: .healthy)
            XCTAssertEqual(
                gate,
                SideloadGate(allowed: true),
                "paid count=\(count)"
            )
        }
        // 计数未知（无数据库）：放行，只剩健康检查兜底。
        let configuration = makeConfiguration()
        let noDatabaseResolver = InstallTargetResolver(
            configuration: configuration, database: nil
        )
        var gate = await noDatabaseResolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: true)
        )
        gate = await noDatabaseResolver.sideloadGate(healthVerdict: .unhealthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: false, reason: .healthRed)
        )
    }

    /// 门控跟随计数与帐户类型实时变化：2 个放行，补到 3 个
    /// 锁住；停用一个回到 <3 恢复放行；付费帐户 3 个也不锁，
    /// 改回免费重新锁住。
    func testSideloadGateFollowsCountChanges() async throws {
        let configuration = makeConfiguration()
        let database = try DatabaseStack(inMemory: true)
        let resolver = InstallTargetResolver(
            configuration: configuration, database: database
        )
        // 默认未知帐户 + 0 个侧载 → 放行。
        XCTAssertNil(configuration.accountTeamIsFree)
        var gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: true)
        )
        // 2 个仍放行，3 个锁住（上限）。
        try await seedSideloaded(database, count: 2)
        gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: true)
        )
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.side.extra",
            target: .sideloaded,
            installedAt: Date()
        ))
        gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: false, reason: .limitReached)
        )
        // 停用一个后回到 <3 恢复放行。
        _ = try await database.setAppActive(
            bundleID: "com.example.side.extra", active: false
        )
        gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: true)
        )
        // 付费帐户（P8-046）：3 个侧载也不锁；改回免费重新锁住。
        configuration.accountTeamIsFree = false
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.side.paid",
            target: .sideloaded,
            installedAt: Date()
        ))
        gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: true)
        )
        configuration.accountTeamIsFree = true
        gate = await resolver.sideloadGate(healthVerdict: .healthy)
        XCTAssertEqual(
            gate,
            SideloadGate(allowed: false, reason: .limitReached)
        )
    }

    func testHomePreferencesPersist() {
        let configuration = makeConfiguration()
        XCTAssertEqual(configuration.homeAppLayout, "list")
        XCTAssertEqual(configuration.homeIconGridColumns, 5)
        XCTAssertEqual(configuration.homeIconGridScale, 1.0, accuracy: 0.001)
        XCTAssertTrue(configuration.homeSortAscending)
        XCTAssertFalse(configuration.homeHiddenAppsHintDismissed)
        XCTAssertTrue(configuration.showCertificateExpiryBanner)
        configuration.homeAppLayout = "grid"
        configuration.homeIconGridColumns = 6
        configuration.homeIconGridScale = 0.9
        configuration.homeSortAscending = false
        configuration.homeHiddenAppsHintDismissed = true
        configuration.showCertificateExpiryBanner = false
        XCTAssertEqual(configuration.homeAppLayout, "grid")
        XCTAssertEqual(configuration.homeIconGridColumns, 6)
        XCTAssertEqual(configuration.homeIconGridScale, 0.9, accuracy: 0.001)
        XCTAssertFalse(configuration.homeSortAscending)
        XCTAssertTrue(configuration.homeHiddenAppsHintDismissed)
        XCTAssertFalse(configuration.showCertificateExpiryBanner)
    }

    /// srv UI 清单 5/6：布局三选（含 LC 式图标网格）与
    /// 名称升 / 降序经合并菜单设置后持久化，旧值兼容，
    /// 未知布局值回退列表。
    func testHomeArrangeMenuLayoutAndSortPersist() {
        let configuration = makeConfiguration()
        // 默认列表 + 升序。
        var viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.layout, .list)
        XCTAssertTrue(viewModel.sortAscending)
        // 图标网格选择落盘，重进首页仍为图标网格。
        viewModel.setLayout(.icons)
        XCTAssertEqual(configuration.homeAppLayout, "icons")
        viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.layout, .icons)
        // 卡片网格 / 列表旧值仍可读。
        viewModel.setLayout(.grid)
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).layout, .grid
        )
        viewModel.setLayout(.list)
        XCTAssertEqual(configuration.homeAppLayout, "list")
        // 未知值回退列表，不崩。
        configuration.homeAppLayout = "bogus"
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).layout, .list
        )
        // 降序选择落盘。
        viewModel.setSortAscending(false)
        XCTAssertFalse(configuration.homeSortAscending)
        XCTAssertFalse(
            HomeViewModel(configuration: configuration).sortAscending
        )
    }

    /// srv 2026-12-10：客人应用图标尺寸大 / 中 / 小三档
    /// 经布局菜单设置后持久化；默认中档即原有尺寸
    /// （52pt / 卡片两列 / 图标五列），大档图标更大列更少、
    /// 小档反之，未知值回退中档。
    func testHomeIconSizeTiersPersistAndAdaptGrid() {
        let configuration = makeConfiguration()
        XCTAssertEqual(configuration.homeIconSize, "medium")
        var viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconSize, .medium)
        // 中档度量与改版前一致，默认视觉不变。
        XCTAssertEqual(AppCard.IconSize.medium.fixedIconSide, 52)
        XCTAssertEqual(AppCard.IconSize.medium.cardColumnCount, 2)
        XCTAssertEqual(AppCard.IconSize.medium.iconsColumnCount, 5)
        // 大 / 小档选择落盘，重进首页仍为所选档位。
        viewModel.setIconSize(.large)
        XCTAssertEqual(configuration.homeIconSize, "large")
        viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconSize, .large)
        viewModel.setIconSize(.small)
        XCTAssertEqual(configuration.homeIconSize, "small")
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconSize, .small
        )
        // 未知值回退中档，不崩。
        configuration.homeIconSize = "bogus"
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconSize, .medium
        )
        // 图标边长与字号随档位单调缩放，网格列数反向适配：
        // 大档列最少、小档列最多（卡片与图标网格同口径）。
        let tiers: [AppCard.IconSize] = [.small, .medium, .large]
        for (smaller, bigger) in zip(tiers, tiers.dropFirst()) {
            XCTAssertLessThan(
                smaller.fixedIconSide, bigger.fixedIconSide
            )
            XCTAssertLessThan(
                smaller.nameFontSize, bigger.nameFontSize
            )
            XCTAssertGreaterThan(
                smaller.cardColumnCount, bigger.cardColumnCount
            )
            XCTAssertGreaterThan(
                smaller.iconsColumnCount, bigger.iconsColumnCount
            )
        }
        // 持久化值往返一致。
        for tier in AppCard.IconSize.allCases {
            XCTAssertEqual(
                AppCard.IconSize(storageValue: tier.storageValue), tier
            )
        }
    }

    /// P8-063：图标网格列数默认 5 列、经布局菜单设置后
    /// 持久化（3–7，越界钳制）；列数与图标尺寸档位解耦，
    /// 档位派生列数（中档 5）保留不变；两个图标网格都读
    /// viewModel.iconGridColumns（普通 / 隐藏区各一）。
    func testHomeIconGridColumnsDefaultPersistAndClamp() {
        let configuration = makeConfiguration()
        XCTAssertEqual(configuration.homeIconGridColumns, 5)
        var viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconGridColumns, 5)
        // 3 列 / 7 列选择落盘，重进首页仍为所选列数。
        viewModel.setIconGridColumns(3)
        XCTAssertEqual(configuration.homeIconGridColumns, 3)
        viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconGridColumns, 3)
        viewModel.setIconGridColumns(7)
        XCTAssertEqual(configuration.homeIconGridColumns, 7)
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconGridColumns, 7
        )
        // 越界设置钳制到最近档，不崩。
        viewModel.setIconGridColumns(2)
        XCTAssertEqual(viewModel.iconGridColumns, 3)
        XCTAssertEqual(configuration.homeIconGridColumns, 3)
        viewModel.setIconGridColumns(9)
        XCTAssertEqual(viewModel.iconGridColumns, 7)
        XCTAssertEqual(configuration.homeIconGridColumns, 7)
        // 越界旧值读回退默认 5 列（与未知图标尺寸回退
        // 中档同口径），不崩。
        configuration.homeIconGridColumns = 0
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconGridColumns, 5
        )
        configuration.homeIconGridColumns = 9
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconGridColumns, 5
        )
        // 列数与尺寸档位互不影响：改列数不改档位派生值，
        // 改档位不改列数。
        viewModel.setIconGridColumns(4)
        viewModel.setIconSize(.large)
        XCTAssertEqual(viewModel.iconGridColumns, 4)
        XCTAssertEqual(viewModel.iconSize, .large)
        XCTAssertEqual(AppCard.IconSize.large.iconsColumnCount, 4)
        XCTAssertEqual(AppCard.IconSize.medium.iconsColumnCount, 5)
    }

    /// 图标网格图标大小滑块（P8-063）：默认 1.0（现尺寸），
    /// 拖动 0.7–1.0 落盘、重进首页仍为所选比例；越界钳制
    /// 到最近档、越界旧值读回退默认；与列数 / 档位互不影响。
    func testHomeIconGridScaleDefaultPersistAndClamp() {
        let configuration = makeConfiguration()
        XCTAssertEqual(configuration.homeIconGridScale, 1.0, accuracy: 0.001)
        var viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconGridScale, 1.0, accuracy: 0.001)
        // 90% 落盘，重进首页仍为 90%。
        viewModel.setIconGridScale(0.9)
        XCTAssertEqual(configuration.homeIconGridScale, 0.9, accuracy: 0.001)
        viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.iconGridScale, 0.9, accuracy: 0.001)
        // 越界设置钳制到最近档，不崩。
        viewModel.setIconGridScale(0.6)
        XCTAssertEqual(viewModel.iconGridScale, 0.7, accuracy: 0.001)
        XCTAssertEqual(configuration.homeIconGridScale, 0.7, accuracy: 0.001)
        viewModel.setIconGridScale(1.2)
        XCTAssertEqual(viewModel.iconGridScale, 1.0, accuracy: 0.001)
        XCTAssertEqual(configuration.homeIconGridScale, 1.0, accuracy: 0.001)
        // 越界旧值读回退默认 1.0，不崩。
        configuration.homeIconGridScale = 0.5
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).iconGridScale,
            1.0,
            accuracy: 0.001
        )
        // 缩放与列数 / 尺寸档位互不影响。
        viewModel.setIconGridScale(0.85)
        viewModel.setIconGridColumns(6)
        viewModel.setIconSize(.small)
        XCTAssertEqual(viewModel.iconGridScale, 0.85, accuracy: 0.001)
        XCTAssertEqual(viewModel.iconGridColumns, 6)
        XCTAssertEqual(viewModel.iconSize, .small)
    }

    // MARK: hidden 过滤与计数

    private func makeItem(
        _ id: String, name: String, hidden: Bool = false
    ) -> InstalledAppListItem {
        InstalledAppListItem(
            id: id, name: name, version: "1.0",
            expirationDate: nil, isActive: true,
            target: "guest", isHidden: hidden
        )
    }

    func testHomeFilterHiddenSearchAndCount() {
        let apps = [
            makeItem("com.example.b", name: "Beta"),
            makeItem("com.example.a", name: "Alpha"),
            makeItem("com.example.h", name: "Hidden", hidden: true),
        ]
        // 默认隐藏隐藏应用，升序。
        var visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: false, sortAscending: true
        )
        XCTAssertEqual(visible.map(\.name), ["Alpha", "Beta"])
        // 三击显示后含隐藏应用，分区显示：普通在前、
        // 隐藏另起一行在后（srv 2026-12-10），不混排。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true, sortAscending: true
        )
        XCTAssertEqual(visible.map(\.name), ["Alpha", "Beta", "Hidden"])
        // 降序只作用区内：普通区降序，隐藏区仍在最后。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true, sortAscending: false
        )
        XCTAssertEqual(visible.map(\.name), ["Beta", "Alpha", "Hidden"])
        // 搜索只过滤可见集：隐藏应用未显示时搜不到。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "hidden", showHidden: false, sortAscending: true
        )
        XCTAssertTrue(visible.isEmpty)
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "hidden", showHidden: true, sortAscending: true
        )
        XCTAssertEqual(visible.map(\.name), ["Hidden"])
        // 计数口径（srv 2026-12-10）：底部计数只计当前可见 /
        // 已解锁应用，未解锁隐藏不计、解锁后计入；不受搜索
        // 影响，不单独显示隐藏数。
        XCTAssertEqual(HomeAppListFilter.hiddenCount(apps), 1)
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: false), 2)
        XCTAssertEqual(
            HomeViewModel.bottomCount(apps: apps, showHiddenApps: true), 3)
    }

    /// 隐藏应用分区（srv 2026-12-10）：显示时另起一行
    /// 专门显示，不混在未隐藏应用中、无标签；普通在前、
    /// 隐藏在后，升 / 降序只作用区内，搜索同样分区。
    func testHomeFilterHiddenSectionOrdering() {
        // 名称交错：纯按名排序会混排，分区后必须分开。
        let apps = [
            makeItem("com.q.zulu", name: "Zula", hidden: true),
            makeItem("com.q.mike", name: "Mike"),
            makeItem("com.q.alpha", name: "Alpha", hidden: true),
            makeItem("com.q.delta", name: "Delta"),
            makeItem("com.q.hotel", name: "Hotel", hidden: true),
        ]
        // 升序：普通区升序 + 隐藏区升序。
        var visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true, sortAscending: true
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Delta", "Mike", "Alpha", "Hotel", "Zula"])
        // 降序：两区各自降序，隐藏区仍整段在后。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true, sortAscending: false
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Mike", "Delta", "Zula", "Hotel", "Alpha"])
        // 未解锁：不含隐藏应用，隐藏区为空。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: false, sortAscending: true
        )
        XCTAssertEqual(visible.map(\.name), ["Delta", "Mike"])
        XCTAssertTrue(HomeAppListFilter.sections(visible).hidden.isEmpty)
        // 搜索结果同样分区（"a" 命中 Delta / Alpha / Zula；
        // bundle ID 用 com.q 前缀避免 example 含 a 全命中）。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "a", showHidden: true, sortAscending: true
        )
        XCTAssertEqual(visible.map(\.name), ["Delta", "Alpha", "Zula"])
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "a", showHidden: true, sortAscending: false
        )
        XCTAssertEqual(visible.map(\.name), ["Delta", "Zula", "Alpha"])
        // sections 切分：区内保持传入顺序，与排序无关。
        let mixed = [
            makeItem("com.example.h1", name: "HiddenB", hidden: true),
            makeItem("com.example.r1", name: "RegularZ"),
            makeItem("com.example.h2", name: "HiddenA", hidden: true),
            makeItem("com.example.r2", name: "RegularC"),
        ]
        let parts = HomeAppListFilter.sections(mixed)
        XCTAssertEqual(parts.regular.map(\.name), ["RegularZ", "RegularC"])
        XCTAssertEqual(parts.hidden.map(\.name), ["HiddenB", "HiddenA"])
        // 空集 / 只有一区时另一区为空（视图不渲染空网格）。
        XCTAssertTrue(HomeAppListFilter.sections([]).regular.isEmpty)
        XCTAssertTrue(HomeAppListFilter.sections([]).hidden.isEmpty)
        let onlyHidden = HomeAppListFilter.sections([mixed[0]])
        XCTAssertTrue(onlyHidden.regular.isEmpty)
        XCTAssertEqual(onlyHidden.hidden.map(\.name), ["HiddenB"])
        // 隐藏 / 取消隐藏即时联动：变更后重排到所属区。
        let hiddenNow = HomeViewModel.applyingGuestHiddenChange(
            apps, bundleID: "com.q.delta", hidden: true
        )
        visible = HomeAppListFilter.visibleApps(
            hiddenNow, searchText: "", showHidden: true,
            sortAscending: true
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Mike", "Alpha", "Delta", "Hotel", "Zula"])
        let unhiddenNow = HomeViewModel.applyingGuestHiddenChange(
            apps, bundleID: "com.q.alpha", hidden: false
        )
        visible = HomeAppListFilter.visibleApps(
            unhiddenNow, searchText: "", showHidden: true,
            sortAscending: true
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Alpha", "Delta", "Mike", "Hotel", "Zula"])
    }

    // MARK: 数据库显隐 / 停用 / 删除 / 图标落盘

    func testDatabaseHiddenActiveDeleteAndIcon() async throws {
        let database = try DatabaseStack(inMemory: true)
        let icon = Data([0x89, 0x50, 0x4E, 0x47])
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.guest",
            target: .guest,
            installedAt: Date(),
            appName: "Guest App",
            appVersion: "2.0",
            iconData: icon
        ))
        var record = try await database.installedAppRecord(bundleID: "com.example.guest")
        XCTAssertEqual(record?.name, "Guest App")
        XCTAssertEqual(record?.isHidden, false)
        XCTAssertEqual(record?.iconData, icon)

        // 隐藏往返；重装记录不取消隐藏、不清图标。
        var updated = try await database.setAppHidden(
            bundleID: "com.example.guest", hidden: true
        )
        XCTAssertTrue(updated)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.guest",
            target: .guest,
            installedAt: Date()
        ))
        record = try await database.installedAppRecord(bundleID: "com.example.guest")
        XCTAssertEqual(record?.isHidden, true)
        XCTAssertEqual(record?.name, "Guest App")
        XCTAssertEqual(record?.iconData, icon)

        // 无记录时返回 false，不新建空行。
        updated = try await database.setAppHidden(
            bundleID: "com.example.missing", hidden: true
        )
        XCTAssertFalse(updated)
        let missing = try await database.installedAppRecord(
            bundleID: "com.example.missing"
        )
        XCTAssertNil(missing)

        // 删除记录。
        let deleted = try await database.deleteInstalledApp(
            bundleID: "com.example.guest"
        )
        XCTAssertTrue(deleted)
        record = try await database.installedAppRecord(bundleID: "com.example.guest")
        XCTAssertNil(record)
        let deletedAgain = try await database.deleteInstalledApp(
            bundleID: "com.example.guest"
        )
        XCTAssertFalse(deletedAgain)
    }

    // MARK: 长按菜单动作可用性

    func testAppMenuAvailability() {
        // 客人全接线：启动 / 删除（隐藏只在设置页，
        // 长按菜单无隐藏项，srv 2026-12-10）。客人无刷新
        // （P8-019）：canRefresh 传 true 也不出现——刷新
        // 是侧载续签链路，原版客人无此概念。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true
            ),
            [.launch, .deleteGuest]
        )
        XCTAssertFalse(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true,
                canManageContainers: true, canCopyLaunchURL: true
            ).contains(.refresh)
        )
        // 客人已隐藏：菜单同样无取消隐藏项（设置页开关）。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: true, isActive: true,
                canLaunch: true, canRefresh: false, canModify: true
            ),
            [.launch, .deleteGuest]
        )
        // 客人无服务：无假菜单项。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: false, canModify: false
            ),
            []
        )
        // 侧载活动：刷新 / 信息 / 停用 / 删除记录。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true
            ),
            [.refresh, .info, .deactivate, .deleteRecord]
        )
        // 侧载活动 + JIT 接线：启用 JIT 在信息前（官方 jit
        // 在 info 前）；工具由设置页当前选择决定。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canEnableJIT: true
            ),
            [.refresh, .enableJIT, .info, .deactivate, .deleteRecord]
        )
        // 侧载非活动：JIT 不出现（官方同）。
        XCTAssertFalse(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: false,
                canLaunch: false, canRefresh: true, canModify: true,
                canEnableJIT: true
            ).contains(.enableJIT)
        )
        // 侧载活动 + 源内有待更新：从源重新安装在刷新后。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canReinstallFromSource: true
            ),
            [.refresh, .reinstallFromSource, .info, .deactivate, .deleteRecord]
        )
        // 无待更新：不出现假的从源重新安装项。
        XCTAssertFalse(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true
            ).contains(.reinstallFromSource)
        )
        // 侧载刷新保留（P8-019 只去客人刷新）。
        XCTAssertTrue(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canManageContainers: true, canCopyLaunchURL: true
            ).contains(.refresh)
        )
        // 侧载停用：启用。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: false,
                canLaunch: false, canRefresh: true, canModify: true
            ),
            [.refresh, .activate, .info, .deleteRecord]
        )
    }

    // MARK: 导入更新（P8-067）

    func testImportUpdateMenuAvailability() {
        // 侧载活动 + 安装服务接线：导入更新在刷新后、信息前。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canImportUpdate: true
            ),
            [.refresh, .importUpdate, .info, .deactivate, .deleteRecord]
        )
        // 与从源重新安装并存时在其后。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canReinstallFromSource: true, canImportUpdate: true
            ),
            [
                .refresh, .reinstallFromSource, .importUpdate,
                .info, .deactivate, .deleteRecord,
            ]
        )
        // 非活动同样可导入更新（覆盖后恢复活动）。
        XCTAssertTrue(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: false,
                canLaunch: false, canRefresh: true, canModify: true,
                canImportUpdate: true
            ).contains(.importUpdate)
        )
        // 安装服务未接线 / 客人：不出现。
        XCTAssertFalse(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true
            ).contains(.importUpdate)
        )
        XCTAssertFalse(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true,
                canImportUpdate: true
            ).contains(.importUpdate)
        )
    }

    func testImportUpdateBundleIDMatching() {
        // 精确匹配（大小写不敏感）。
        XCTAssertTrue(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app",
            ipaBundleIdentifier: "com.example.app"
        ))
        XCTAssertTrue(MyAppsViewModel.ipaMatchesApp(
            recordID: "Com.Example.App",
            ipaBundleIdentifier: "com.example.app"
        ))
        // 重签 ID 带 10 位团队后缀。
        XCTAssertTrue(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app.ab12cd34ef",
            ipaBundleIdentifier: "com.example.app"
        ))
        // 不同应用不匹配（不能借更新入口装新应用）。
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app",
            ipaBundleIdentifier: "com.example.other"
        ))
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app.ab12cd34ef",
            ipaBundleIdentifier: "com.example.other"
        ))
        // 后缀不是团队形态：扩展后缀 / 长度不对 / 多组件。
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app.widget",
            ipaBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app.abc",
            ipaBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app.ab12.cd34ef",
            ipaBundleIdentifier: "com.example.app"
        ))
        // 空值不匹配。
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "", ipaBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(MyAppsViewModel.ipaMatchesApp(
            recordID: "com.example.app", ipaBundleIdentifier: ""
        ))
    }

    // MARK: 侧载信息文案（P8-053）

    func testSideloadInfoMessage() {
        let app = InstalledAppListItem(
            id: "com.example.app", name: "Example", version: "1.2.3",
            expirationDate: nil, isActive: true, target: "sideloaded"
        )
        XCTAssertEqual(
            MyAppsViewModel.infoMessage(for: app),
            "com.example.app\n"
                + LS("myapps.info.version").replacingOccurrences(of: "%@", with: "1.2.3")
                + "\n" + LS("cert.row.no.expiry")
        )
        let noVersion = InstalledAppListItem(
            id: "com.example.app", name: "Example", version: "",
            expirationDate: Date(timeIntervalSince1970: 0), isActive: true, target: "sideloaded"
        )
        let dated = MyAppsViewModel.infoMessage(for: noVersion)
        XCTAssertTrue(dated.hasPrefix("com.example.app\n"))
        XCTAssertFalse(dated.contains("1.2.3"))
        XCTAssertTrue(dated.contains(LS("cert.row.expiry").replacingOccurrences(of: "%@", with: "")))
    }

    // MARK: 客人 bundle 图标 / plist 显隐 / 删除

    func testGuestAppFilesIconHiddenAndDelete() throws {
        let root = try makeTempDir()
        let group = try makeTempDir()
        let paths = RuntimePaths(docRoot: root, groupRoot: group)
        let bundle = paths.bundlePath
            .appendingPathComponent("TestGuest.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: bundle, withIntermediateDirectories: true
        )
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.testguest",
            "CFBundleName": "TestGuest",
            "CFBundleIcons": [
                "CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]
            ],
        ]
        try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0
        ).write(to: bundle.appendingPathComponent("Info.plist"))
        let iconData = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        try iconData.write(
            to: bundle.appendingPathComponent("AppIcon60x60@2x.png")
        )

        // 图标从 bundle 图标文件读。
        XCTAssertEqual(
            GuestAppFiles.iconData(bundlePath: bundle), iconData
        )
        XCTAssertEqual(
            GuestAppFiles.guestIcons(paths: paths)["com.example.testguest"],
            iconData
        )
        // plist 显隐同步往返。
        XCTAssertEqual(
            GuestAppFiles.guestHiddenStates(paths: paths)["com.example.testguest"],
            false
        )
        let synced = try GuestAppFiles.setGuestHidden(
            bundleID: "com.example.testguest", hidden: true, paths: paths
        )
        XCTAssertTrue(synced)
        XCTAssertEqual(
            GuestAppFiles.guestHiddenStates(paths: paths)["com.example.testguest"],
            true
        )
        // 不存在的客人返回 false。
        let missing = try GuestAppFiles.setGuestHidden(
            bundleID: "com.example.missing", hidden: true, paths: paths
        )
        XCTAssertFalse(missing)
        // 删除 bundle。
        let removed = try GuestAppFiles.deleteGuestBundles(
            bundleID: "com.example.testguest", paths: paths
        )
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.path))
    }

    // MARK: 安装真取消

    func testCancelInstallAbortsPipelineAndMarksCancelled() async throws {
        let root = try makeTempDir()
        let database = try DatabaseStack(inMemory: true)
        let taskManager = InMemoryTaskManager()
        let service = InstallationServiceImpl(
            ipaService: SlowIPAService(),
            signingEngine: UnusedSigningEngine(),
            certificateService: UnusedCertificateService(),
            database: database,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: root.appendingPathComponent("Applications", isDirectory: true),
            stagingRoot: root.appendingPathComponent("Staging", isDirectory: true)
        )
        let ipaURL = root.appendingPathComponent("slow.ipa")
        try Data("not-a-real-ipa".utf8).write(to: ipaURL)

        let installTask = Task {
            try await service.install(
                InstallationRequest(sourceURL: ipaURL, target: .guest)
            )
        }
        // 等管线任务出现后取消（parse 慢窗口内）。
        var taskID: UUID?
        for _ in 0..<100 {
            if let task = await taskManager.allTasks().first {
                taskID = task.id
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let unwrappedTaskID = try XCTUnwrap(taskID)
        await service.cancelInstall(taskID: unwrappedTaskID)

        do {
            _ = try await installTask.value
            XCTFail("取消后安装不应成功")
        } catch is CancellationError {
            // 期望路径。
        }
        let tasks = await taskManager.allTasks()
        XCTAssertEqual(tasks.first?.status, .cancelled)
        // 不落盘安装记录。
        let record = try await database.installedAppRecord(
            bundleID: "com.example.slow"
        )
        XCTAssertNil(record)
        // 未知任务取消无操作。
        await service.cancelInstall(taskID: UUID())
    }
}

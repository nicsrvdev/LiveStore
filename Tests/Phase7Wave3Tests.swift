// Phase7Wave3Tests.swift — LiveStore Phase 7 Wave 3 测试
//
// 覆盖：D-11 判定矩阵与解析器（开关 / 活动侧载计数）、
// 待安装请求队列（暂存 / 顺序呈现 / 取消放弃）、hidden
// 过滤与计数、数据库显隐 / 停用 / 删除记录与图标落盘、
// 下载圆圈吸附几何与位置持久化、长按菜单动作可用性、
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

    // MARK: D-11 判定矩阵

    func testInstallTargetPolicyMatrix() {
        // 询问关：一律直达容器，计数与帐户类型无关。
        for isFreeAccount in [true, false, nil] {
            XCTAssertEqual(
                InstallTargetPolicy.decide(promptEnabled: false, activeSideloadedCount: 0, isFreeAccount: isFreeAccount),
                .direct(.guest)
            )
            XCTAssertEqual(
                InstallTargetPolicy.decide(promptEnabled: false, activeSideloadedCount: 5, isFreeAccount: isFreeAccount),
                .direct(.guest)
            )
            XCTAssertEqual(
                InstallTargetPolicy.decide(promptEnabled: false, activeSideloadedCount: nil, isFreeAccount: isFreeAccount),
                .direct(.guest)
            )
        }
        // 免费 / 未知（nil 保守按免费）：原矩阵不变。
        for isFreeAccount in [true, nil] {
            // 询问开且 <3：弹选择。
            for count in [0, 1, 2] {
                XCTAssertEqual(
                    InstallTargetPolicy.decide(promptEnabled: true, activeSideloadedCount: count, isFreeAccount: isFreeAccount),
                    .needsChoice
                )
            }
            // 询问开且 ≥3：直达容器。
            for count in [3, 4, 10] {
                XCTAssertEqual(
                    InstallTargetPolicy.decide(promptEnabled: true, activeSideloadedCount: count, isFreeAccount: isFreeAccount),
                    .direct(.guest)
                )
            }
            // 计数未知：让用户选择，不静默决定。
            XCTAssertEqual(
                InstallTargetPolicy.decide(promptEnabled: true, activeSideloadedCount: nil, isFreeAccount: isFreeAccount),
                .needsChoice
            )
        }
        // 付费（P8-046）：无 3 个上限，询问开时始终弹选择，
        // 计数 <3、≥3 与未知都一样。
        for count in [0, 1, 2, 3, 4, 10, nil] {
            XCTAssertEqual(
                InstallTargetPolicy.decide(promptEnabled: true, activeSideloadedCount: count, isFreeAccount: false),
                .needsChoice,
                "paid count=\(String(describing: count))"
            )
        }
    }

    func testInstallTargetResolverReadsSwitchAndCount() async throws {
        let configuration = makeConfiguration()
        let database = try DatabaseStack(inMemory: true)
        let resolver = InstallTargetResolver(
            configuration: configuration, database: database
        )
        // 默认开 + 0 个侧载 → 需要选择。
        XCTAssertTrue(configuration.promptInstallTarget)
        var decision = await resolver.decision()
        XCTAssertEqual(decision, .needsChoice)
        // 2 个仍弹选择，3 个直达容器。
        try await seedSideloaded(database, count: 2)
        decision = await resolver.decision()
        XCTAssertEqual(decision, .needsChoice)
        try await seedSideloaded(database, count: 1)
        // seed 用同名 bundleID 会 upsert，补一个不同 ID 到 3。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.side.extra",
            target: .sideloaded,
            installedAt: Date()
        ))
        decision = await resolver.decision()
        XCTAssertEqual(decision, .direct(.guest))
        // 关开关：直达容器。
        configuration.promptInstallTarget = false
        decision = await resolver.decision()
        XCTAssertEqual(decision, .direct(.guest))
        // 停用一个后回到 <3（开关开时再弹选择）。
        configuration.promptInstallTarget = true
        _ = try await database.setAppActive(
            bundleID: "com.example.side.extra", active: false
        )
        decision = await resolver.decision()
        XCTAssertEqual(decision, .needsChoice)
        // 付费帐户（P8-046）：3 个侧载也不直达容器，始终弹选择；
        // 再改回免费恢复直达容器。
        configuration.accountTeamIsFree = false
        // 用新 bundle ID 补回第 3 个活动侧载（recordInstallation
        // 按 bundle ID upsert，不改 isActive，同名重记带不回已停用的行）。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.side.paid",
            target: .sideloaded,
            installedAt: Date()
        ))
        decision = await resolver.decision()
        XCTAssertEqual(decision, .needsChoice)
        configuration.accountTeamIsFree = true
        decision = await resolver.decision()
        XCTAssertEqual(decision, .direct(.guest))
    }

    /// srv 2026-12-10 入口分类：只有我的应用导入直达侧载，
    /// 且不受询问开关与活动侧载计数影响；源内 / 文件 / 链接 /
    /// 深链等其他入口与原 D-11 矩阵逐格一致（开关语义不变）。
    func testInstallEntryClassification() {
        let counts: [Int?] = [nil, 0, 1, 2, 3, 10]
        for promptEnabled in [true, false] {
            for count in counts {
                for isFreeAccount in [true, false, nil] {
                    XCTAssertEqual(
                        InstallTargetPolicy.decide(
                            entry: .myAppsImport,
                            promptEnabled: promptEnabled,
                            activeSideloadedCount: count,
                            isFreeAccount: isFreeAccount
                        ),
                        .direct(.sideloaded),
                        "myAppsImport prompt=\(promptEnabled) count=\(String(describing: count)) isFree=\(String(describing: isFreeAccount))"
                    )
                    for entry in InstallEntry.allCases where entry != .myAppsImport {
                        XCTAssertEqual(
                            InstallTargetPolicy.decide(
                                entry: entry,
                                promptEnabled: promptEnabled,
                                activeSideloadedCount: count,
                                isFreeAccount: isFreeAccount
                            ),
                            InstallTargetPolicy.decide(
                                promptEnabled: promptEnabled,
                                activeSideloadedCount: count,
                                isFreeAccount: isFreeAccount
                            ),
                            "\(entry) prompt=\(promptEnabled) count=\(String(describing: count)) isFree=\(String(describing: isFreeAccount))"
                        )
                    }
                }
            }
        }
        // 分类完备性：新增入口必须显式归类，不能漏进直达侧载。
        XCTAssertEqual(
            Set(InstallEntry.allCases),
            [.myAppsImport, .installFile, .installLink, .sourceInstall, .deepLink]
        )
    }

    /// 解析器按入口分类：我的应用导入在开关开/关、计数
    /// 未知（无数据库）/已满时都直达侧载；其他入口仍走
    /// 原判定（开关开 + 0 侧载弹选择，关开关直达容器）。
    func testInstallTargetResolverEntryClassification() async throws {
        let configuration = makeConfiguration()
        let database = try DatabaseStack(inMemory: true)
        let resolver = InstallTargetResolver(
            configuration: configuration, database: database
        )
        let noDatabaseResolver = InstallTargetResolver(
            configuration: configuration, database: nil
        )
        // 默认开关开 + 0 侧载：我的应用直达侧载，其他入口弹选择。
        XCTAssertTrue(configuration.promptInstallTarget)
        var decision = await resolver.decision(for: .myAppsImport)
        XCTAssertEqual(decision, .direct(.sideloaded))
        decision = await noDatabaseResolver.decision(for: .myAppsImport)
        XCTAssertEqual(decision, .direct(.sideloaded))
        for entry in InstallEntry.allCases where entry != .myAppsImport {
            decision = await resolver.decision(for: entry)
            XCTAssertEqual(decision, .needsChoice, "\(entry)")
        }
        // 侧载已满（≥3）：我的应用仍直达侧载，其他入口直达容器。
        try await seedSideloaded(database, count: 3)
        decision = await resolver.decision(for: .myAppsImport)
        XCTAssertEqual(decision, .direct(.sideloaded))
        for entry in InstallEntry.allCases where entry != .myAppsImport {
            decision = await resolver.decision(for: entry)
            XCTAssertEqual(decision, .direct(.guest), "\(entry)")
        }
        // 开关关：我的应用仍直达侧载，其他入口直达容器。
        configuration.promptInstallTarget = false
        decision = await resolver.decision(for: .myAppsImport)
        XCTAssertEqual(decision, .direct(.sideloaded))
        for entry in InstallEntry.allCases where entry != .myAppsImport {
            decision = await resolver.decision(for: entry)
            XCTAssertEqual(decision, .direct(.guest), "\(entry)")
        }
    }

    func testHomePreferencesPersist() {
        let configuration = makeConfiguration()
        XCTAssertEqual(configuration.homeAppLayout, "list")
        XCTAssertTrue(configuration.homeSortAscending)
        XCTAssertFalse(configuration.homeHiddenAppsHintDismissed)
        XCTAssertTrue(configuration.showCertificateExpiryBanner)
        configuration.homeAppLayout = "grid"
        configuration.homeSortAscending = false
        configuration.homeHiddenAppsHintDismissed = true
        configuration.showCertificateExpiryBanner = false
        XCTAssertEqual(configuration.homeAppLayout, "grid")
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

    // MARK: 待安装请求队列

    @MainActor
    func testPendingInstallQueueOrderDedupeAndCancel() {
        let center = PendingInstallCenter()
        let first = URL(string: "https://example.com/a.ipa")!
        let second = URL(fileURLWithPath: "/tmp/b.ipa")
        XCTAssertNil(center.presented)
        let enqueued = center.enqueue(sourceURL: first)
        center.enqueue(sourceURL: second)
        // 同来源重复入队只保留一条。
        let again = center.enqueue(sourceURL: first)
        XCTAssertEqual(again.id, enqueued.id)
        XCTAssertEqual(center.pending.count, 2)
        XCTAssertEqual(center.presented?.sourceURL, first)
        // 取消队首 → 放弃该请求，下一条呈现。
        center.cancel(id: enqueued.id)
        XCTAssertEqual(center.presented?.sourceURL, second)
        // 选定后出队，队列空。
        center.resolve(id: center.presented!.id)
        XCTAssertNil(center.presented)
        // 未知 id 无操作不崩。
        center.cancel(id: UUID())
        XCTAssertTrue(center.pending.isEmpty)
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

    // MARK: 下载圆圈吸附几何与持久化

    func testDownloadCircleSnapGeometry() {
        let size = CGSize(width: 390, height: 844)
        let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
        // 左边缘吸附：圆心距左边缘 26。
        var snapped = DownloadCircleState.snapTarget(
            for: CGPoint(x: 40, y: 400), in: size, safeAreaInsets: insets
        )
        XCTAssertEqual(snapped.edge, "left")
        XCTAssertEqual(snapped.center.x, 26, accuracy: 0.01)
        // 右边缘吸附。
        snapped = DownloadCircleState.snapTarget(
            for: CGPoint(x: 360, y: 400), in: size, safeAreaInsets: insets
        )
        XCTAssertEqual(snapped.edge, "right")
        XCTAssertEqual(snapped.center.x, 390 - 26, accuracy: 0.01)
        // 中间停落点，不吸附。
        snapped = DownloadCircleState.snapTarget(
            for: CGPoint(x: 195, y: 400), in: size, safeAreaInsets: insets
        )
        XCTAssertEqual(snapped.edge, "")
        XCTAssertEqual(snapped.center.x, 195, accuracy: 0.01)
        // Y 夹在安全区内。
        snapped = DownloadCircleState.snapTarget(
            for: CGPoint(x: 195, y: 10), in: size, safeAreaInsets: insets
        )
        XCTAssertGreaterThanOrEqual(snapped.center.y, 47 + 44)
        snapped = DownloadCircleState.snapTarget(
            for: CGPoint(x: 195, y: 840), in: size, safeAreaInsets: insets
        )
        XCTAssertLessThanOrEqual(snapped.center.y, 844 - 34 - 49 - 44)
        // 拖拽前 8pt 扣除。
        XCTAssertEqual(
            DownloadCircleState.dragOffset(for: CGSize(width: 4, height: 0)),
            .zero
        )
        let offset = DownloadCircleState.dragOffset(
            for: CGSize(width: 108, height: 0)
        )
        XCTAssertEqual(offset.width, 100, accuracy: 0.01)
        // 吸附态 clamp 固定 X。
        let state = DownloadCircleState(relX: 0.9, relY: 0.5, snappedEdge: "right")
        let clamped = state.clamp(
            CGPoint(x: 100, y: 400), in: size, safeAreaInsets: insets
        )
        XCTAssertEqual(clamped.x, 390 - 26, accuracy: 0.01)
    }

    func testDownloadCirclePositionPersistence() throws {
        let name = "livestore-wave3-\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        // 未设置：默认右下。
        var state = DownloadCircleState(defaults: defaults)
        XCTAssertFalse(state.hasSavedPosition)
        let size = CGSize(width: 390, height: 844)
        let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
        var center = state.center(in: size, safeAreaInsets: insets)
        XCTAssertEqual(center.x, 390 - 48, accuracy: 0.01)
        // 保存后恢复吸附位置。
        state = DownloadCircleState(relX: 26.0 / 390.0, relY: 0.5, snappedEdge: "left")
        state.save(to: defaults)
        let restored = DownloadCircleState(defaults: defaults)
        XCTAssertTrue(restored.hasSavedPosition)
        XCTAssertEqual(restored.snappedEdge, "left")
        center = restored.center(in: size, safeAreaInsets: insets)
        XCTAssertEqual(center.x, 26, accuracy: 0.01)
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

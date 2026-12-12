// SourceManagerTests.swift — LiveStore Phase 7 Wave 4b（P1）
//
// 覆盖：AltSource 容错解析（标准/旧格式/releaseChannels/
// 坏条目跳过/结构性错误）、添加去重、官方源种子与不可删、
// ownFeed 白名单与外来清理（own ∩ foreign = ∅）、更新检测
// 判定（含 Beta 通道消费）、源内安装 D-11 判定衔接。
// 网络 fetch 走注入桩，不真联网。

import Foundation
import XCTest

@testable import LiveStore

@MainActor
final class SourceManagerTests: XCTestCase {

    private var tempDirectories: [URL] = []
    private var suiteNames: [String] = []

    override func tearDown() {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        tempDirectories.removeAll()
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    // MARK: - 桩与工厂

    private struct StubFetcher: SourceFetching {
        var responses: [String: Data] = [:]
        var error: AppError?

        func fetchSourceData(from url: URL) async throws -> Data {
            if let error { throw error }
            guard let data = responses[url.absoluteString] else {
                throw AppError.network(reason: "桩无响应：\(url.absoluteString)")
            }
            return data
        }
    }

    private final class StubInstallationService: InstallationService, @unchecked Sendable {
        private(set) var requests: [InstallationRequest] = []

        func install(_ request: InstallationRequest) async throws -> InstallationRecord {
            requests.append(request)
            return InstallationRecord(
                taskIdentifier: "stub",
                bundleIdentifier: "com.example.app",
                target: request.target,
                installedAt: Date()
            )
        }

        func receive(_ request: InstallationRequest) async throws -> URL { request.sourceURL }
        func parse(ipaURL: URL) async throws -> IPAMetadata {
            IPAMetadata(bundleIdentifier: "com.example.app")
        }
        func check(metadata: IPAMetadata, target: InstallationTarget) async throws {}
        func sign(ipaURL: URL, options: SigningOptions) async throws -> URL { ipaURL }
        func installSignedIPA(_ signedIPAURL: URL, target: InstallationTarget) async throws -> String {
            "com.example.app"
        }
        func verify(bundleID: String) async throws {}
        func record(bundleID: String) async throws -> InstallationRecord {
            InstallationRecord(
                taskIdentifier: "stub", bundleIdentifier: bundleID,
                target: .guest, installedAt: Date()
            )
        }
        func cancelInstall(taskID: UUID) async {}
        func cancelAllInstalls() async {}
    }

    private func makeConfiguration() -> Configuration {
        let standardName = "livestore-source-std-\(UUID().uuidString)"
        let groupName = "livestore-source-grp-\(UUID().uuidString)"
        suiteNames.append(contentsOf: [standardName, groupName])
        return Configuration(
            standard: UserDefaults(suiteName: standardName)!,
            appGroup: UserDefaults(suiteName: groupName)!
        )
    }

    private func makePersistence() -> SourcePersistence {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-source-tests-\(UUID().uuidString)")
        tempDirectories.append(directory)
        return SourcePersistence(
            fileURL: directory.appendingPathComponent("sources.json")
        )
    }

    private func makeStore(
        fetcher: StubFetcher = StubFetcher(),
        configuration: Configuration? = nil,
        installationService: (any InstallationService)? = nil,
        installed: [InstalledAppVersion] = []
    ) -> SourceManagerStoreImpl {
        SourceManagerStoreImpl(
            persistence: makePersistence(),
            fetcher: fetcher,
            configuration: configuration ?? makeConfiguration(),
            database: nil,
            installationService: installationService,
            installedVersionsProvider: { installed }
        )
    }

    private func sourceJSON(
        name: String = "Example Source",
        apps: String = "[]"
    ) -> Data {
        Data("""
        {"name": "\(name)", "subtitle": "sub", "apps": \(apps), "news": []}
        """.utf8)
    }

    private let exampleAppJSON = """
    [{
      "name": "Example",
      "bundleIdentifier": "com.example.app",
      "developerName": "Dev",
      "localizedDescription": "desc",
      "iconURL": "https://example.com/icon.png",
      "versions": [
        {"version": "2.0", "date": "2026-01-02T00:00:00Z",
         "downloadURL": "https://example.com/app-2.0.ipa", "size": 12345},
        {"version": "1.0", "date": "2025-01-02T00:00:00Z",
         "downloadURL": "https://example.com/app-1.0.ipa", "size": 10000}
      ]
    }]
    """

    // MARK: - 解析

    func testParseStandardSource() throws {
        let url = URL(string: "https://example.com/apps.json")!
        let record = try AltSourceParser.parse(
            data: sourceJSON(apps: exampleAppJSON), sourceURL: url
        )
        XCTAssertEqual(record.id, "example.com/apps.json")
        XCTAssertEqual(record.name, "Example Source")
        XCTAssertEqual(record.apps.count, 1)
        let app = try XCTUnwrap(record.apps.first)
        XCTAssertEqual(app.bundleIdentifier, "com.example.app")
        XCTAssertEqual(app.versions.map(\.version), ["2.0", "1.0"])
        XCTAssertEqual(app.versions.first?.size, 12345)
        XCTAssertNotNil(app.versions.first?.date)
    }

    func testParseLegacyAppFormat() throws {
        let apps = """
        [{"name": "Legacy", "bundleIdentifier": "com.example.legacy",
          "version": "3.1", "versionDate": "2025-06-01",
          "downloadURL": "https://example.com/legacy.ipa", "size": 42,
          "screenshotURLs": ["https://example.com/shot.png"]}]
        """
        let record = try AltSourceParser.parse(
            data: sourceJSON(apps: apps),
            sourceURL: URL(string: "https://example.com/apps.json")!
        )
        let app = try XCTUnwrap(record.apps.first)
        XCTAssertEqual(app.versions.first?.version, "3.1")
        XCTAssertEqual(app.screenshotURLs.count, 1)
    }

    func testParseReleaseChannelsAndBetaSelection() throws {
        let apps = """
        [{"name": "Chan", "bundleIdentifier": "com.example.chan",
          "releaseChannels": [
            {"track": "stable", "releases": [
              {"version": "1.0", "downloadURL": "https://example.com/s.ipa"}]},
            {"track": "nightly", "releases": [
              {"version": "1.1", "downloadURL": "https://example.com/n.ipa"}]}
          ]}]
        """
        let record = try AltSourceParser.parse(
            data: sourceJSON(apps: apps),
            sourceURL: URL(string: "https://example.com/apps.json")!
        )
        let app = try XCTUnwrap(record.apps.first)
        XCTAssertEqual(
            app.latestVersion(betaUpdatesEnabled: false, betaTrack: "nightly")?.version,
            "1.0"
        )
        XCTAssertEqual(
            app.latestVersion(betaUpdatesEnabled: true, betaTrack: "nightly")?.version,
            "1.1"
        )
        // 通道版低于 stable 时不回退降级（base betaReleases 语义）。
        let downgrade = SourceApp(
            name: "X", bundleIdentifier: "com.example.x",
            versions: [
                SourceAppVersion(
                    version: "2.0",
                    downloadURL: URL(string: "https://example.com/s.ipa")!,
                    channel: "stable"
                ),
                SourceAppVersion(
                    version: "1.5",
                    downloadURL: URL(string: "https://example.com/n.ipa")!,
                    channel: "nightly"
                ),
            ]
        )
        XCTAssertEqual(
            downgrade.latestVersion(betaUpdatesEnabled: true, betaTrack: "nightly")?.version,
            "2.0"
        )
    }

    func testParseSkipsBadEntriesButKeepsGoodOnes() throws {
        let apps = """
        [
          {"name": "Good", "bundleIdentifier": "com.example.good",
           "versions": [{"version": "1.0",
                         "downloadURL": "https://example.com/g.ipa"},
                        {"version": "broken-no-url"}]},
          {"bundleIdentifier": "com.example.noname"},
          {"name": "Dupe", "bundleIdentifier": "com.example.good",
           "versions": [{"version": "9.9",
                         "downloadURL": "https://example.com/d.ipa"}]},
          "not-an-object"
        ]
        """
        let record = try AltSourceParser.parse(
            data: sourceJSON(apps: apps),
            sourceURL: URL(string: "https://example.com/apps.json")!
        )
        XCTAssertEqual(record.apps.map(\.bundleIdentifier), ["com.example.good"])
        XCTAssertEqual(record.apps.first?.versions.map(\.version), ["1.0"])
    }

    func testParseStructuralErrorsThrow() {
        let url = URL(string: "https://example.com/apps.json")!
        XCTAssertThrowsError(
            try AltSourceParser.parse(data: Data("not json".utf8), sourceURL: url)
        )
        XCTAssertThrowsError(
            try AltSourceParser.parse(data: Data("[]".utf8), sourceURL: url)
        )
        XCTAssertThrowsError(
            try AltSourceParser.parse(
                data: Data(#"{"apps": []}"#.utf8), sourceURL: url
            )
        )
        XCTAssertThrowsError(
            try AltSourceParser.parse(
                data: Data(#"{"name": "X", "apps": {}}"#.utf8), sourceURL: url
            )
        )
    }

    // MARK: - 标识规范化与输入解析

    func testIdentifierNormalization() {
        XCTAssertEqual(
            SourceIdentifier.normalized(URL(string: "https://www.Example.com/apps.json/")!),
            "example.com/apps.json"
        )
        XCTAssertEqual(
            SourceIdentifier.normalized(URL(string: "http://example.com/apps.json?x=1#y")!),
            "example.com/apps.json"
        )
        XCTAssertEqual(
            SourceIdentifier.normalized(URL(string: "https://example.com:8443/apps.json")!),
            "example.com:8443/apps.json"
        )
        XCTAssertEqual(
            SourceIdentifier.parseUserInput("example.com/apps.json")?.absoluteString,
            "https://example.com/apps.json"
        )
        XCTAssertNil(SourceIdentifier.parseUserInput("   "))
        XCTAssertNil(SourceIdentifier.parseUserInput("ftp://example.com/apps.json"))
    }

    // MARK: - 种子 / 添加去重 / 删除

    func testOfficialSeedExistsAndCannotBeRemoved() async throws {
        let store = makeStore()
        XCTAssertEqual(store.records.count, 1)
        let seed = try XCTUnwrap(store.records.first)
        XCTAssertTrue(seed.isOfficial)
        XCTAssertEqual(seed.sourceURL, LiveStoreFeeds.officialSourceURL)
        XCTAssertEqual(store.snapshot.sources.first?.isOfficial, true)
        do {
            try await store.removeSource(sourceID: seed.id)
            XCTFail("官方源删除应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "validation")
        }
        XCTAssertEqual(store.records.count, 1)
    }

    func testAddSourceDedupAndRemove() async throws {
        let url = URL(string: "https://example.com/apps.json")!
        let fetcher = StubFetcher(responses: [
            url.absoluteString: sourceJSON(apps: exampleAppJSON)
        ])
        let store = makeStore(fetcher: fetcher)
        try await store.addSource(url: url)
        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.snapshot.sources.last?.appCount, 1)
        // 等价写法（http + www. + 尾斜杠）仍判重复。
        do {
            try await store.addSource(
                url: URL(string: "http://www.example.com/apps.json/")!
            )
            XCTFail("重复添加应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "validation")
        }
        XCTAssertEqual(store.records.count, 2)
        let added = try XCTUnwrap(store.records.last)
        try await store.removeSource(sourceID: added.id)
        XCTAssertEqual(store.records.count, 1)
    }

    func testAddSourceBadFeedThrowsAndDoesNotPersist() async {
        let url = URL(string: "https://bad.example.com/apps.json")!
        let fetcher = StubFetcher(responses: [
            url.absoluteString: Data(#"{"nope": true}"#.utf8)
        ])
        let store = makeStore(fetcher: fetcher)
        do {
            try await store.addSource(url: url)
            XCTFail("坏源添加应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "validation")
        }
        XCTAssertEqual(store.records.count, 1)
    }

    func testPersistenceRoundTrip() async throws {
        let persistence = makePersistence()
        let url = URL(string: "https://example.com/apps.json")!
        let fetcher = StubFetcher(responses: [
            url.absoluteString: sourceJSON(apps: exampleAppJSON)
        ])
        let first = SourceManagerStoreImpl(
            persistence: persistence, fetcher: fetcher,
            configuration: makeConfiguration(),
            installedVersionsProvider: { [] }
        )
        try await first.addSource(url: url)
        let second = SourceManagerStoreImpl(
            persistence: persistence, fetcher: StubFetcher(),
            configuration: makeConfiguration(),
            installedVersionsProvider: { [] }
        )
        XCTAssertEqual(second.records.count, 2)
        XCTAssertEqual(second.records.last?.apps.first?.versions.first?.version, "2.0")
    }

    // MARK: - P2-9 ownFeed 白名单

    func testOwnFeedWhitelistAndForeignCleanup() async throws {
        // 白名单含官方源与 nightly feed 两条。
        XCTAssertEqual(LiveStoreFeeds.ownFeedURLs.count, 2)
        XCTAssertTrue(LiveStoreFeeds.isOwnFeed(LiveStoreFeeds.officialSourceURL))
        XCTAssertTrue(LiveStoreFeeds.isOwnFeed(LiveStoreFeeds.nightlyFeedURL))
        // 等价写法仍命中白名单。
        XCTAssertTrue(LiveStoreFeeds.isOwnFeed(
            URL(string: "http://www.github.com/nicsrvdev/LiveStore/releases/download/nightly/apps_nightly.json/")!
        ))
        // own ∩ foreign = ∅：候选混入自身 feed 与外来 feed，
        // 清理集与白名单无交集。
        let candidates = LiveStoreFeeds.ownFeedURLs + [
            URL(string: "https://example.com/apps.json")!,
            URL(string: "http://www.github.com/nicsrvdev/LiveStore/releases/download/1.0/apps_ss_lc.json")!,
        ]
        let foreign = LiveStoreFeeds.foreignFeedURLs(in: candidates)
        XCTAssertEqual(foreign.map(\.absoluteString), ["https://example.com/apps.json"])
        let foreignIDs = Set(foreign.compactMap { SourceIdentifier.normalized($0) })
        XCTAssertTrue(foreignIDs.isDisjoint(with: LiveStoreFeeds.ownFeedIdentifiers))

        // Store 级清理：外来源被删，官方源保留。
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(fetcher: StubFetcher(responses: [
            url.absoluteString: sourceJSON()
        ]))
        try await store.addSource(url: url)
        let removed = try await store.cleanupForeignFeeds()
        XCTAssertEqual(removed, ["example.com/apps.json"])
        XCTAssertEqual(store.records.map(\.id), [SourceRecord.officialSeed().id])
    }

    // MARK: - 更新检测

    func testVersionComparison() {
        XCTAssertEqual(VersionComparison.compare("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(VersionComparison.compare("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(VersionComparison.compare("1.0beta", "1.0"), .orderedAscending)
        XCTAssertTrue(VersionComparison.isUpdate(installed: "1.0", latest: "2.0"))
        XCTAssertFalse(VersionComparison.isUpdate(installed: "2.0", latest: "2.0"))
        XCTAssertFalse(VersionComparison.isUpdate(installed: "", latest: "2.0"))
        // 同版本号靠构建号判更新（1.0 (42) → 1.0 (43)）；
        // 构建号未知时同版本不判更新。
        XCTAssertTrue(VersionComparison.isUpdate(
            installed: "1.0", installedBuild: "42",
            latest: "1.0", latestBuild: "43"
        ))
        XCTAssertFalse(VersionComparison.isUpdate(
            installed: "1.0", installedBuild: "43",
            latest: "1.0", latestBuild: "43"
        ))
        XCTAssertFalse(VersionComparison.isUpdate(
            installed: "1.0", installedBuild: nil,
            latest: "1.0", latestBuild: "43"
        ))
        XCTAssertTrue(VersionComparison.isUpdate(
            installed: "1.0", installedBuild: "99",
            latest: "1.1", latestBuild: "1"
        ))
    }

    func testUpdateDetection() async throws {
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.resigned",
                    originalBundleIdentifier: "com.example.app",
                    version: "1.0"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.other", version: "5.0"
                ),
            ]
        )
        try await store.addSource(url: url)
        XCTAssertEqual(store.updates.count, 1)
        let update = try XCTUnwrap(store.updates.first)
        XCTAssertEqual(update.installedVersion, "1.0")
        XCTAssertEqual(update.latestVersion, "2.0")
        XCTAssertEqual(store.snapshot.appsWithUpdates, ["com.example.app"])
        XCTAssertEqual(
            store.update(forBundleIdentifier: "com.example.app")?.latestVersion,
            "2.0"
        )
    }

    func testBetaChannelConsumedByUpdateDetection() async throws {
        let configuration = makeConfiguration()
        configuration.isBetaUpdatesEnabled = true
        configuration.betaUdpatesTrack = "nightly"
        let apps = """
        [{"name": "Chan", "bundleIdentifier": "com.example.chan",
          "releaseChannels": [
            {"track": "stable", "releases": [
              {"version": "1.0", "downloadURL": "https://example.com/s.ipa"}]},
            {"track": "nightly", "releases": [
              {"version": "1.1", "downloadURL": "https://example.com/n.ipa"}]}
          ]}]
        """
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: apps)
            ]),
            configuration: configuration,
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.chan", version: "1.0"
                )
            ]
        )
        try await store.addSource(url: url)
        // Beta 开 + nightly 通道：1.1 判为更新；关 Beta 则无更新。
        XCTAssertEqual(store.updates.first?.latestVersion, "1.1")
        configuration.isBetaUpdatesEnabled = false
        await store.recomputeUpdates()
        XCTAssertTrue(store.updates.isEmpty)
    }

    // MARK: - 源内安装 D-11 衔接

    private func exampleApp() -> SourceApp {
        SourceApp(
            name: "Example",
            bundleIdentifier: "com.example.app",
            versions: [SourceAppVersion(
                version: "2.0",
                downloadURL: URL(string: "https://example.com/app-2.0.ipa")!
            )]
        )
    }

    func testInstallDirectToSideload() async throws {
        // P8-050 固定分流：源内首次安装恒直达侧载，不弹选择。
        let configuration = makeConfiguration()
        let installer = StubInstallationService()
        let store = makeStore(
            configuration: configuration, installationService: installer
        )
        try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json"
        )
        XCTAssertEqual(installer.requests.count, 1)
        XCTAssertEqual(installer.requests.first?.target, .sideloaded)
        XCTAssertEqual(
            installer.requests.first?.sourceURL.absoluteString,
            "https://example.com/app-2.0.ipa"
        )
    }

    func testInstallDirectToSideloadWithoutDatabase() async throws {
        // 数据库为 nil → 计数未知，仍恒直达侧载（P8-050）；
        // 门控在获取按钮上，不在本方法内二次判定。
        let configuration = makeConfiguration()
        let installer = StubInstallationService()
        let store = makeStore(
            configuration: configuration, installationService: installer
        )
        try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json"
        )
        XCTAssertEqual(installer.requests.count, 1)
        XCTAssertEqual(installer.requests.first?.target, .sideloaded)
    }

    func testUpdateForcedTargetSkipsChoicePrompt() async throws {
        // 更新已装应用直达原目标覆盖，不弹选择（srv 2026-12-11；
        // P8-050 后首次安装同样直达，不再有选择流程）。
        let configuration = makeConfiguration()
        let installer = StubInstallationService()
        let store = makeStore(
            configuration: configuration, installationService: installer
        )
        try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json",
            forcedTarget: .guest
        )
        XCTAssertEqual(installer.requests.last?.target, .guest)
        try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json",
            forcedTarget: .sideloaded
        )
        XCTAssertEqual(installer.requests.last?.target, .sideloaded)
        XCTAssertEqual(installer.requests.count, 2)
    }

    func testGuestScopedUpdateLookupIgnoresSideloadedOnlyUpdate() async throws {
        // 首页客人卡按 .guest 查：客人已最新、只有侧载版
        // 有更新时客人卡无箭头（不串侧载条目、不回退
        // D-11 弹窗）；不带目标查（源详情）仍命中侧载。
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app",
                    target: .guest,
                    version: "2.0"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .sideloaded,
                    version: "1.0"
                ),
            ]
        )
        try await store.addSource(url: url)
        XCTAssertNil(store.update(
            forBundleIdentifier: "com.example.app", target: .guest
        ))
        XCTAssertEqual(
            store.update(
                forBundleIdentifier: "com.example.app",
                target: .sideloaded
            )?.installedVersion,
            "1.0"
        )
        XCTAssertNotNil(store.update(
            forBundleIdentifier: "com.example.app"
        ))
    }

    func testInstallUpdateDirectToInstalledTargetWithoutChoice() async throws {
        // 更新入口（首页箭头 / 更新区 / 源详情共用
        // installUpdate）：不弹选择，客人直达容器、侧载原地
        // 覆盖。首次安装恒直达侧载，由
        // testInstallDirectToSideload 钉死。
        let configuration = makeConfiguration()
        let installer = StubInstallationService()
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            configuration: configuration,
            installationService: installer,
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app",
                    target: .guest,
                    version: "1.0"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .sideloaded,
                    version: "1.5"
                ),
            ]
        )
        try await store.addSource(url: url)
        let viewModel = SourceManagerViewModel(store: store)
        let guestUpdate = try XCTUnwrap(viewModel.update(
            forBundleIdentifier: "com.example.app", target: .guest
        ))
        viewModel.installUpdate(guestUpdate)
        for _ in 0..<100 where installer.requests.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(installer.requests.last?.target, .guest)

        for _ in 0..<100 where viewModel.isInstalling(
            bundleIdentifier: "com.example.app"
        ) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let sideloadedUpdate = try XCTUnwrap(
            viewModel.sideloadedUpdates.first
        )
        viewModel.installUpdate(sideloadedUpdate)
        for _ in 0..<100 where installer.requests.count < 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(installer.requests.count, 2)
        XCTAssertEqual(installer.requests.last?.target, .sideloaded)
    }

    @MainActor
    func testQueuedBundleIdentifiersDefaultsEmptyAndUpdates() {
        // 排队标签（P8-050）：初始为空；容器接线写回后源行可读。
        let viewModel = SourceManagerViewModel(store: makeStore())
        XCTAssertTrue(viewModel.queuedBundleIdentifiers.isEmpty)
        viewModel.updateQueuedBundleIdentifiers(["com.example.app"])
        XCTAssertEqual(viewModel.queuedBundleIdentifiers, ["com.example.app"])
        viewModel.updateQueuedBundleIdentifiers([])
        XCTAssertTrue(viewModel.queuedBundleIdentifiers.isEmpty)
    }

    func testInstallWithoutServiceThrowsHonestly() async {
        let configuration = makeConfiguration()
        let store = makeStore(configuration: configuration)
        do {
            _ = try await store.beginInstall(
                app: exampleApp(), sourceID: "example.com/apps.json"
            )
            XCTFail("安装服务未接线应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "validation")
        }
    }

    // MARK: - 自动更新检查节流（srv 2026-12-10）

    func testUpdateCheckThrottlePolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hour: TimeInterval = 60 * 60
        // 启动恒查（每进程一次守卫在 ViewModel）。
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .launch,
            lastCheckAt: now.addingTimeInterval(-hour),
            now: now
        ))
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .launch, lastCheckAt: nil, now: now
        ))
        // 回前台：从未检查查；不足 12 小时不查；
        // 恰满 12 小时查；超过查。
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .foreground, lastCheckAt: nil, now: now
        ))
        XCTAssertFalse(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .foreground,
            lastCheckAt: now.addingTimeInterval(-11 * hour - 59 * 60),
            now: now
        ))
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .foreground,
            lastCheckAt: now.addingTimeInterval(-12 * hour),
            now: now
        ))
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .foreground,
            lastCheckAt: now.addingTimeInterval(-13 * hour),
            now: now
        ))
        // 上次检查时间在未来（时钟回拨）视为到期，
        // 不被未来时间戳长期锁死。
        XCTAssertTrue(SourceUpdateCheckPolicy.shouldCheck(
            trigger: .foreground,
            lastCheckAt: now.addingTimeInterval(hour),
            now: now
        ))
    }

    /// 计数抓取桩：自动检查是否真联网以抓取次数判定。
    private final class CountingFetcher: SourceFetching, @unchecked Sendable {
        private(set) var fetchCount = 0
        var error: AppError?

        func fetchSourceData(from url: URL) async throws -> Data {
            fetchCount += 1
            if let error { throw error }
            throw AppError.network(reason: "计数桩无响应")
        }
    }

    func testAutomaticCheckFailureIsSilentAndStampsLastCheck() async {
        let configuration = makeConfiguration()
        let fetcher = CountingFetcher()
        fetcher.error = AppError.network(reason: "官方源 404 桩")
        let store = SourceManagerStoreImpl(
            persistence: makePersistence(),
            fetcher: fetcher,
            configuration: configuration,
            installedVersionsProvider: { [] }
        )
        let viewModel = SourceManagerViewModel(store: store)
        XCTAssertNil(configuration.sourceUpdateLastCheckAt)
        viewModel.startAutomaticUpdateChecks()
        // 启动只查一次：重复触发不重查。
        viewModel.startAutomaticUpdateChecks()
        for _ in 0..<200 where viewModel.isBusy {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(viewModel.isBusy)
        XCTAssertEqual(fetcher.fetchCount, 1)
        // 失败不打扰：不写 errorMessage（只记日志），
        // 但检查尝试时间已持久化供 12 小时节流。
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNotNil(configuration.sourceUpdateLastCheckAt)
        XCTAssertEqual(
            store.lastUpdateCheckAt,
            configuration.sourceUpdateLastCheckAt
        )
        // 刚查过就回前台：节流不重查（须先真进后台）。
        viewModel.handleAppForeground()
        viewModel.handleAppBackground()
        viewModel.handleAppForeground()
        for _ in 0..<20 where viewModel.isBusy {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(fetcher.fetchCount, 1)
        // 上次检查拨到 12 小时前再回前台：再查一次。
        configuration.sourceUpdateLastCheckAt =
            Date().addingTimeInterval(-12 * 60 * 60)
        viewModel.handleAppBackground()
        viewModel.handleAppForeground()
        for _ in 0..<200 where viewModel.isBusy {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(fetcher.fetchCount, 2)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testCheckFailureRecomputesUpdatesFromCache() async throws {
        // 先成功添加源并检出更新，再换失败抓取检查：
        // 全部源失败抛错，但更新列表按旧缓存重算保留。
        let url = URL(string: "https://example.com/apps.json")!
        let persistence = makePersistence()
        let installed = [
            InstalledAppVersion(
                bundleIdentifier: "com.example.app", version: "1.0"
            )
        ]
        let good = SourceManagerStoreImpl(
            persistence: persistence,
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            configuration: makeConfiguration(),
            installedVersionsProvider: { installed }
        )
        try await good.addSource(url: url)
        XCTAssertEqual(good.updates.count, 1)
        let failing = SourceManagerStoreImpl(
            persistence: persistence,
            fetcher: StubFetcher(error: AppError.network(reason: "桩失败")),
            configuration: makeConfiguration(),
            installedVersionsProvider: { installed }
        )
        do {
            try await failing.checkForUpdates()
            XCTFail("全部源失败应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "network")
        }
        XCTAssertEqual(failing.updates.map(\.latestVersion), ["2.0"])
    }

    // MARK: - 可更新列表组装

    func testUpdateListAssemblyDedupesSortsAndCarriesInstalledID() {
        func record(
            id: String,
            apps: [(String, String, String)]
        ) -> SourceRecord {
            SourceRecord(
                id: id,
                sourceURL: URL(string: "https://\(id)")!,
                name: id,
                apps: apps.map { name, bundleID, version in
                    SourceApp(
                        name: name,
                        bundleIdentifier: bundleID,
                        versions: [SourceAppVersion(
                            version: version,
                            downloadURL: URL(
                                string: "https://example.com/\(bundleID)-\(version).ipa"
                            )!
                        )]
                    )
                }
            )
        }
        let installed = [
            InstalledAppVersion(
                bundleIdentifier: "com.example.beta.resigned",
                originalBundleIdentifier: "com.example.beta",
                version: "1.0"
            ),
            InstalledAppVersion(
                bundleIdentifier: "com.example.alpha", version: "1.0"
            ),
            // 已是最新：不进列表。
            InstalledAppVersion(
                bundleIdentifier: "com.example.current", version: "3.0"
            ),
            // 源里没有：不进列表。
            InstalledAppVersion(
                bundleIdentifier: "com.example.absent", version: "1.0"
            ),
        ]
        let sources = [
            record(id: "a.example.com/apps.json", apps: [
                ("Beta", "com.example.beta", "2.0"),
                ("Alpha", "com.example.alpha", "1.5"),
                ("Current", "com.example.current", "3.0"),
            ]),
            // 同一应用多源：取版本最高者（Beta 2.1 胜 2.0）。
            record(id: "b.example.com/apps.json", apps: [
                ("Beta", "com.example.beta", "2.1"),
                ("Alpha", "com.example.alpha", "1.4"),
            ]),
        ]
        let updates = SourceUpdateDetector.updates(
            installed: installed,
            sources: sources,
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        // 按名称排序、去重、只留真更新。
        XCTAssertEqual(updates.map(\.appName), ["Alpha", "Beta"])
        XCTAssertEqual(updates.map(\.latestVersion), ["1.5", "2.1"])
        XCTAssertEqual(updates.map(\.installedVersion), ["1.0", "1.0"])
        // 已装记录 ID 随条目携带（首页客人卡匹配重签 ID）。
        XCTAssertEqual(
            updates.last?.installedBundleIdentifier,
            "com.example.beta.resigned"
        )
        XCTAssertEqual(updates.last?.sourceID, "b.example.com/apps.json")
    }

    // MARK: - Bundle ID 匹配（侧载重签后缀 / 客人原始 ID）

    func testBundleIDMatcherExactAndCaseInsensitive() {
        func installed(_ id: String) -> InstalledAppVersion {
            InstalledAppVersion(bundleIdentifier: id, version: "1.0")
        }
        // 客人记录 ID 即原始 ID：精确匹配（首页箭头口径）。
        XCTAssertEqual(
            SourceBundleIDMatcher.matchQuality(
                installed: installed("com.example.app"),
                sourceBundleIdentifier: "com.example.app"
            ),
            .exact
        )
        // 大小写不敏感（源 / 记录任一侧大小写不同）。
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: installed("Com.Example.App"),
            sourceBundleIdentifier: "com.example.app"
        ))
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: installed("com.example.app"),
            sourceBundleIdentifier: "COM.EXAMPLE.APP"
        ))
        // 前缀形似但组件不同：不匹配。
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed("com.example.application"),
            sourceBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed("com.example.app2"),
            sourceBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed("com.example"),
            sourceBundleIdentifier: "com.example.app"
        ))
        // 畸形 ID 不匹配、不崩。
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed(""),
            sourceBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed("com..app"),
            sourceBundleIdentifier: "com.example.app"
        ))
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: installed("com.example.app"),
            sourceBundleIdentifier: ""
        ))
    }

    func testBundleIDMatcherStripsTeamSuffix() {
        func installed(_ id: String) -> InstalledAppVersion {
            InstalledAppVersion(
                bundleIdentifier: id, target: .sideloaded, version: "1.0"
            )
        }
        // 侧载重签 ID = 原始 ID + "." + 10 位团队 ID：
        // 剥后缀弱匹配（原始 ID 列未落盘时的唯一通路）。
        XCTAssertEqual(
            SourceBundleIDMatcher.matchQuality(
                installed: installed("com.example.app.ABCDE12345"),
                sourceBundleIdentifier: "com.example.app"
            ),
            .teamSuffixStripped
        )
        // 团队后缀大小写不敏感，源 ID 大小写亦然。
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: installed("com.example.app.abcde12345"),
            sourceBundleIdentifier: "Com.Example.App"
        ))
        // 重签 ID 单独携带（记录 ID 为原始 ID）同样匹配。
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: InstalledAppVersion(
                bundleIdentifier: "com.example.other",
                resignedBundleIdentifier: "com.example.app.ABCDE12345",
                target: .sideloaded,
                version: "1.0"
            ),
            sourceBundleIdentifier: "com.example.app"
        ))
    }

    func testBundleIDMatcherDoesNotStripExtensionIDs() {
        func matches(_ id: String) -> Bool {
            SourceBundleIDMatcher.matches(
                installed: InstalledAppVersion(
                    bundleIdentifier: id, version: "1.0"
                ),
                sourceBundleIdentifier: "com.example.app"
            )
        }
        // 扩展 ID 不误剥：普通扩展后缀。
        XCTAssertFalse(matches("com.example.app.widget"))
        XCTAssertFalse(matches("com.example.app.shareextension"))
        // 恰 10 位的已知扩展后缀不当团队 ID。
        XCTAssertFalse(matches("com.example.app.livewidget"))
        XCTAssertFalse(matches("com.example.app.LiveWidget"))
        // 重签扩展形态（原始.TEAMID.widget）后缀含点，
        // 不匹配主应用。
        XCTAssertFalse(matches("com.example.app.ABCDE12345.widget"))
        // 后缀长度非 10 / 含非字母数字：不剥。
        XCTAssertFalse(matches("com.example.app.ABCDE1234"))
        XCTAssertFalse(matches("com.example.app.ABCDE123456"))
        XCTAssertFalse(matches("com.example.app.ABCDE-2345"))
        XCTAssertFalse(matches("com.example.app.ABCDE_2345"))
    }

    func testBundleIDMatcherOriginalIDIsAuthoritative() {
        // 原始 ID 携带时按它匹配（记录 ID 是重签形态）。
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: InstalledAppVersion(
                bundleIdentifier: "com.example.app.ABCDE12345",
                originalBundleIdentifier: "com.example.app",
                target: .sideloaded,
                version: "1.0"
            ),
            sourceBundleIdentifier: "com.example.app"
        ))
        // 原始 ID 本身带团队后缀时剥后缀匹配。
        XCTAssertTrue(SourceBundleIDMatcher.matches(
            installed: InstalledAppVersion(
                bundleIdentifier: "com.example.app.ABCDE12345",
                originalBundleIdentifier: "com.example.app.ABCDE12345",
                target: .sideloaded,
                version: "1.0"
            ),
            sourceBundleIdentifier: "com.example.app"
        ))
        // 原始 ID 指向别的应用时，记录 ID 与源 ID 形似
        // 也不认（不串应用）。
        XCTAssertFalse(SourceBundleIDMatcher.matches(
            installed: InstalledAppVersion(
                bundleIdentifier: "com.example.app.ABCDE12345",
                originalBundleIdentifier: "com.example.other",
                target: .sideloaded,
                version: "1.0"
            ),
            sourceBundleIdentifier: "com.example.app"
        ))
    }

    // MARK: - 客人 / 侧载更新分开展示

    private func updateSource(
        apps: [(String, String, String)]
    ) -> SourceRecord {
        SourceRecord(
            id: "example.com/apps.json",
            sourceURL: URL(string: "https://example.com/apps.json")!,
            name: "Example",
            apps: apps.map { name, bundleID, version in
                SourceApp(
                    name: name,
                    bundleIdentifier: bundleID,
                    versions: [SourceAppVersion(
                        version: version,
                        downloadURL: URL(
                            string: "https://example.com/\(bundleID).ipa"
                        )!
                    )]
                )
            }
        )
    }

    func testGuestUpdateExcludedFromSideloadedUpdates() {
        // 真机形态：客人应用 1.3.1、源内 1.3.2。客人
        // 更新进全量列表（首页箭头 / 源页），不进侧载页。
        let updates = SourceUpdateDetector.updates(
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.insav",
                    target: .guest,
                    version: "1.3.1"
                ),
            ],
            sources: [updateSource(apps: [
                ("INSAV", "com.example.insav", "1.3.2"),
            ])],
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.installedTarget, .guest)
        XCTAssertTrue(
            SourceUpdateDetector.sideloadedUpdates(from: updates)
                .isEmpty
        )
    }

    func testSideloadedResignedIDMatchesSourceUpdate() {
        // 侧载记录 ID 带团队后缀、原始 ID 未落盘：
        // 剥后缀匹配到源更新，且进侧载页列表。
        let updates = SourceUpdateDetector.updates(
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .sideloaded,
                    version: "1.0"
                ),
            ],
            sources: [updateSource(apps: [
                ("App", "com.example.app", "1.1"),
            ])],
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(
            updates.first?.installedBundleIdentifier,
            "com.example.app.ABCDE12345"
        )
        XCTAssertEqual(
            SourceUpdateDetector.sideloadedUpdates(from: updates)
                .map(\.latestVersion),
            ["1.1"]
        )
    }

    func testGuestAndSideloadedSameAppAreSeparateUpdates() {
        // 同一应用客人版与侧载版并存、版本不同：两条
        // 独立更新，侧载页只见侧载那条（版本不串）。
        let updates = SourceUpdateDetector.updates(
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app",
                    target: .guest,
                    version: "1.0"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .sideloaded,
                    version: "1.1"
                ),
            ],
            sources: [updateSource(apps: [
                ("App", "com.example.app", "1.2"),
            ])],
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(Set(updates.map(\.id)).count, 2)
        let sideloaded = SourceUpdateDetector
            .sideloadedUpdates(from: updates)
        XCTAssertEqual(sideloaded.count, 1)
        XCTAssertEqual(sideloaded.first?.installedVersion, "1.1")
        // 首页客人卡按客人记录 ID 查，命中客人条目
        //（已装版本 1.0），不串侧载条目。
        let guest = updates.first {
            $0.installedBundleIdentifier == "com.example.app"
        }
        XCTAssertEqual(guest?.installedVersion, "1.0")
        XCTAssertEqual(guest?.installedTarget, .guest)
    }

    func testExactMatchBeatsTeamSuffixStrip() {
        // 原始 ID 末段恰为 10 位的应用：与源内同名 ID
        // 精确匹配时，不被剥后缀误认成另一源应用。
        let updates = SourceUpdateDetector.updates(
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .guest,
                    version: "1.0"
                ),
            ],
            sources: [updateSource(apps: [
                ("Short", "com.example.app", "9.9"),
                ("Long", "com.example.app.ABCDE12345", "2.0"),
            ])],
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        XCTAssertEqual(updates.map(\.appName), ["Long"])
        XCTAssertEqual(updates.first?.latestVersion, "2.0")
    }

    func testUnknownTargetUpdateNotShownAsSideloaded() {
        // 目标未知（旧记录 / 手工构造）不冒充侧载。
        let updates = SourceUpdateDetector.updates(
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app", version: "1.0"
                ),
            ],
            sources: [updateSource(apps: [
                ("App", "com.example.app", "1.1"),
            ])],
            betaUpdatesEnabled: false,
            betaTrack: "nightly"
        )
        XCTAssertEqual(updates.count, 1)
        XCTAssertTrue(
            SourceUpdateDetector.sideloadedUpdates(from: updates)
                .isEmpty
        )
    }

    func testStoreUpdateLookupPrefersGuestRecord() async throws {
        // Store 级：客人 + 侧载双条目时，按客人记录 ID
        // 查（首页箭头）命中客人条目；ViewModel 侧载
        // 列表只含侧载条目。
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app",
                    target: .guest,
                    version: "1.0"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.app.ABCDE12345",
                    target: .sideloaded,
                    version: "1.5"
                ),
            ]
        )
        try await store.addSource(url: url)
        XCTAssertEqual(store.updates.count, 2)
        XCTAssertEqual(
            store.update(forBundleIdentifier: "com.example.app")?
                .installedVersion,
            "1.0"
        )
        XCTAssertEqual(
            store.update(
                forBundleIdentifier: "com.example.app.abcde12345"
            )?.installedVersion,
            "1.5"
        )
        let viewModel = SourceManagerViewModel(store: store)
        XCTAssertEqual(viewModel.updates.count, 2)
        XCTAssertEqual(
            viewModel.sideloadedUpdates.map(\.installedVersion),
            ["1.5"]
        )
    }

    func testUpdateSectionDataExcludesGuestIncludesResignedSideloaded() async throws {
        // 更新区（MyApps / 源页底部）共用 ViewModel 的
        // sideloadedUpdates：容器应用（如 INSAV 1.3.1→
        // 1.3.2）不进更新区；侧载记录 ID 带团队后缀、
        // 与源内原始 ID 不一致时剥后缀匹配后进更新区。
        let apps = """
        [{"name": "INSAV", "bundleIdentifier": "com.example.insav",
          "versions": [{"version": "1.3.2",
            "downloadURL": "https://example.com/insav.ipa"}]},
         {"name": "Side", "bundleIdentifier": "com.example.side",
          "versions": [{"version": "2.0",
            "downloadURL": "https://example.com/side.ipa"}]}]
        """
        let url = URL(string: "https://example.com/apps.json")!
        let store = makeStore(
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: apps)
            ]),
            installed: [
                InstalledAppVersion(
                    bundleIdentifier: "com.example.insav",
                    target: .guest,
                    version: "1.3.1"
                ),
                InstalledAppVersion(
                    bundleIdentifier: "com.example.side.ABCDE12345",
                    target: .sideloaded,
                    version: "1.0"
                ),
            ]
        )
        try await store.addSource(url: url)
        let viewModel = SourceManagerViewModel(store: store)
        XCTAssertEqual(viewModel.updates.count, 2)
        XCTAssertEqual(
            viewModel.sideloadedUpdates.map(\.appName), ["Side"]
        )
        XCTAssertEqual(
            viewModel.sideloadedUpdates.first?
                .installedBundleIdentifier,
            "com.example.side.ABCDE12345"
        )
    }

    // MARK: - 更新徽标进度状态

    func testUpdateBadgeProgressState() {
        // 未在更新：箭头态，与下载进度无关。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: false,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 500, totalBytes: 1000)
                ]
            ),
            .available
        )
        // 更新中 + 单个下载任务：真实进度归属明确。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 420, totalBytes: 1000)
                ]
            ),
            .updating(progress: 0.42)
        )
        // 进度夹到 0...1。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 1700, totalBytes: 1000)
                ]
            ),
            .updating(progress: 1)
        )
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: -200, totalBytes: 1000)
                ]
            ),
            .updating(progress: 0)
        )
        // 更新中但无下载任务（签名 / 安装阶段）：不定进度。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true, downloadProgressByTask: [:]
            ),
            .updating(progress: nil)
        )
        // 多个下载任务归属不明：不定进度，不造假。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 300, totalBytes: 1000),
                    UUID(): DownloadTaskProgress(writtenBytes: 800, totalBytes: 1000),
                ]
            ),
            .updating(progress: nil)
        )
        // 总长未知（服务端未给 Content-Length）按不定进度处理。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 300, totalBytes: nil)
                ]
            ),
            .updating(progress: nil)
        )
        // 总长为 0 同样不定（不除零、不造假）。
        XCTAssertEqual(
            SourceUpdateBadge.state(
                isUpdating: true,
                downloadProgressByTask: [
                    UUID(): DownloadTaskProgress(writtenBytes: 0, totalBytes: 0)
                ]
            ),
            .updating(progress: nil)
        )
    }

    func testUpdateBadgeLayoutAnchorAndVisibility() {
        // 图标下方中间，与关闭角标（右上角）锚点
        // 互不冲突（左侧呼吸灯已去除）。
        XCTAssertEqual(
            AppCard.RunningBadgeLayout.updateBadgeAnchor,
            CGPoint(x: 0.5, y: 1)
        )
        XCTAssertNotEqual(
            AppCard.RunningBadgeLayout.updateBadgeAnchor,
            AppCard.RunningBadgeLayout.closeBadgeAnchor
        )
        XCTAssertFalse(AppCard.RunningBadgeLayout.showsUpdateBadge(
            state: nil, hasUpdateAction: true
        ))
        // 可更新态无动作不渲染假按钮；更新中进度条
        // 只呈现，无动作也显示。
        XCTAssertFalse(AppCard.RunningBadgeLayout.showsUpdateBadge(
            state: .available, hasUpdateAction: false
        ))
        XCTAssertTrue(AppCard.RunningBadgeLayout.showsUpdateBadge(
            state: .available, hasUpdateAction: true
        ))
        XCTAssertTrue(AppCard.RunningBadgeLayout.showsUpdateBadge(
            state: .updating(progress: nil), hasUpdateAction: false
        ))
    }

    func testRefreshFailureRecordedOnRow() async throws {
        let url = URL(string: "https://example.com/apps.json")!
        let persistence = makePersistence()
        let good = SourceManagerStoreImpl(
            persistence: persistence,
            fetcher: StubFetcher(responses: [
                url.absoluteString: sourceJSON(apps: exampleAppJSON)
            ]),
            configuration: makeConfiguration(),
            installedVersionsProvider: { [] }
        )
        try await good.addSource(url: url)
        let failing = SourceManagerStoreImpl(
            persistence: persistence,
            fetcher: StubFetcher(error: AppError.network(reason: "桩失败")),
            configuration: makeConfiguration(),
            installedVersionsProvider: { [] }
        )
        do {
            try await failing.refreshSource(sourceID: "example.com/apps.json")
            XCTFail("刷新失败应抛错")
        } catch {
            XCTAssertEqual((error as? AppError)?.code, "network")
        }
        let row = failing.snapshot.sources.first { $0.id == "example.com/apps.json" }
        XCTAssertNotNil(row?.lastRefreshError)
        // 旧应用缓存保留，不清空。
        XCTAssertEqual(row?.appCount, 1)
    }
}

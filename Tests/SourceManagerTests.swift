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

    func testInstallDirectToGuestWhenPromptDisabled() async throws {
        let configuration = makeConfiguration()
        configuration.promptInstallTarget = false
        let installer = StubInstallationService()
        let store = makeStore(
            configuration: configuration, installationService: installer
        )
        let pending = try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json"
        )
        XCTAssertNil(pending)
        XCTAssertEqual(installer.requests.count, 1)
        XCTAssertEqual(installer.requests.first?.target, .guest)
        XCTAssertEqual(
            installer.requests.first?.sourceURL.absoluteString,
            "https://example.com/app-2.0.ipa"
        )
    }

    func testInstallNeedsChoiceWhenPromptEnabled() async throws {
        let configuration = makeConfiguration()
        configuration.promptInstallTarget = true
        let installer = StubInstallationService()
        // database 为 nil → 计数未知 → needsChoice（D-11 语义）。
        let store = makeStore(
            configuration: configuration, installationService: installer
        )
        let pending = try await store.beginInstall(
            app: exampleApp(), sourceID: "example.com/apps.json"
        )
        let choice = try XCTUnwrap(pending)
        XCTAssertTrue(installer.requests.isEmpty)
        // 取消：不安装。
        store.cancelPendingInstall(choice)
        XCTAssertTrue(installer.requests.isEmpty)
        // 选定侧载：按所选目标走管线。
        try await store.install(choice, target: .sideloaded)
        XCTAssertEqual(installer.requests.first?.target, .sideloaded)
    }

    func testInstallWithoutServiceThrowsHonestly() async {
        let configuration = makeConfiguration()
        configuration.promptInstallTarget = false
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

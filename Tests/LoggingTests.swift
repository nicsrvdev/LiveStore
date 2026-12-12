// LoggingTests.swift — P8-023 日志接线审计与修复测试
//
// 覆盖：最低级别过滤（默认 info / 注入配置 / UserDefaults 来源）、
// warning 及以上去重限频、弹窗错误入日志（含签名失败真实路径与
// ObjC 启动核心 defaults 中转路径）、脱敏（Apple ID / token /
// 密码不落日志）、automation 降噪决策（通知未授权、BGTask
// 错误 3）。日志出口经注入 sink 捕获，不读 OSLogStore。

import BackgroundTasks
import Foundation
import UserNotifications
import XCTest

@testable import LiveStore

final class LoggingTests: XCTestCase {

    /// sink 捕获器（锁保护）。
    private final class EntryRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var entries: [LogEntry] = []

        func record(_ entry: LogEntry) {
            lock.withLock { entries.append(entry) }
        }
    }

    /// 可推进的假时钟（去重窗口测试）。
    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_700_000_000)

        func now() -> Date { lock.withLock { current } }

        func advance(_ seconds: TimeInterval) {
            lock.withLock { current = current.addingTimeInterval(seconds) }
        }
    }

    private func makeLogger(
        configuration: LogConfiguration,
        recorder: EntryRecorder
    ) -> UnifiedLogger {
        UnifiedLogger(configuration: configuration) { entry in
            recorder.record(entry)
        }
    }

    // MARK: - 分级过滤

    func testMinimumLevelFiltersBelowThreshold() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.warning), recorder: recorder
        )
        logger.debug("d", category: .core)
        logger.info("i", category: .core)
        logger.notice("n", category: .core)
        logger.warning("w", category: .core)
        logger.error("e", category: .core)
        logger.fault("f", category: .core)
        XCTAssertEqual(
            recorder.entries.map(\.level), [.warning, .error, .fault]
        )
    }

    func testDefaultConfigurationIsInfoAndDropsDebug() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: LogConfiguration(), recorder: recorder
        )
        logger.debug("d", category: .core)
        logger.info("i", category: .core)
        XCTAssertEqual(recorder.entries.map(\.level), [.info])
        XCTAssertEqual(
            recorder.entries.first?.message, "[core] [info] i"
        )
    }

    func testUserDefaultsConfigurationReadsLevelKey() throws {
        let suiteName = "LoggingTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 未写键：回落 info。
        XCTAssertEqual(
            LogConfiguration.userDefaults(defaults).minimumLevel(), .info
        )
        // 写入合法级别：现读生效（设置 UI 接线口径）。
        defaults.set(
            LogLevel.error.rawValue,
            forKey: UnifiedLogger.minimumLevelDefaultsKey
        )
        XCTAssertEqual(
            LogConfiguration.userDefaults(defaults).minimumLevel(), .error
        )
        // 非法值：回落 info，不崩。
        defaults.set(
            "verbose", forKey: UnifiedLogger.minimumLevelDefaultsKey
        )
        XCTAssertEqual(
            LogConfiguration.userDefaults(defaults).minimumLevel(), .info
        )
    }

    func testLogLevelOrdering() {
        XCTAssertLessThan(LogLevel.debug, .info)
        XCTAssertLessThan(LogLevel.info, .notice)
        XCTAssertLessThan(LogLevel.notice, .warning)
        XCTAssertLessThan(LogLevel.warning, .error)
        XCTAssertLessThan(LogLevel.error, .fault)
    }

    /// os_log 的 debug / info 不持久化、OSLogStore 读不到：
    /// 出口必须把两者抬到 notice 落盘（真实级别在消息
    /// 前缀），否则最低级别选到调试也看不到 info 条目
    /// （P8-022 客人签名结构自检真机缺失）。
    func testPersistedLevelFloorsDebugAndInfoToNotice() {
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .debug), .notice)
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .info), .notice)
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .notice), .notice)
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .warning), .warning)
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .error), .error)
        XCTAssertEqual(UnifiedLogger.persistedLevel(for: .fault), .fault)
    }

    /// 客人签名结构自检是关键诊断：默认最低级别（info）
    /// 下必须以 warning 记录（此前 info/debug，错误日志页
    /// 看不到）。注入签名步成功但主可执行无可解析签名时
    /// 同样要留下 warning，而不是静默。
    func testGuestSignatureStructureDiagnosticLoggedAsWarning() async throws {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("imported-cert".utf8),
password: "test" + "pass",
            identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()
        let hostProfileURL = try makeHostProfile()
        let adapter = SideSignAdapterImpl(
            store: store,
            logger: logger,
            hostProvisioningProfileURLProvider: { hostProfileURL },
            guestBundleSignerOverride: { _, _, _, _ in }
        )
        try await adapter.signGuestAppBundle(
            appURL: guestURL, certificateIdentifier: "cert-1"
        )
        let diagnostics = recorder.entries.filter {
            $0.message.contains("客人签名结构自检")
        }
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertEqual(diagnostics.first?.level, .warning)
        XCTAssertEqual(diagnostics.first?.category, .signing)
    }

    // MARK: - 去重限频

    func testRepeatedWarningsDedupedWithinWindowAndMergedAfter() {
        let recorder = EntryRecorder()
        let clock = FakeClock()
        let logger = makeLogger(
            configuration: .fixed(.debug, dedupeWindow: 60) {
                clock.now()
            },
            recorder: recorder
        )
        // 同一 warning 连记 3 次：窗口内只落第一条。
        for _ in 0..<3 {
            logger.warning("到期警告调度失败", category: .automation)
        }
        XCTAssertEqual(recorder.entries.count, 1)

        // 不同文案不去重；info 不去重。
        logger.warning("后台刷新调度失败", category: .automation)
        logger.info("到期警告调度失败", category: .automation)
        logger.info("到期警告调度失败", category: .automation)
        XCTAssertEqual(recorder.entries.count, 4)

        // 窗口过后同文案再来：放行并报告合并条数。
        clock.advance(61)
        logger.warning("到期警告调度失败", category: .automation)
        XCTAssertEqual(recorder.entries.count, 5)
        XCTAssertTrue(
            recorder.entries.last?.message
                .contains("(+2 duplicates suppressed)") ?? false
        )
    }

    func testDedupeWindowZeroDisablesDedupe() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.debug, dedupeWindow: 0),
            recorder: recorder
        )
        logger.error("same", category: .core)
        logger.error("same", category: .core)
        XCTAssertEqual(recorder.entries.count, 2)
    }

    // MARK: - 弹窗错误入日志 + 脱敏

    func testPresentedErrorLogsDomainCodeAndRedactsSecrets() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        let error = NSError(
            domain: "TestSigningDomain",
            code: 9120,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "login failed for user@example.com "
                    + "password=hunter2 token=abc123 "
                    + "Bearer eyJhbGciOiJIUzI1NiJ9.payload"
            ]
        )
        logger.error(error, context: "签名失败", category: .signing)

        XCTAssertEqual(recorder.entries.count, 1)
        let message = recorder.entries[0].message
        XCTAssertEqual(recorder.entries[0].level, .error)
        XCTAssertEqual(recorder.entries[0].category, .signing)
        XCTAssertTrue(message.contains("[TestSigningDomain 9120]"))
        XCTAssertTrue(message.contains("签名失败"))
        // Apple ID 全文 / 密码 / token 一律不落日志。
        XCTAssertFalse(message.contains("user@example.com"))
        XCTAssertFalse(message.contains("hunter2"))
        XCTAssertFalse(message.contains("abc123"))
        XCTAssertFalse(message.contains("eyJhbGciOiJIUzI1NiJ9"))
        XCTAssertTrue(message.contains("<redacted-email>"))
    }

    func testAppErrorLogsStableCode() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        logger.error(
            AppError.signing(reason: "certificate expired"),
            context: "安装失败",
            category: .core
        )
        XCTAssertEqual(recorder.entries.count, 1)
        XCTAssertTrue(
            recorder.entries[0].message.contains("[AppError/signing]")
        )
        XCTAssertTrue(
            recorder.entries[0].message.contains("certificate expired")
        )
    }

    func testPresentedMessageLogsAtErrorAndWarning() {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        logger.error(
            presentedMessage: "App bundle not found",
            context: "客人启动失败（启动核心）",
            category: .runtime
        )
        logger.warning(
            presentedMessage: "cancelled",
            context: "受保护应用验证取消",
            category: .runtime
        )
        XCTAssertEqual(
            recorder.entries.map(\.level), [.error, .warning]
        )
        XCTAssertTrue(
            recorder.entries[0].message.contains("App bundle not found")
        )
    }

    // MARK: - 签名失败真实路径入日志

    /// 内存证书存储替身（不碰 Keychain）。
    private final class InMemoryCertificateStore: CertificateStore,
        @unchecked Sendable
    {
        private let lock = NSLock()
        private var certificates: [String: Data] = [:]

        func saveCertificate(
            p12Data: Data, password: String, identifier: String
        ) async throws {
            lock.withLock { certificates[identifier] = p12Data }
        }

        func loadCertificate(identifier: String) async throws -> Data {
            guard let data = lock.withLock({ certificates[identifier] })
            else {
                throw AppError.storage(reason: "no such certificate")
            }
            return data
        }

        func loadCertificatePassword(identifier: String) async throws
            -> String
        {
            ""
        }

        func deleteCertificate(identifier: String) async throws {
            lock.withLock { certificates.removeValue(forKey: identifier) }
        }

        func listCertificateIdentifiers() async throws -> [String] {
            lock.withLock { Array(certificates.keys) }
        }
    }

    private func makeGuestApp() throws -> URL {
        let appURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "Guest-\(UUID().uuidString).app", isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: appURL, withIntermediateDirectories: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: appURL)
        }
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.guest",
            "CFBundleName": "Guest",
            "CFBundleExecutable": "Guest",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0
        )
        try data.write(to: appURL.appendingPathComponent("Info.plist"))
        return appURL
    }

    private func makeHostProfile() throws -> URL {
        let plist: [String: Any] = [
            "Name": "Host Test Profile",
            "UUID": "12345678-1234-1234-1234-1234567890AB",
            "TeamIdentifier": ["TESTTEAM01"],
            "TeamName": "Test Team",
            "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": Date().addingTimeInterval(7 * 24 * 3600),
            "Entitlements": [
                "application-identifier": "TESTTEAM01.com.example.host",
                "com.apple.developer.team-identifier": "TESTTEAM01",
                "get-task-allow": true,
            ],
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0
        )
        let data = Data([0x30, 0x82, 0x00, 0x00]) + plistData
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "embedded-\(UUID().uuidString).mobileprovision"
            )
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 客人签名步抛错（弹窗呈现的签名失败）必须同时进 error
    /// 日志，含错误域 / 码（P8-023，此前只记 debug、默认
    /// info 过滤下错误日志页看不到）。
    func testGuestSigningFailureIsLoggedAsError() async throws {
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        let store = InMemoryCertificateStore()
        try await store.saveCertificate(
            p12Data: Data("imported-cert".utf8),
            password: "",
            identifier: "cert-1"
        )
        let guestURL = try makeGuestApp()
        let hostProfileURL = try makeHostProfile()
        let adapter = SideSignAdapterImpl(
            store: store,
            logger: logger,
            hostProvisioningProfileURLProvider: { hostProfileURL },
            guestBundleSignerOverride: { _, _, _, _ in
                throw NSError(
                    domain: "TestGuestSigningDomain",
                    code: 42,
                    userInfo: [
                        NSLocalizedDescriptionKey: "signing blew up"
                    ]
                )
            }
        )

        do {
            try await adapter.signGuestAppBundle(
                appURL: guestURL, certificateIdentifier: "cert-1"
            )
            XCTFail("应抛出错误，实际未抛出")
        } catch {
            XCTAssertEqual((error as NSError).code, 42)
        }

        let errors = recorder.entries.filter { $0.level == .error }
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(errors.first?.category, .signing)
        XCTAssertTrue(
            errors.first?.message.contains("客人签名失败") ?? false
        )
        XCTAssertTrue(
            errors.first?.message
                .contains("[TestGuestSigningDomain 42]") ?? false
        )
    }

    // MARK: - ObjC 启动核心错误经 defaults 中转入日志

    private final class StubRuntimeService: RuntimeService,
        @unchecked Sendable
    {
        func launchGuest(bundleID: String) async throws {}
        func launchGuest(bundleID: String, mode: GuestLaunchMode) async throws {}
        func forceResignGuest(bundleID: String) async throws {}
        func terminateGuest(bundleID: String) async throws {}
        func guestState(bundleID: String) async throws -> ContainerState {
            .notRunning
        }
        func listGuests() async throws -> [GuestApp] { [] }
    }

    private final class StubMultitaskService: MultitaskService,
        @unchecked Sendable
    {
        var windowMode: MultitaskWindowMode { get async { .virtual } }
        func setWindowMode(_ mode: MultitaskWindowMode) async throws {}
        func isMultitasking() async -> Bool { false }
        func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool {
            false
        }
        func openAppOnStage(bundleID: String) async throws {}
        func closeAppOnStage(bundleID: String) async throws {}
    }

    private final class StubJITService: JITService, @unchecked Sendable {
        func enableJIT(bundleID: String, tool: JITTool) async throws {}
        func jitStatus(bundleID: String) async throws -> JITStatus {
            JITStatus(isEnabled: false, tool: .disabled)
        }
        func disableJIT(bundleID: String) async throws {}
    }

    /// LCBootstrap 的 appError 经 UserDefaults `error` 键中转：
    /// handleLaunchEntry 弹窗的同时必须落 error 日志。
    @MainActor
    func testBootstrapLaunchErrorIsLoggedAndPresented() async throws {
        let suiteName = "LoggingTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "LoggingTests-\(UUID().uuidString)", isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: tempRoot, withIntermediateDirectories: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        let paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent(
                "Documents", isDirectory: true
            ),
            groupRoot: tempRoot.appendingPathComponent(
                "Group", isDirectory: true
            )
        )
        let recorder = EntryRecorder()
        let logger = makeLogger(
            configuration: .fixed(.info), recorder: recorder
        )
        let appState = AppState()
        let store = RuntimeManagerStoreImpl(
            runtimeService: StubRuntimeService(),
            multitaskService: StubMultitaskService(),
            jitService: StubJITService(),
            launchEntry: GuestLaunchEntry(defaults: defaults, paths: paths),
            paths: paths,
            appState: appState,
            logger: logger
        )
        defaults.set(
            "App bundle not found! Unable to read LCAppInfo.plist.",
            forKey: GuestLaunchEntry.Keys.launchError
        )

        await store.handleLaunchEntry()

        XCTAssertEqual(
            appState.lastLaunchError,
            "App bundle not found! Unable to read LCAppInfo.plist."
        )
        XCTAssertNil(
            GuestLaunchEntry(defaults: defaults, paths: paths)
                .readLaunchError()
        )
        let errors = recorder.entries.filter { $0.level == .error }
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(errors.first?.category, .runtime)
        XCTAssertTrue(
            errors.first?.message.contains("LCAppInfo.plist") ?? false
        )
    }

    // MARK: - Automation 降噪决策

    func testExpiryWarningSchedulingSkippedWhenNotAuthorized() {
        // 已授权 + 开关开 + 有过期日：调度。
        XCTAssertTrue(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .authorized,
                isEnabled: true, hasExpiry: true
            )
        )
        XCTAssertTrue(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .provisional,
                isEnabled: true, hasExpiry: true
            )
        )
        // 未授权 / 未决定：静默跳过（不调度、不 warning）。
        XCTAssertFalse(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .denied,
                isEnabled: true, hasExpiry: true
            )
        )
        XCTAssertFalse(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .notDetermined,
                isEnabled: true, hasExpiry: true
            )
        )
        // 开关关 / 无过期日：不调度。
        XCTAssertFalse(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .authorized,
                isEnabled: false, hasExpiry: true
            )
        )
        XCTAssertFalse(
            RenewalNotificationService.shouldScheduleExpiryWarnings(
                authorizationStatus: .authorized,
                isEnabled: true, hasExpiry: false
            )
        )
    }

    func testNotAuthorizedNotificationErrorClassification() {
        XCTAssertTrue(
            RenewalNotificationService.isNotAuthorizedError(
                NSError(
                    domain: UNErrorDomain,
                    code: UNError.Code.notificationsNotAllowed.rawValue
                )
            )
        )
        XCTAssertFalse(
            RenewalNotificationService.isNotAuthorizedError(
                NSError(domain: UNErrorDomain, code: 999)
            )
        )
        XCTAssertFalse(
            RenewalNotificationService.isNotAuthorizedError(
                NSError(domain: "OtherDomain", code: 1)
            )
        )
    }

    func testBenignBackgroundSchedulingErrorClassification() {
        // 错误 3（notPermitted，未注册/不允许）与错误 1
        // （unavailable）：静默降噪。
        XCTAssertTrue(
            BackgroundTaskServiceImpl.isBenignSchedulingError(
                NSError(domain: BGTaskScheduler.errorDomain, code: 3)
            )
        )
        XCTAssertTrue(
            BackgroundTaskServiceImpl.isBenignSchedulingError(
                NSError(domain: BGTaskScheduler.errorDomain, code: 1)
            )
        )
        // 错误 2（tooManyPendingTaskRequests）：仍记 warning。
        XCTAssertFalse(
            BackgroundTaskServiceImpl.isBenignSchedulingError(
                NSError(domain: BGTaskScheduler.errorDomain, code: 2)
            )
        )
        XCTAssertFalse(
            BackgroundTaskServiceImpl.isBenignSchedulingError(
                NSError(domain: "OtherDomain", code: 3)
            )
        )
    }

    // MARK: - 整份日志导出（srv 2026-12-10）

    /// 整份导出：全部条目不去重、不筛选，时间正序，
    /// 文件头注明条数、时间范围与 24 h / 2000 读取上限。
    func testFullErrorLogTextKeepsDuplicatesOldestFirst() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            ErrorLogEntry(
                date: base.addingTimeInterval(120), category: "refresh",
                level: .error, message: "重复错误"),
            ErrorLogEntry(
                date: base, category: "ui",
                level: .info, message: "最早一条"),
            ErrorLogEntry(
                date: base.addingTimeInterval(60), category: "refresh",
                level: .error, message: "重复错误"),
            ErrorLogEntry(
                date: base.addingTimeInterval(180), category: "core",
                level: nil, message: "无级别条目"),
        ]
        let text = SettingsDetailViewModel.fullErrorLogText(
            entries: entries, exportedAt: base.addingTimeInterval(3600))
        let lines = text.components(separatedBy: "\n")
        // 文件头 5 行 + 空行 + 4 条原文（重复不折叠、无 ×N）。
        XCTAssertEqual(lines.count, 10)
        XCTAssertTrue(text.contains("4"))
        XCTAssertTrue(text.contains("24"))
        XCTAssertTrue(text.contains("2000"))
        XCTAssertFalse(text.contains("×2"))
        XCTAssertEqual(
            text.components(separatedBy: "重复错误").count - 1, 2)
        // 时间正序：最早一条在重复错误之前，无级别条目最后。
        let body = Array(lines.dropFirst(6))
        XCTAssertTrue(body[0].contains("最早一条"))
        XCTAssertTrue(body[1].contains("重复错误"))
        XCTAssertTrue(body[2].contains("重复错误"))
        XCTAssertTrue(body[3].contains("无级别条目"))
        XCTAssertTrue(body[1].contains("[refresh] [error]"))
    }

    /// 整份导出空日志：文件头如实报 0 条、无时间范围。
    func testFullErrorLogTextEmpty() {
        let text = SettingsDetailViewModel.fullErrorLogText(
            entries: [], exportedAt: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("0"))
        XCTAssertTrue(text.contains("2000"))
    }

    /// 筛选后导出：文件头注明筛选与去重口径，正文折叠行。
    func testFilteredErrorLogTextHeader() {
        let groups = [
            ErrorLogGroup(
                latestDate: Date(timeIntervalSince1970: 1_700_000_000),
                category: "refresh", level: .error,
                message: "重复错误", count: 3),
        ]
        let text = SettingsDetailViewModel.filteredErrorLogText(
            groups: groups, filter: .error,
            exportedAt: Date(timeIntervalSince1970: 1_700_003_600))
        XCTAssertTrue(text.contains("error"))
        XCTAssertTrue(text.contains("重复错误 ×3"))
        XCTAssertTrue(text.contains("2000"))
    }

    /// 导出文件名带日期时间，整份 / 筛选后可区分。
    func testErrorLogExportFileName() throws {
        let date = Date(timeIntervalSince1970: 1_766_000_000)
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)
        XCTAssertEqual(
            SettingsDetailViewModel.errorLogExportFileName(
                scope: .full, date: date, timeZone: utc),
            "LiveStore-Log-\(stamp).txt")
        XCTAssertEqual(
            SettingsDetailViewModel.errorLogExportFileName(
                scope: .filtered, date: date, timeZone: utc),
            "LiveStore-Log-Filtered-\(stamp).txt")
    }

    // MARK: - 日志删除（srv 2026-12-10）

    private func logEntry(
        _ offset: TimeInterval, category: String = "refresh",
        level: LogLevel? = .error, message: String
    ) -> ErrorLogEntry {
        ErrorLogEntry(
            date: Date(timeIntervalSince1970: 1_700_000_000 + offset),
            category: category, level: level, message: message)
    }

    /// 左划删一组：该组全部条目（含重复 ×N）被删，其它组
    /// 不受影响；同文案之后新产生的条目仍会出现。
    func testDeleteLogGroupEntriesOnly() {
        let dupA = logEntry(0, message: "重复错误")
        let dupB = logEntry(60, message: "重复错误")
        let other = logEntry(120, category: "ui", level: .info,
                             message: "另一条")
        var state = ErrorLogDeletionState()
        XCTAssertEqual(state.delete(entries: [dupA, dupB]), 2)
        // 重复删除不重复计数。
        XCTAssertEqual(state.delete(entries: [dupA]), 0)
        XCTAssertEqual(
            state.visible(from: [dupA, dupB, other]), [other])
        let futureSame = logEntry(3600, message: "重复错误")
        XCTAssertEqual(
            state.visible(from: [dupA, futureSame]), [futureSame])
    }

    /// 清除全部水位线：不晚于水位线的条目全删（含恰在
    /// 水位线上的、含筛选未显示的其它级别），之后的保留；
    /// 水位线只进不退。
    func testClearAllLogsWatermark() {
        let before = logEntry(0, message: "清除前")
        let atMark = logEntry(60, category: "ui", level: .debug,
                              message: "水位线上")
        let after = logEntry(120, message: "清除后新日志")
        var state = ErrorLogDeletionState()
        state.clearAll(through: atMark.date)
        XCTAssertEqual(
            state.visible(from: [before, atMark, after]), [after])
        state.clearAll(through: before.date)
        XCTAssertEqual(state.clearedThrough, atMark.date)
        XCTAssertEqual(
            state.visible(from: [before, atMark, after]), [after])
    }

    /// 删除状态落盘往返：保存后重新读取（模拟重进页面 /
    /// 重启后新 ViewModel）过滤口径一致；损坏数据回落空。
    func testErrorLogDeletionStatePersistence() throws {
        let suiteName = "livestore-log-delete-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let deleted = logEntry(0, message: "已删条目")
        let kept = logEntry(60, message: "保留条目")
        var state = ErrorLogDeletionState()
        state.delete(entries: [deleted])
        XCTAssertTrue(SettingsDetailViewModel
            .saveErrorLogDeletionState(state, defaults: defaults))

        let loaded = SettingsDetailViewModel
            .loadErrorLogDeletionState(defaults: defaults)
        XCTAssertEqual(loaded, state)
        XCTAssertEqual(loaded.visible(from: [deleted, kept]), [kept])

        defaults.set(
            Data("not-json".utf8),
            forKey: SettingsDetailViewModel.errorLogDeletionStateKey)
        XCTAssertEqual(
            SettingsDetailViewModel
                .loadErrorLogDeletionState(defaults: defaults),
            ErrorLogDeletionState())
    }

    /// 墓碑键回收：不在本次读取结果内的键被清掉，仍对应
    /// 已读取条目的键保留（防无界增长且不复活已删条目）。
    func testErrorLogDeletionStatePrune() {
        let inWindow = logEntry(0, message: "窗口内已删")
        let outWindow = logEntry(60, message: "窗口外已删")
        var state = ErrorLogDeletionState()
        state.delete(entries: [inWindow, outWindow])
        XCTAssertTrue(state.prune(keepingKeysFor: [inWindow]))
        XCTAssertEqual(state.deletedKeys, [inWindow.deletionKey])
        XCTAssertFalse(state.prune(keepingKeysFor: [inWindow]))
        XCTAssertTrue(state.isDeleted(inWindow))
    }

    /// 导出不含已删：整份导出只喂 visible 条目（与
    /// loadErrorLog 出口同口径），已删文案不进导出文本。
    func testExportExcludesDeletedEntries() {
        let deleted = logEntry(0, message: "不应导出的错误")
        let kept = logEntry(60, message: "应导出的错误")
        var state = ErrorLogDeletionState()
        state.delete(entries: [deleted])
        let text = SettingsDetailViewModel.fullErrorLogText(
            entries: state.visible(from: [deleted, kept]),
            exportedAt: Date(timeIntervalSince1970: 1_700_003_600))
        XCTAssertFalse(text.contains("不应导出的错误"))
        XCTAssertTrue(text.contains("应导出的错误"))
    }

    /// ViewModel 清除全部真落盘：水位线写入注入的
    /// UserDefaults，新实例读回同一状态。
    @MainActor
    func testClearAllErrorLogsPersistsWatermark() throws {
        let suiteName = "livestore-log-clear-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let configuration = Configuration(
            standard: defaults, appGroup: defaults)
        let viewModel = SettingsDetailViewModel(
            configuration: configuration,
            pairingFileStore: PairingFileStore(
                configuration: configuration),
            loopbackProvider: MinimuxerLoopbackProvider(
                configuration: configuration),
            errorLogDefaults: defaults
        )
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        XCTAssertTrue(viewModel.clearAllErrorLogs(now: now))
        let persisted = SettingsDetailViewModel
            .loadErrorLogDeletionState(defaults: defaults)
        XCTAssertEqual(persisted.clearedThrough, now)
        XCTAssertTrue(viewModel.errorLogEntries.isEmpty)
    }

    // MARK: - LogFileStore 文件落盘（P8-069）

    func testLogFileStoreEncodeDecodeRoundTrip() {
        let date = Date(timeIntervalSince1970: 1_700_000_000.25)
        let entry = LogEntry(
            message: "[refresh] [warning] 注入失败\n第二行\t制表 \\t 字面",
            category: .refresh, level: .warning, date: date
        )
        let decoded = LogFileStore.decode(
            String(LogFileStore.encode(entry).dropLast())
        )
        XCTAssertEqual(decoded?.category, "refresh")
        XCTAssertEqual(decoded?.message, entry.message)
        XCTAssertEqual(
            decoded?.date.timeIntervalSince1970 ?? 0,
            date.timeIntervalSince1970, accuracy: 0.001
        )
        XCTAssertNil(LogFileStore.decode("not a log line"))
    }

    func testLogFileStoreAppendAndReadWindow() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "livestore-log-test-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        for (offset, text) in [
            (-48 * 3600.0, "old"), (-3600.0, "recent"), (-60.0, "newest"),
        ] {
            LogFileStore.append(
                LogEntry(
                    message: "[network] [info] \(text)",
                    category: .network, level: .info,
                    date: now.addingTimeInterval(offset)
                ),
                to: url
            )
        }
        let entries = LogFileStore.readEntries(
            from: url, windowHours: 24, limit: 2000, now: now
        )
        XCTAssertEqual(entries.map(\.message), [
            "[network] [info] recent", "[network] [info] newest",
        ])
        let limited = LogFileStore.readEntries(
            from: url, windowHours: 24, limit: 1, now: now
        )
        XCTAssertEqual(limited.map(\.message),
                       ["[network] [info] newest"])
    }
}

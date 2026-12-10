import XCTest
@testable import LiveStore

/// P8-036 自装挂起单测：判定函数全形态、武装只在自装触发、
/// 普通应用不武装、武装在安装请求之前（上传之后）的顺序、
/// selector 不可用时步进卡兜底阶段、失败时解除武装。
/// 断言文案双语容忍（英文 CI 不依赖中文字符串）。
final class SelfInstallSuspensionTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    // MARK: - 自装判定全形态

    func testDetectionExactMatch() {
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app",
            hostBundleID: "com.livestore.app"
        ))
        // 大小写不敏感。
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "Com.LiveStore.App",
            hostBundleID: "com.livestore.app"
        ))
        // 两边都是同一重签 ID。
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app.ABCDE12345"
        ))
    }

    func testDetectionTeamSuffixForms() {
        // 签名后目标带团队后缀、宿主是原始 ID。
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app"
        ))
        // 宿主带团队后缀、目标复用原始 ID。
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app",
            hostBundleID: "com.livestore.app.ABCDE12345"
        ))
        // 团队后缀大小写不敏感（判定先小写化）。
        XCTAssertTrue(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app.abcde12345",
            hostBundleID: "com.livestore.app"
        ))
    }

    func testDetectionRejectsExtensions() {
        // 扩展 ID 不得误判为自装。
        for ext in [
            "com.livestore.app.LiveProcess",
            "com.livestore.app.LiveStoreWidget",
            "com.livestore.app.widget",
            "com.livestore.app.tests",
            // 重签扩展形态：余段含点。
            "com.livestore.app.ABCDE12345.LiveProcess",
            "com.livestore.app.ABCDE12345.widget",
        ] {
            XCTAssertFalse(
                SelfInstallDetection.isSelfInstall(
                    targetBundleID: ext,
                    hostBundleID: "com.livestore.app"
                ),
                ext
            )
            XCTAssertFalse(
                SelfInstallDetection.isSelfInstall(
                    targetBundleID: ext,
                    hostBundleID: "com.livestore.app.ABCDE12345"
                ),
                ext
            )
        }
    }

    func testDetectionRejectsOrdinaryApps() {
        // 普通应用绝不触发。
        for target in [
            "dev.reloc.ios",
            "dev.reloc.ios.ABCDE12345",
            "com.livestore.other",
            "com.livestore.app2",
            "com.livestore",
            "com.other.app.ABCDE12345",
            // 后缀不是 10 位团队 ID 形态。
            "com.livestore.app.ABC123",
            "com.livestore.app.ABCDE123456",
            "com.livestore.app.ABCDE-2345",
        ] {
            XCTAssertFalse(
                SelfInstallDetection.isSelfInstall(
                    targetBundleID: target,
                    hostBundleID: "com.livestore.app"
                ),
                target
            )
        }
        // 不同团队后缀互不相等、也不是单方加后缀：不判自装。
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app.ZZZZZ99999",
            hostBundleID: "com.livestore.app.ABCDE12345"
        ))
    }

    func testDetectionRejectsMalformed() {
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "",
            hostBundleID: "com.livestore.app"
        ))
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app",
            hostBundleID: nil
        ))
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com.livestore.app",
            hostBundleID: ""
        ))
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "livestore",
            hostBundleID: "livestore"
        ))
        XCTAssertFalse(SelfInstallDetection.isSelfInstall(
            targetBundleID: "com..livestore.app",
            hostBundleID: "com..livestore.app"
        ))
    }

    // MARK: - 武装触发与顺序

    func testSelfInstallArmsBetweenUploadAndInstall() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(events: events)
        let service = try makeService(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app.ABCDE12345",
            suspender: suspender,
            provider: provider
        )
        let ipaURL = try makeDummyIPA()
        let bundleID = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        XCTAssertEqual(bundleID, "com.livestore.app.ABCDE12345")
        // 顺序：上传（前台）→ 武装 → 安装请求 → 解除武装。
        XCTAssertEqual(
            events.all,
            ["sendIpaAfc", "arm", "installUploadedIpa", "disarm"]
        )
        XCTAssertEqual(suspender.armCount, 1)
        XCTAssertEqual(suspender.disarmCount, 1)
    }

    func testOrdinaryAppNeverArms() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(events: events)
        let service = try makeService(
            targetBundleID: "dev.reloc.ios.ABCDE12345",
            hostBundleID: "com.livestore.app.ABCDE12345",
            suspender: suspender,
            provider: provider
        )
        let ipaURL = try makeDummyIPA()
        _ = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        // 普通应用走原合并命令，永不武装。
        XCTAssertEqual(events.all, ["installIpa"])
        XCTAssertEqual(suspender.armCount, 0)
        XCTAssertEqual(suspender.disarmCount, 0)
    }

    func testGuestTargetNeverArms() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(events: events)
        let service = try makeService(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app.ABCDE12345",
            suspender: suspender,
            provider: provider
        )
        let ipaURL = try makeDummyIPA()
        // Guest 路径解压假 IPA 必然失败；断言失败前从未武装、
        // 从未发设备命令（自装判定只在 sideloaded 路径生效）。
        do {
            _ = try await service.installSignedIPA(
                ipaURL, target: .guest
            )
            XCTFail("guest install of dummy IPA should throw")
        } catch {
            // 期望抛错。
        }
        XCTAssertEqual(suspender.armCount, 0)
        XCTAssertTrue(events.all.isEmpty)
    }

    func testUnavailableSuspensionEmitsFallbackStage() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(
            events: events, outcome: .unavailable
        )
        let provider = RecordingProvider(events: events)
        let service = try makeService(
            targetBundleID: "com.livestore.app",
            hostBundleID: "com.livestore.app.ABCDE12345",
            suspender: suspender,
            provider: provider
        )
        let stages = EventLog()
        await service.setStageHandler { stage in
            stages.append(stage)
        }
        let ipaURL = try makeDummyIPA()
        _ = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        // selector 不可用：发兜底阶段供步进卡提示上划，
        // 安装照常完成（不阻塞）。
        XCTAssertEqual(stages.all, ["installingSelfInstallFallback"])
        XCTAssertEqual(
            events.all,
            ["sendIpaAfc", "arm", "installUploadedIpa", "disarm"]
        )
    }

    func testSelfInstallFailureDisarmsAndThrows() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(
            events: events,
            failingCommands: ["installUploadedIpa"]
        )
        let service = try makeService(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app",
            suspender: suspender,
            provider: provider
        )
        let ipaURL = try makeDummyIPA()
        do {
            _ = try await service.installSignedIPA(
                ipaURL, target: .sideloaded
            )
            XCTFail("failing install should throw")
        } catch {
            // 期望抛错，失败不吞。
        }
        XCTAssertEqual(suspender.armCount, 1)
        XCTAssertEqual(suspender.disarmCount, 1)
    }

    func testUploadFailureNeverArms() async throws {
        let events = EventLog()
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(
            events: events,
            failingCommands: ["sendIpaAfc"]
        )
        let service = try makeService(
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app",
            suspender: suspender,
            provider: provider
        )
        let ipaURL = try makeDummyIPA()
        do {
            _ = try await service.installSignedIPA(
                ipaURL, target: .sideloaded
            )
            XCTFail("failing upload should throw")
        } catch {
            // 期望抛错。
        }
        // 上传失败时尚未武装，不挂起、不发安装请求。
        XCTAssertEqual(events.all, ["sendIpaAfc"])
        XCTAssertEqual(suspender.armCount, 0)
    }

    // MARK: - 步进卡兜底文案模型

    func testStepProgressFallbackNote() {
        var state = StepProgressState(kind: .download)
        state.advance(stage: "installing")
        XCTAssertNil(state.noteOverrideKey)
        state.advance(stage: "installingSelfInstallFallback")
        XCTAssertEqual(
            state.noteOverrideKey,
            "stepcard.note.selfInstallFallback"
        )
        XCTAssertEqual(state.currentIndex, 3)
        // 完成 / 失败清除覆盖，不遮挡终态文案。
        state.complete()
        XCTAssertNil(state.noteOverrideKey)
        var failed = StepProgressState(kind: .download)
        failed.advance(stage: "installingSelfInstallFallback")
        failed.fail()
        XCTAssertNil(failed.noteOverrideKey)
    }

    // MARK: - 辅助

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "livestore-selfinstall-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        tempDirs.append(dir)
        return dir
    }

    private func makeDummyIPA() throws -> URL {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("dummy.ipa")
        try Data("not-a-real-ipa".utf8).write(to: url)
        return url
    }

    private func makeService(
        targetBundleID: String,
        hostBundleID: String,
        suspender: FakeSuspender,
        provider: RecordingProvider
    ) throws -> InstallationServiceImpl {
        let root = try makeTempDir()
        return InstallationServiceImpl(
            ipaService: FixedIPAService(bundleID: targetBundleID),
            signingEngine: ThrowingSigningEngine(),
            certificateService: ThrowingCertificateService(),
            database: try DatabaseStack(inMemory: true),
            taskManager: InMemoryTaskManager(),
            networkProvider: provider,
            appsDirectory: root.appendingPathComponent(
                "Applications", isDirectory: true
            ),
            stagingRoot: root.appendingPathComponent(
                "Staging", isDirectory: true
            ),
            selfInstallSuspender: suspender,
            hostBundleIdentifierProvider: { hostBundleID }
        )
    }
}

/// 线程安全事件日志（断言跨组件顺序）。
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ event: String) {
        lock.withLock { storage.append(event) }
    }

    var all: [String] {
        lock.withLock { storage }
    }
}

/// 假挂起器：计数 + 记录顺序，结果可配。
private final class FakeSuspender: SelfInstallSuspending, @unchecked Sendable {
    private let events: EventLog
    private let outcome: SelfInstallSuspensionOutcome
    private let lock = NSLock()
    private var arms = 0
    private var disarms = 0

    init(
        events: EventLog,
        outcome: SelfInstallSuspensionOutcome = .armed
    ) {
        self.events = events
        self.outcome = outcome
    }

    var armCount: Int { lock.withLock { arms } }
    var disarmCount: Int { lock.withLock { disarms } }

    func arm() async -> SelfInstallSuspensionOutcome {
        lock.withLock { arms += 1 }
        events.append("arm")
        return outcome
    }

    func disarm() async {
        lock.withLock { disarms += 1 }
        events.append("disarm")
    }
}

/// 记录命令顺序的假设备 Provider；指定命令返回失败响应。
private final class RecordingProvider: NetworkProvider, @unchecked Sendable {
    var identifier: String { "recording" }
    private let events: EventLog
    private let failingCommands: Set<String>

    init(events: EventLog, failingCommands: Set<String> = []) {
        self.events = events
        self.failingCommands = failingCommands
    }

    func connect() async throws {}
    func disconnect() async throws {}
    func healthCheck() async -> NetworkStatus { .connected }

    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        events.append(request.command)
        if failingCommands.contains(request.command) {
            return DeviceResponse(
                isSuccess: false,
                errorDescription: "stub failure: \(request.command)"
            )
        }
        return DeviceResponse(
            isSuccess: true,
            payload: ["bundleID": request.parameters["bundleID"] ?? ""]
        )
    }
}

/// 固定 bundleID 的 IPA 解析桩（签名后元数据形态由测试给定）。
private final class FixedIPAService: IPAService, @unchecked Sendable {
    private let bundleID: String

    init(bundleID: String) {
        self.bundleID = bundleID
    }

    func parseIPA(at ipaURL: URL) async throws -> IPAMetadata {
        IPAMetadata(bundleIdentifier: bundleID)
    }

    func parseAppBundle(at appURL: URL) async throws -> IPAMetadata {
        IPAMetadata(bundleIdentifier: bundleID)
    }

    func createIPA(from appURL: URL) async throws -> URL {
        throw AppError.validation(reason: "stub: createIPA unsupported")
    }

    func exportSignedIPA(bundleID: String) async throws -> URL {
        throw AppError.validation(reason: "stub: export unsupported")
    }
}

private final class ThrowingSigningEngine: SigningEngine, @unchecked Sendable {
    func signIPA(input: URL, options: SigningOptions) async throws -> URL {
        throw AppError.signing(reason: "stub: signIPA unsupported")
    }

    func validateCertificate() async throws -> CertificateStatus {
        throw AppError.signing(reason: "stub: validate unsupported")
    }

    func importCertificate(
        from fileURL: URL, password: String?
    ) async throws -> CertificateStatus {
        throw AppError.signing(reason: "stub: import unsupported")
    }

    func refreshApplication(
        bundleID: String
    ) async throws -> RefreshResult {
        throw AppError.signing(reason: "stub: refresh unsupported")
    }
}

private final class ThrowingCertificateService: CertificateService, @unchecked Sendable {
    private func unsupported<T>() throws -> T {
        throw AppError.validation(reason: "stub: certificate unsupported")
    }

    func listCertificates() async throws -> [CertificateRecord] {
        try unsupported()
    }

    func listSignableCertificates() async throws -> [CertificateRecord] {
        try unsupported()
    }

    func certificateStatus(
        certificateID: String
    ) async throws -> CertificateStatus {
        try unsupported()
    }

    func nextCertificateExpiry() async throws -> Date? {
        try unsupported()
    }

    func generateCertificate() async throws -> CertificateRecord {
        try unsupported()
    }

    func syncCertificateFromPortal(
        expectedTeamIdentifier: String?
    ) async throws -> CertificateSyncOutcome {
        try unsupported()
    }

    func importCertificate(
        from fileURL: URL, password: String?
    ) async throws -> CertificateRecord {
        try unsupported()
    }

    func exportCertificate(certificateID: String) async throws -> URL {
        try unsupported()
    }

    func deleteCertificate(certificateID: String) async throws {
        let _: Void = try unsupported()
    }

    func setActiveCertificate(certificateID: String) async throws {
        let _: Void = try unsupported()
    }

    func revokeCertificate(certificateID: String) async throws {
        let _: Void = try unsupported()
    }
}

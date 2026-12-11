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

    // MARK: - P8-048：侧载安装管线包蜂窝数据开关
    //
    // 只依赖已定契约：`InstallationServiceImpl` 两 init 的可选参数
    // `cellularDataToggler`、`CellularDataToggling` 协议与公开入口
    // `installSignedIPA`。假 toggler 记录调用顺序，与
    // RecordingProvider 的设备命令共用同一 EventLog 断言先后。
    // 断言只看开关 / 设备事件的相对顺序，`environment` / `arm` /
    // `disarm` 等辅助事件不过滤进顺序断言（调用次数不作要求）。

    func testCellularInstallTogglesDataAroundDeviceRequest() async throws {
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .cellular
        )
        let ipaURL = try makeDummyIPA()
        let bundleID = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        XCTAssertEqual(bundleID, "dev.reloc.ios.ABCDE12345")
        // 蜂窝：先关数据，再发设备请求，成功后恢复数据。
        XCTAssertEqual(
            deviceAndToggleEvents(events),
            ["turnOff", "installIpa", "turnOn"]
        )
        XCTAssertEqual(toggler.turnOffCallCount, 1)
        XCTAssertEqual(toggler.turnOnCallCount, 1)
    }

    func testWiFiInstallNeverTogglesData() async throws {
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .wifi
        )
        let ipaURL = try makeDummyIPA()
        _ = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        // Wi-Fi：安装全程一次都不开关数据。
        XCTAssertEqual(deviceAndToggleEvents(events), ["installIpa"])
        XCTAssertEqual(toggler.turnOffCallCount, 0)
        XCTAssertEqual(toggler.turnOnCallCount, 0)
    }

    func testCellularInstallDeviceFailureStillTurnsDataBackOn() async throws {
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .cellular,
            failingCommands: ["installIpa"]
        )
        let ipaURL = try makeDummyIPA()
        do {
            _ = try await service.installSignedIPA(
                ipaURL, target: .sideloaded
            )
            XCTFail("设备请求失败时安装应抛错")
        } catch {
            // 期望抛错，失败不吞。
        }
        // 设备请求失败，恢复数据仍必须调用。
        XCTAssertEqual(
            deviceAndToggleEvents(events),
            ["turnOff", "installIpa", "turnOn"]
        )
        XCTAssertEqual(toggler.turnOffCallCount, 1)
        XCTAssertEqual(toggler.turnOnCallCount, 1)
    }

    func testCellularTurnOffFailureThrowsWithoutDeviceRequest() async throws {
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .cellular,
            turnOffResult: false
        )
        let ipaURL = try makeDummyIPA()
        do {
            _ = try await service.installSignedIPA(
                ipaURL, target: .sideloaded
            )
            XCTFail("关数据未确认时安装应诚实失败，不得静默装上")
        } catch {
            // 期望抛错。
        }
        // 关数据返回 false：不发任何设备请求，但仍恢复数据。
        XCTAssertEqual(
            deviceAndToggleEvents(events),
            ["turnOff", "turnOn"]
        )
        XCTAssertEqual(toggler.turnOffCallCount, 1)
        XCTAssertEqual(toggler.turnOnCallCount, 1)
    }

    func testNilTogglerInstallsAsBefore() async throws {
        // toggler 为 nil：不开关，按未包开关前的行为安装。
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
        let bundleID = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        XCTAssertEqual(bundleID, "dev.reloc.ios.ABCDE12345")
        XCTAssertEqual(events.all, ["installIpa"])
    }

    func testUnknownEnvironmentNeverTogglesData() async throws {
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .unknown
        )
        let ipaURL = try makeDummyIPA()
        let bundleID = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        // 环境不可知：不开关，按现状继续安装。
        XCTAssertEqual(bundleID, "dev.reloc.ios.ABCDE12345")
        XCTAssertEqual(deviceAndToggleEvents(events), ["installIpa"])
        XCTAssertEqual(toggler.turnOffCallCount, 0)
        XCTAssertEqual(toggler.turnOnCallCount, 0)
    }

    func testCellularSelfInstallTogglesDataAroundUploadAndInstall() async throws {
        // 自装分支同样被包：关数据在上传之前，恢复在安装请求之后。
        let (service, events, toggler) = try makeCellularService(
            environmentKind: .cellular,
            targetBundleID: "com.livestore.app.ABCDE12345",
            hostBundleID: "com.livestore.app.ABCDE12345"
        )
        let ipaURL = try makeDummyIPA()
        let bundleID = try await service.installSignedIPA(
            ipaURL, target: .sideloaded
        )
        XCTAssertEqual(bundleID, "com.livestore.app.ABCDE12345")
        XCTAssertEqual(
            deviceAndToggleEvents(events),
            ["turnOff", "sendIpaAfc", "installUploadedIpa", "turnOn"]
        )
        XCTAssertEqual(toggler.turnOffCallCount, 1)
        XCTAssertEqual(toggler.turnOnCallCount, 1)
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
        provider: RecordingProvider,
        cellularDataToggler: (any CellularDataToggling)? = nil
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
            cellularDataToggler: cellularDataToggler,
            hostBundleIdentifierProvider: { hostBundleID }
        )
    }

    /// P8-048 辅助：配好假 toggler 的普通侧载服务（默认非自装目标）。
    private func makeCellularService(
        environmentKind: NetworkEnvironmentKind,
        turnOffResult: Bool = true,
        failingCommands: Set<String> = [],
        targetBundleID: String = "dev.reloc.ios.ABCDE12345",
        hostBundleID: String = "com.livestore.app.ABCDE12345"
    ) throws -> (
        service: InstallationServiceImpl,
        events: EventLog,
        toggler: FakeCellularDataToggler
    ) {
        let events = EventLog()
        let toggler = FakeCellularDataToggler(
            events: events,
            environmentKind: environmentKind,
            turnOffResult: turnOffResult
        )
        let suspender = FakeSuspender(events: events)
        let provider = RecordingProvider(
            events: events,
            failingCommands: failingCommands
        )
        let service = try makeService(
            targetBundleID: targetBundleID,
            hostBundleID: hostBundleID,
            suspender: suspender,
            provider: provider,
            cellularDataToggler: toggler
        )
        return (service, events, toggler)
    }

    /// 只留开关与设备命令，忽略 environment/arm/disarm 等辅助事件。
    private func deviceAndToggleEvents(_ events: EventLog) -> [String] {
        events.all.filter {
            ["turnOff", "turnOn", "installIpa", "sendIpaAfc", "installUploadedIpa"]
                .contains($0)
        }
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

/// 假蜂窝数据开关（P8-048）：环境与 turnOff 结果可配，记录调用
/// 顺序与次数；不触真实 Shortcuts 跳转。
private final class FakeCellularDataToggler: CellularDataToggling, @unchecked Sendable {
    var hasActiveWorkflowSession: Bool = false
    private let events: EventLog
    private let environmentKind: NetworkEnvironmentKind
    private let turnOffResult: Bool
    private let lock = NSLock()
    private var turnOffCalls = 0
    private var turnOnCalls = 0

    init(
        events: EventLog,
        environmentKind: NetworkEnvironmentKind,
        turnOffResult: Bool = true
    ) {
        self.events = events
        self.environmentKind = environmentKind
        self.turnOffResult = turnOffResult
    }

    var turnOffCallCount: Int { lock.withLock { turnOffCalls } }
    var turnOnCallCount: Int { lock.withLock { turnOnCalls } }

    func environment() async -> RefreshEnvironment {
        events.append("environment")
        return RefreshEnvironment(
            networkKind: environmentKind,
            hasActiveWorkflowSession: hasActiveWorkflowSession
        )
    }

    func turnOffDataIfNeeded(mode: RefreshMode) async -> Bool {
        lock.withLock { turnOffCalls += 1 }
        events.append("turnOff")
        return turnOffResult
    }

    func turnOnDataIfNeeded() async {
        lock.withLock { turnOnCalls += 1 }
        events.append("turnOn")
    }

    func restoreDataIfLeftOff() async {
        events.append("restoreDataIfLeftOff")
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

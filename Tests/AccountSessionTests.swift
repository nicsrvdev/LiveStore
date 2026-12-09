// AccountSessionTests.swift — LiveStore Phase 7 Wave 1b
//
// Apple ID 登录接缝测试：会话存取 / 过期返回 nil / signOut 清理范围 /
// 团队选择 / Anisette 模式决策 / 2FA 桥取消路径。门户与 Anisette
// 经接缝注入替身，不真联网；存储用内存替身（真实 Keychain 另有
// 探针测试，签名宿主才跑）。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class InMemoryAccountStorage: AccountSessionStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var record: StoredAccountRecord?
    private var adiBlob: Data?
    private var identifier: String?
    private var headers: SideSign.AnisetteData?

    func loadRecord() throws -> StoredAccountRecord? { lock.withLock { record } }
    func saveRecord(_ record: StoredAccountRecord) throws { lock.withLock { self.record = record } }
    func deleteRecord() throws { lock.withLock { record = nil } }
    func loadAdiBlob() throws -> Data? { lock.withLock { adiBlob } }
    func saveAdiBlob(_ blob: Data) throws { lock.withLock { adiBlob = blob } }
    func deleteAdiBlob() throws { lock.withLock { adiBlob = nil } }
    func loadAnisetteIdentifier() throws -> String? { lock.withLock { identifier } }
    func saveAnisetteIdentifier(_ identifier: String) throws { lock.withLock { self.identifier = identifier } }
    func deleteAnisetteIdentifier() throws { lock.withLock { identifier = nil } }
    func loadAnisetteHeaders() throws -> SideSign.AnisetteData? { lock.withLock { headers } }
    func saveAnisetteHeaders(_ headers: SideSign.AnisetteData) throws { lock.withLock { self.headers = headers } }
    func deleteAnisetteHeaders() throws { lock.withLock { headers = nil } }
}

private final class FakePortal: AccountPortalOperations, @unchecked Sendable {
    var teams: [SideSign.Team] = []
    var sessionExpiration: Date? = Date().addingTimeInterval(3600)
    var authenticateError: Error?
    /// 非 nil 时 authenticate 先经 verificationHandler 索取一次响应；
    /// 响应 .cancel 时抛 userCancelled（与 SideSign 行为一致）。
    var twoFactorRequest: SideSign.TwoFactorRequest?
    private(set) var registeredDeviceIDs: [String] = []
    private(set) var receivedVerificationResponses: [SideSign.TwoFactorResponse] = []

    func authenticate(
        appleID: String,
        password: String,
        anisetteData: SideSign.AnisetteData,
        xcodeVersion: String,
        machinePassword: String?,
        accountRepairHandler: DeveloperPortal.AccountRepairHandler,
        verificationHandler: DeveloperPortal.VerificationHandler?
    ) async throws -> SideSign.AuthSession {
        if let authenticateError { throw authenticateError }
        if let twoFactorRequest, let verificationHandler {
            let response = try await verificationHandler(twoFactorRequest)
            receivedVerificationResponses.append(response)
            if case .cancel = response {
                throw SideSign.DeveloperPortalError.userCancelled
            }
        }
        let account = SideSign.Account(
            appleID: appleID, identifier: "dsid-1", firstName: "Test", lastName: "User"
        )
        let session = SideSign.Session(
            dsid: "dsid-1",
            authToken: "token",
            anisetteData: anisetteData,
            xcodeVersion: xcodeVersion,
            expirationDate: sessionExpiration
        )
        return SideSign.AuthSession(account: account, session: session)
    }

    func fetchTeams(for account: SideSign.Account, session: SideSign.Session) async throws -> [SideSign.Team] {
        teams.map { team in
            var copy = team
            copy.account = account
            return copy
        }
    }

    func registerDevice(
        name: String,
        identifier: String,
        type: SideSign.DeviceType,
        team: SideSign.Team,
        session: SideSign.Session
    ) async throws -> SideSign.Device {
        registeredDeviceIDs.append(identifier)
        return SideSign.Device(name: name, identifier: identifier, type: type)
    }

    var appIDs: [SideSign.AppID] = []
    var devices: [SideSign.Device] = []

    func fetchAppIDs(for team: SideSign.Team, session: SideSign.Session) async throws -> [SideSign.AppID] {
        appIDs
    }

    func fetchDevices(for team: SideSign.Team, types: SideSign.DeviceType, session: SideSign.Session) async throws -> [SideSign.Device] {
        devices
    }
}

private func makeAnisetteData() -> SideSign.AnisetteData {
    SideSign.AnisetteData(
        machineID: "machine",
        oneTimePassword: "otp",
        localUserID: "lu",
        routingInfo: "17106176",
        deviceID: "device",
        serialNumber: "0",
        clientInfo: "client",
        userAgent: "agent",
        clientTime: "2026-12-08T00:00:00Z",
        locale: "en_US",
        timeZone: "CST"
    )
}

final class AccountSessionTests: XCTestCase {

    private var suiteName: String!
    private var configuration: Configuration!
    private var storage: InMemoryAccountStorage!
    private var portal: FakePortal!

    override func setUp() {
        super.setUp()
        suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        configuration = Configuration(standard: suite, appGroup: suite)
        storage = InMemoryAccountStorage()
        portal = FakePortal()
    }

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    @MainActor
    private func makeService(
        anisetteFetcher: AccountSessionService.AnisetteFetcher? = nil
    ) -> AccountSessionService {
        AccountSessionService(
            configuration: configuration,
            storage: storage,
            portal: portal,
            anisetteFetcher: anisetteFetcher ?? { _, _, _, _ in
                (data: makeAnisetteData(), newAdiBlob: Data([0x01, 0x02]))
            }
        )
    }

    @MainActor
    private func signIn(_ service: AccountSessionService) async throws {
        try await service.signIn(appleID: "user@example.com", password: "secret") { _ in
            .verificationCode("123456")
        }
    }

    // MARK: - 登录与会话存取

    @MainActor
    func testSignInPersistsSessionAndSelectsFreeTeam() async throws {
        portal.teams = [
            SideSign.Team(identifier: "PAID1", name: "Paid", type: .individual),
            SideSign.Team(identifier: "FREE1", name: "Free", type: .free),
        ]
        let service = makeService()
        try await signIn(service)

        XCTAssertTrue(service.snapshot.isSignedIn)
        XCTAssertEqual(service.snapshot.accountEmail, "user@example.com")
        XCTAssertEqual(service.snapshot.teamIdentifier, "FREE1")
        XCTAssertEqual(service.snapshot.teams.count, 2)
        XCTAssertEqual(configuration.accountTeamID, "FREE1")
        XCTAssertEqual(try storage.loadAdiBlob(), Data([0x01, 0x02]))
        XCTAssertNotNil(try storage.loadAnisetteHeaders())
        XCTAssertNotNil(try storage.loadAnisetteIdentifier())

        let portalSession = try await service.currentPortalSession()
        XCTAssertEqual(portalSession?.team.identifier, "FREE1")
        // Team Codable 不带 account，读回组装后必须带上。
        XCTAssertEqual(portalSession?.team.account?.appleID, "user@example.com")
    }

    @MainActor
    func testSignInWithoutFreeTeamSelectsFirst() async throws {
        portal.teams = [
            SideSign.Team(identifier: "ORG1", name: "Org", type: .organization),
            SideSign.Team(identifier: "IND1", name: "Ind", type: .individual),
        ]
        let service = makeService()
        try await signIn(service)
        XCTAssertEqual(service.snapshot.teamIdentifier, "ORG1")
    }

    @MainActor
    func testExpiredSessionReturnsNilAndNeedsVerification() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        portal.sessionExpiration = Date().addingTimeInterval(-60)
        let service = makeService()
        try await signIn(service)

        let portalSession = try await service.currentPortalSession()
        XCTAssertNil(portalSession)
        XCTAssertFalse(service.snapshot.isSignedIn)
        XCTAssertTrue(service.snapshot.needsVerification)
        XCTAssertEqual(service.snapshot.accountEmail, "user@example.com")
    }

    @MainActor
    func testNotSignedInReturnsNil() async throws {
        let service = makeService()
        let portalSession = try await service.currentPortalSession()
        XCTAssertNil(portalSession)
        XCTAssertFalse(service.snapshot.isSignedIn)
    }

    @MainActor
    func testSignInRegistersDeviceWhenUDIDPresent() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        configuration.lcDeviceUDID = "00008150-TESTUDID"
        let service = makeService()
        try await signIn(service)
        XCTAssertEqual(portal.registeredDeviceIDs, ["00008150-TESTUDID"])
        XCTAssertTrue(configuration.isDeviceRegistered)
    }

    @MainActor
    func testSignInFailureMapsErrorAndStoresNoSession() async throws {
        portal.authenticateError = SideSign.DeveloperPortalError.incorrectCredentials()
        let service = makeService()
        do {
            try await signIn(service)
            XCTFail("应抛错")
        } catch let error as AppError {
            // 双语子串：断言不依赖运行 locale（account.error.wrongCredentials）。
            XCTAssertTrue(
                error.message.contains("不正确")
                    || error.message.contains("incorrect")
            )
        } catch {
            XCTFail("应为 AppError，实际 \(error)")
        }
        XCTAssertNil((try? storage.loadRecord()) ?? nil)
        XCTAssertFalse(service.snapshot.isSignedIn)
    }

    // MARK: - 团队切换

    @MainActor
    func testSwitchTeamPersistsAndRejectsForeignTeam() async throws {
        portal.teams = [
            SideSign.Team(identifier: "FREE1", name: "Free", type: .free),
            SideSign.Team(identifier: "PAID1", name: "Paid", type: .individual),
        ]
        let service = makeService()
        try await signIn(service)
        try await service.switchTeam(teamIdentifier: "PAID1")
        XCTAssertEqual(service.snapshot.teamIdentifier, "PAID1")
        XCTAssertEqual(try storage.loadRecord()?.selectedTeamID, "PAID1")
        let portalSession = try await service.currentPortalSession()
        XCTAssertEqual(portalSession?.team.identifier, "PAID1")

        do {
            try await service.switchTeam(teamIdentifier: "NOPE")
            XCTFail("应抛错")
        } catch is AppError {
            // 预期：明确报错，不静默切换。
        }
    }

    // MARK: - 登出清理范围

    @MainActor
    func testSignOutKeepsAnisetteByDefault() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        let service = makeService()
        try await signIn(service)
        try await service.signOut()

        XCTAssertNil(try storage.loadRecord())
        XCTAssertNotNil(try storage.loadAdiBlob())
        XCTAssertNotNil(try storage.loadAnisetteIdentifier())
        XCTAssertNotNil(try storage.loadAnisetteHeaders())
        XCTAssertNil(configuration.accountEmail)
        XCTAssertNil(configuration.accountTeamID)
        XCTAssertFalse(service.snapshot.isSignedIn)
    }

    @MainActor
    func testSignOutClearsAnisetteWhenKeepDisabled() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        configuration.keepAnisetteDataAfterLogout = false
        configuration.keepAnisetteHeadersAfterLogout = false
        let service = makeService()
        try await signIn(service)
        try await service.signOut()

        XCTAssertNil(try storage.loadRecord())
        XCTAssertNil(try storage.loadAdiBlob())
        XCTAssertNil(try storage.loadAnisetteIdentifier())
        XCTAssertNil(try storage.loadAnisetteHeaders())
    }

    // MARK: - P8-009 客户端配置覆盖与 Reset adi.pb

    @MainActor
    func testSignInUsesClientConfigurationOverrides() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        configuration.anisetteClientInfoOverride = "client-override"
        configuration.anisetteXcodeVersionOverride = "26.1 (26B1)"
        var capturedClientInfo: String?
        let service = makeService(anisetteFetcher: { _, _, _, headers in
            capturedClientInfo = headers.clientInfo
            return (data: makeAnisetteData(), newAdiBlob: Data([0x01]))
        })
        try await signIn(service)
        XCTAssertEqual(capturedClientInfo, "client-override")
        let session = try await service.currentPortalSession()
        XCTAssertEqual(session?.session.xcodeVersion, "26.1 (26B1)")
    }

    @MainActor
    func testResetAnisetteProvisioningClearsAdiAndSignsOut() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        // 默认 keep 开关为开，Reset 仍必须无条件清 adi/头/会话
        // （与 signOut 不同）；identifier 保留（P8-008，与
        // SideStore 一致，换 identifier 会被 Apple 当新设备）。
        let service = makeService()
        try await signIn(service)
        XCTAssertNotNil(try storage.loadAdiBlob())
        let identifierBefore = try storage.loadAnisetteIdentifier()
        XCTAssertNotNil(identifierBefore)

        try await service.resetAnisetteProvisioning()

        XCTAssertNil(try storage.loadRecord())
        XCTAssertNil(try storage.loadAdiBlob())
        XCTAssertEqual(try storage.loadAnisetteIdentifier(), identifierBefore)
        XCTAssertNil(try storage.loadAnisetteHeaders())
        XCTAssertNil(configuration.accountEmail)
        XCTAssertFalse(service.snapshot.isSignedIn)
    }

    // MARK: - P8-008 登录错误透传 Apple 原文

    @MainActor
    func testSignInFailureIncludesAppleOriginalDetail() async throws {
        // cause 类错误批量扫：本地化主文案 + Apple 原文附注，
        // 原文不得被吞（incorrectCredentials 为 P8-008 主案）。
        let causes: [(SideSign.DeveloperPortalError, String)] = [
            (.incorrectCredentials(cause: "Your Apple ID or password was entered incorrectly. (-22406)"),
             "entered incorrectly"),
            (.incorrectVerificationCode(cause: "The verification code you entered is incorrect."),
             "verification code you entered"),
            (.appSpecificPasswordRequired(cause: "Please sign in with an app-specific password."),
             "app-specific password"),
            (.tooManyAttempts(cause: "Too many verification attempts."),
             "Too many verification attempts"),
            (.invalidAnisetteData(cause: "Anisette data was rejected by Apple."),
             "rejected by Apple"),
        ]
        for (portalError, expectedDetail) in causes {
            portal.authenticateError = portalError
            let service = makeService()
            do {
                try await signIn(service)
                XCTFail("应抛错：\(portalError)")
            } catch let error as AppError {
                XCTAssertTrue(
                    error.message.contains(expectedDetail),
                    "应透传 Apple 原文，实际：\(error.message)"
                )
                // 附注之外仍有本地化主文案（不只剩原文）。
                XCTAssertTrue(error.message.contains("Apple"))
            } catch {
                XCTFail("应为 AppError，实际 \(error)")
            }
        }
    }

    func testWithAppleDetailSkipsEmptyDuplicateAndHTML() {
        XCTAssertEqual(
            AccountSessionService.withAppleDetail(main: "主文案", cause: nil),
            "主文案"
        )
        XCTAssertEqual(
            AccountSessionService.withAppleDetail(main: "主文案", cause: "  "),
            "主文案"
        )
        XCTAssertEqual(
            AccountSessionService.withAppleDetail(main: "主文案", cause: "主文案"),
            "主文案"
        )
        XCTAssertEqual(
            AccountSessionService.withAppleDetail(
                main: "主文案", cause: "<html><body>503</body></html>"
            ),
            "主文案"
        )
        XCTAssertTrue(
            AccountSessionService.withAppleDetail(main: "主文案", cause: "Apple 原文")
                .contains("Apple 原文")
        )
    }

    // MARK: - Anisette 模式决策

    @MainActor
    func testAnisetteModeResolution() throws {
        // 默认：useOnDeviceAnisette 开 → remoteODA。
        var mode = try AccountSessionService.resolveAnisetteMode(configuration: configuration)
        guard case .remoteODA = mode else {
            return XCTFail("默认应为 remoteODA，实际 \(mode)")
        }
        // 关本机 → 远程默认服务器。
        configuration.useOnDeviceAnisette = false
        mode = try AccountSessionService.resolveAnisetteMode(configuration: configuration)
        guard case .remote(let server) = mode else {
            return XCTFail("应为 remote，实际 \(mode)")
        }
        XCTAssertEqual(server.host, "ani.sidestore.io")
        // 自定义地址覆盖默认（即使本机开）。
        configuration.useOnDeviceAnisette = true
        configuration.customAnisetteURL = "https://ani.example.com"
        mode = try AccountSessionService.resolveAnisetteMode(configuration: configuration)
        guard case .remote(let custom) = mode else {
            return XCTFail("自定义应为 remote，实际 \(mode)")
        }
        XCTAssertEqual(custom.absoluteString, "https://ani.example.com")
        // 自定义地址无效明确报错，不静默回退。
        configuration.customAnisetteURL = "not a url"
        XCTAssertThrowsError(
            try AccountSessionService.resolveAnisetteMode(configuration: configuration)
        )
        // 离线模式优先：只用本机库。
        configuration.customAnisetteURL = nil
        configuration.isAnisetteOfflineMode = true
        mode = try AccountSessionService.resolveAnisetteMode(configuration: configuration)
        guard case .localODA = mode else {
            return XCTFail("离线应为 localODA，实际 \(mode)")
        }
    }

    // MARK: - 2FA 桥

    @MainActor
    func testTwoFactorBridgeRespondAndCancel() async {
        let bridge = TwoFactorBridge()
        let respondTask = Task { @MainActor in
            await bridge.handle(.trustedDevice())
        }
        // 等请求发布。
        while bridge.pendingRequest == nil {
            await Task.yield()
        }
        bridge.respond(.verificationCode("654321"))
        let response = await respondTask.value
        XCTAssertEqual(response, .verificationCode("654321"))
        XCTAssertNil(bridge.pendingRequest)

        let cancelTask = Task { @MainActor in
            await bridge.handle(.sms(
                phoneNumbers: [AccountTrustedPhoneNumber(id: "1", number: "•••1234")],
                activeID: "1"
            ))
        }
        while bridge.pendingRequest == nil {
            await Task.yield()
        }
        bridge.cancelPending()
        let cancelled = await cancelTask.value
        XCTAssertEqual(cancelled, .cancel)
        XCTAssertNil(bridge.pendingRequest)
    }

    @MainActor
    func testSignInTwoFactorCancelFailsExplicitly() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        portal.twoFactorRequest = .trustedDevice()
        let service = makeService()
        do {
            try await service.signIn(appleID: "user@example.com", password: "secret") { _ in
                .cancel
            }
            XCTFail("取消应抛错")
        } catch let error as AppError {
            // 双语子串：断言不依赖运行 locale（account.error.signInCancelled）。
            XCTAssertTrue(
                error.message.contains("取消")
                    || error.message.contains("cancelled")
            )
        } catch {
            XCTFail("应为 AppError，实际 \(error)")
        }
        XCTAssertNil((try? storage.loadRecord()) ?? nil)
    }

    // MARK: - Keychain 真实存取（签名宿主才跑）

    @MainActor
    func testKeychainStorageRoundTrip() throws {
        try requireKeychainAvailable()
        let keychain = KeychainAccountSessionStorage()
        defer {
            try? keychain.deleteRecord()
            try? keychain.deleteAdiBlob()
            try? keychain.deleteAnisetteIdentifier()
            try? keychain.deleteAnisetteHeaders()
        }
        let account = SideSign.Account(
            appleID: "user@example.com", identifier: "dsid-1", firstName: "Test", lastName: "User"
        )
        let record = StoredAccountRecord(
            authSession: SideSign.AuthSession(
                account: account,
                session: SideSign.Session(
                    dsid: "dsid-1",
                    authToken: "token",
                    anisetteData: makeAnisetteData(),
                    xcodeVersion: "26.0",
                    expirationDate: Date().addingTimeInterval(3600)
                )
            ),
            teams: [SideSign.Team(identifier: "FREE1", name: "Free", type: .free, account: account)],
            selectedTeamID: "FREE1"
        )
        try keychain.saveRecord(record)
        let loaded = try keychain.loadRecord()
        XCTAssertEqual(loaded?.selectedTeamID, "FREE1")
        XCTAssertEqual(loaded?.authSession.account.appleID, "user@example.com")
        // Team encode 不带 account，读回为 nil（服务层负责组装）。
        XCTAssertNil(loaded?.teams.first?.account)

        try keychain.saveAdiBlob(Data([0x03]))
        XCTAssertEqual(try keychain.loadAdiBlob(), Data([0x03]))
        try keychain.deleteRecord()
        XCTAssertNil(try keychain.loadRecord())
    }

    // MARK: - 开发者门户总览（Wave 4a，只读）

    @MainActor
    func testFetchPortalOverviewSorted() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        portal.appIDs = [
            SideSign.AppID(identifier: "ID2", name: "B", bundleIdentifier: "com.example.b"),
            SideSign.AppID(identifier: "ID1", name: "A", bundleIdentifier: "com.example.a"),
        ]
        portal.devices = [
            SideSign.Device(name: "iPad", identifier: "UDID2", type: .iPad),
            SideSign.Device(name: "iPhone", identifier: "UDID1", type: .iPhone),
        ]
        let service = makeService()
        try await signIn(service)

        let overview = try await service.fetchPortalOverview()
        XCTAssertEqual(
            overview.appIDs.map(\.bundleIdentifier),
            ["com.example.a", "com.example.b"]
        )
        XCTAssertEqual(overview.devices.map(\.name), ["iPad", "iPhone"])
    }

    @MainActor
    func testFetchPortalOverviewWithoutSignInThrows() async {
        let service = makeService()
        do {
            _ = try await service.fetchPortalOverview()
            XCTFail("未登录应抛错，不返回空总览假装")
        } catch {
            // 预期：明确报错。
        }
    }
}

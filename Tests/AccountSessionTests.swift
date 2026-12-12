// AccountSessionTests.swift — LiveStore Phase 7 Wave 1b
//
// Apple ID 登录接缝测试：会话存取 / 过期返回 nil / signOut 清理范围 /
// 团队选择 / Anisette 模式决策 / 2FA 桥取消路径。门户与 Anisette
// 经接缝注入替身，不真联网；存储用内存替身（真实 Keychain 另有
// 探针测试，签名宿主才跑）。

import Foundation
import Security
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
    /// 最近一次 authenticate 收到的凭据（替身假数据，P8-008
    /// 验证 trim 语义；绝不放真实密码）。
    private(set) var lastAppleID: String?
    private(set) var lastPassword: String?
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
        lastAppleID = appleID
        lastPassword = password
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

private func makeAnisetteData(oneTimePassword: String = "otp") -> SideSign.AnisetteData {
    SideSign.AnisetteData(
        machineID: "machine",
        oneTimePassword: oneTimePassword,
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

    /// P8-008：密码与 Apple ID 同样去首尾空白后才进
    /// authenticate（SideStore validate() 语义），内部字符不动。
    @MainActor
    func testSignInTrimsPasswordAndAppleIDLikeSideStore() async throws {
        portal.teams = [
            SideSign.Team(identifier: "FREE1", name: "Free", type: .free)
        ]
        let service = makeService()
        try await service.signIn(
            appleID: "  user@example.com \n",
            password: "\u{3000}se cret \n"
        ) { _ in .verificationCode("123456") }
        XCTAssertEqual(portal.lastAppleID, "user@example.com")
        XCTAssertEqual(portal.lastPassword, "se cret")
    }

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

    // MARK: - P8-024 登录后导入 session expired

    /// 根因回归：currentPortalSession 必须现拉 Anisette 头覆盖
    /// 登录时持久化的旧头（one-time password 时效性，回放旧头
    /// 被 Apple 报 session expired）。替身以 ADI blob 是否已存
    /// 区分登录拉取（nil）与会话拉取（非 nil）。
    @MainActor
    func testCurrentPortalSessionFetchesFreshAnisetteData() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        let service = makeService(anisetteFetcher: { _, _, existingBlob, _ in
            if existingBlob == nil {
                return (data: makeAnisetteData(oneTimePassword: "login-otp"),
                        newAdiBlob: Data([0x01, 0x02]))
            }
            return (data: makeAnisetteData(oneTimePassword: "fresh-otp"),
                    newAdiBlob: Data([0x03]))
        })
        try await signIn(service)
        XCTAssertEqual(
            try storage.loadRecord()?.authSession.session.anisetteData.oneTimePassword,
            "login-otp"
        )

        let portalSession = try await service.currentPortalSession()
        XCTAssertEqual(portalSession?.session.anisetteData.oneTimePassword, "fresh-otp")
        XCTAssertEqual(portalSession?.session.authToken, "token")
        // 现拉产生的新 blob / 头已持久化供下次复用。
        XCTAssertEqual(try storage.loadAdiBlob(), Data([0x03]))
        XCTAssertEqual(try storage.loadAnisetteHeaders()?.oneTimePassword, "fresh-otp")
    }

    /// 现拉 Anisette 失败是瞬时失败：抛 network 错误提示重试，
    /// 不返回 nil 冒充未登录 / 会话过期误导重新登录。
    @MainActor
    func testCurrentPortalSessionAnisetteFailureThrowsTransientError() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        let service = makeService(anisetteFetcher: { _, _, existingBlob, _ in
            guard existingBlob == nil else {
                throw SideSign.AnisetteError.allServersFailed
            }
            return (data: makeAnisetteData(), newAdiBlob: Data([0x01]))
        })
        try await signIn(service)

        do {
            _ = try await service.currentPortalSession()
            XCTFail("应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "network")
            XCTAssertTrue(error.message.contains("Anisette"), "实际：\(error.message)")
        } catch {
            XCTFail("应为 AppError，实际 \(error)")
        }
        // 登录状态不受瞬时失败影响。
        XCTAssertTrue(service.snapshot.isSignedIn)
    }

    /// 会话真过期时先返回 nil，不现拉 Anisette（替身在会话
    /// 拉取时会抛错，能返回 nil 即证明未现拉）。
    @MainActor
    func testExpiredSessionReturnsNilWithoutFetchingAnisette() async throws {
        portal.teams = [SideSign.Team(identifier: "FREE1", name: "Free", type: .free)]
        portal.sessionExpiration = Date().addingTimeInterval(-60)
        let service = makeService(anisetteFetcher: { _, _, existingBlob, _ in
            guard existingBlob == nil else {
                throw SideSign.AnisetteError.allServersFailed
            }
            return (data: makeAnisetteData(), newAdiBlob: Data([0x01]))
        })
        try await signIn(service)

        let portalSession = try await service.currentPortalSession()
        XCTAssertNil(portalSession)
    }

    /// Apple session expired 原文映射为重试优先文案并附原文，
    /// 不直接断言真过期；其它 underlying 原文保持透传。
    func testSessionExpiredMappingSuggestsRetryFirst() {
        let expired = DeveloperPortalErrorMapping.appError(
            for: .underlyingError(
                code: -1,
                message: "Your session has expired. Please log in."
            )
        )
        XCTAssertEqual(expired.code, "network")
        XCTAssertTrue(
            expired.message.contains("重试") || expired.message.contains("try again"),
            "实际：\(expired.message)"
        )
        XCTAssertTrue(
            expired.message.contains("Your session has expired. Please log in."),
            "应附 Apple 原文，实际：\(expired.message)"
        )

        let other = DeveloperPortalErrorMapping.appError(
            for: .underlyingError(code: 37, message: "Maximum App ID limit reached")
        )
        XCTAssertTrue(other.message.contains("Maximum App ID limit reached"))
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpiredMessage(
            "Maximum App ID limit reached"
        ))
    }

    // MARK: - 四步蜂窝 session expired 现拉头重试

    /// 时序替身：记录 attempt / 现拉重试的调用顺序。
    private final class RetryProbe: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [String] = []
        func record(_ call: String) { lock.withLock { calls.append(call) } }
    }

    private func sessionExpiredError() -> ServerError {
        .underlyingError(
            code: -1,
            message: "Your session has expired. Please log in."
        )
    }

    /// 首次 session expired（一次性头在整批门户请求打完前过期）
    /// 自动现拉头重试一次并成功，不把瞬时失效报给用户。
    func testPortalRetryRecoversFromTransientSessionExpired() async throws {
        let probe = RetryProbe()
        let value = try await PortalSessionExpiredRetry.run(
            attempt: { () async throws -> Int in
                probe.record("attempt")
                throw self.sessionExpiredError()
            },
            retryWithFreshSession: {
                probe.record("freshRetry")
                return 42
            },
            mapError: { error, _ in error }
        )
        XCTAssertEqual(value, 42)
        XCTAssertEqual(probe.calls, ["attempt", "freshRetry"])
    }

    /// 首次成功不重试；非 session expired 错误不重试且按
    /// 未重试映射（不掩盖真失败）。
    func testPortalRetrySkipsRetryForSuccessAndOtherErrors() async throws {
        let probe = RetryProbe()
        let value = try await PortalSessionExpiredRetry.run(
            attempt: {
                probe.record("attempt")
                return 7
            },
            retryWithFreshSession: {
                probe.record("freshRetry")
                return 0
            },
            mapError: { error, _ in error }
        )
        XCTAssertEqual(value, 7)
        XCTAssertEqual(probe.calls, ["attempt"])

        var mappedAfterFreshRetry: Bool?
        do {
            _ = try await PortalSessionExpiredRetry.run(
                attempt: { () async throws -> Int in
                    probe.record("attempt")
                    throw ServerError.underlyingError(
                        code: 37,
                        message: "Maximum App ID limit reached"
                    )
                },
                retryWithFreshSession: {
                    probe.record("freshRetry")
                    return 0
                },
                mapError: { error, afterFreshRetry in
                    mappedAfterFreshRetry = afterFreshRetry
                    return error
                }
            )
            XCTFail("应抛错")
        } catch {
            XCTAssertEqual(mappedAfterFreshRetry, false)
        }
        XCTAssertEqual(probe.calls, ["attempt", "attempt"])
    }

    /// 现拉头重试仍 session expired：只重试一次，最终按
    /// afterFreshRetry=true 映射，文案与首次瞬时失效明确区分
    /// （提示很可能真过期、重新登录），仍附 Apple 原文。
    func testPortalRetryExhaustedReportsLikelyTrueExpiry() async throws {
        let probe = RetryProbe()
        do {
            _ = try await PortalSessionExpiredRetry.run(
                attempt: {
                    probe.record("attempt")
                    throw self.sessionExpiredError()
                },
                retryWithFreshSession: {
                    probe.record("freshRetry")
                    throw self.sessionExpiredError()
                },
                mapError: { error, afterFreshRetry in
                    guard let serverError = error as? ServerError else {
                        return error
                    }
                    return DeveloperPortalErrorMapping.appError(
                        for: serverError,
                        afterFreshRetry: afterFreshRetry
                    )
                }
            )
            XCTFail("应抛错")
        } catch let error as AppError {
            XCTAssertEqual(probe.calls, ["attempt", "freshRetry"])
            let transient = DeveloperPortalErrorMapping
                .sessionExpiredAppError(
                    appleMessage: "Your session has expired. Please log in."
                )
            XCTAssertNotEqual(error.message, transient.message)
            XCTAssertTrue(
                error.message.contains("fresh Anisette")
                    || error.message.contains("现拉")
                    || error.message.contains("重新登录")
                    || error.message.contains("sign in"),
                "实际：\(error.message)"
            )
            XCTAssertTrue(
                error.message.contains(
                    "Your session has expired. Please log in."
                ),
                "应附 Apple 原文，实际：\(error.message)"
            )
        } catch {
            XCTFail("应为 AppError，实际 \(error)")
        }
    }

    /// 原始错误判定只认 ServerError 的 session expired 原文，
    /// 已映射的 AppError 与其它错误不误判为可重试。
    func testIsSessionExpiredOnlyMatchesRawPortalError() {
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            sessionExpiredError()
        ))
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.underlyingError(
                code: 37, message: "Maximum App ID limit reached"
            )
        ))
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            AppError.network(
                reason: "Your session has expired. Please log in."
            )
        ))
    }

    /// 判别日志纯函数：头指纹同头相同、异头不同且不含
    /// 原值；clientTime 年龄可解析；模式描述只记 host
    /// 不记自定义地址路径（可能带令牌）。
    func testPortalRequestDiagnostics() {
        let first = PortalRequestDiagnostics.otpFingerprint("otp-a")
        XCTAssertEqual(first, PortalRequestDiagnostics.otpFingerprint("otp-a"))
        XCTAssertNotEqual(first, PortalRequestDiagnostics.otpFingerprint("otp-b"))
        XCTAssertFalse(first.contains("otp"))

        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let age = PortalRequestDiagnostics.clientTimeAge(
            clientTime: "2023-11-14T22:13:20Z", now: now
        )
        XCTAssertNotNil(age)
        XCTAssertEqual(age ?? -1, 100, accuracy: 1)
        XCTAssertNil(PortalRequestDiagnostics.clientTimeAge(
            clientTime: "not-a-time", now: now
        ))

        configuration.customAnisetteURL =
            "https://ani.example.com/secret-path-token"
        let mode = PortalRequestDiagnostics.anisetteModeDescription(
            configuration: configuration
        )
        XCTAssertTrue(mode.contains("ani.example.com"), "实际：\(mode)")
        XCTAssertFalse(mode.contains("secret-path-token"), "实际：\(mode)")
        configuration.customAnisetteURL = nil

        let detail = PortalRequestDiagnostics.portalErrorDetail(
            sessionExpiredError()
        )
        XCTAssertTrue(detail.contains("code=-1"), "实际：\(detail)")
        XCTAssertTrue(
            detail.contains("Your session has expired"),
            "实际：\(detail)"
        )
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

    /// P8-064：会话条目必须 AfterFirstUnlock（锁屏 / 后台续签要读，
    /// WhenUnlocked 锁屏读不到）；旧版 WhenUnlocked 条目解锁读时自愈升级。
    @MainActor
    func testKeychainSessionItemAccessibilityAndSelfHeal() throws {
        try requireKeychainAvailable()
        let keychain = KeychainAccountSessionStorage()
        defer {
            try? keychain.deleteRecord()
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
        let service = KeychainAccessGroups.accountSessionService
        XCTAssertEqual(
            keychainItemAccessibility(service: service, account: "auth-session"),
            keychainAfterFirstUnlock
        )
        // 模拟旧版写入：降回 WhenUnlocked，解锁读后应自愈升级。
        XCTAssertEqual(
            setKeychainItemAccessibility(
                service: service, account: "auth-session",
                accessible: keychainWhenUnlocked
            ),
            errSecSuccess
        )
        XCTAssertNotNil(try keychain.loadRecord())
        XCTAssertEqual(
            keychainItemAccessibility(service: service, account: "auth-session"),
            keychainAfterFirstUnlock
        )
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

// MARK: - P8-008 登录凭据字符完整性
//
// 深查结论的回归钉：密码与 Apple ID 同样去首尾空白（SideStore
// validate() 语义）、字段/binding 同步不回写旧值截断、组合
// 输入期间不碰字段、显示/隐藏切换保全文本、长度提示口径。
// 全部使用假数据，绝不出现真实密码。

final class SignInCredentialIntegrityTests: XCTestCase {

    // MARK: - 密码规范化（与 SideStore validate() 同语义）

    func testNormalizedPasswordTrimsEdgeWhitespaceOnly() {
        XCTAssertEqual(
            AccountSessionService.normalizedPassword("  Ab c! \n"),
            "Ab c!"
        )
        // 全角空格（中文键盘/粘贴常见）与不换行空格也在
        // .whitespacesAndNewlines 内，一并去掉。
        XCTAssertEqual(
            AccountSessionService.normalizedPassword("\u{3000}Ab1\u{00A0}"),
            "Ab1"
        )
        // 内部空格、大小写、符号原样，不做任何改写。
        XCTAssertEqual(
            AccountSessionService.normalizedPassword("a B\tC'--\""),
            "a B\tC'--\""
        )
        XCTAssertEqual(AccountSessionService.normalizedPassword("   "), "")
    }

    // MARK: - 字段/binding 同步方向（不重复、不截断）

    func testPlainFieldSyncNoActionWhenEqual() {
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "abc", bindingText: "abc",
                lastSyncedText: "abc", hasMarkedText: false
            ),
            .none
        )
    }

    func testPlainFieldSyncPullsWhenFieldAhead() {
        // 自动填充漏发 editingChanged：字段已是全串、binding
        // 还是上次同步值 ⇒ 拉回 binding，绝不把字段回写截断。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "abcdef", bindingText: "abc",
                lastSyncedText: "abc", hasMarkedText: false
            ),
            .pullFromField
        )
        // 字段侧删除同理：字段更短也是字段领先。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "ab", bindingText: "abc",
                lastSyncedText: "abc", hasMarkedText: false
            ),
            .pullFromField
        )
        // 字段被自动填充整串替换（与旧值无前缀关系）也拉回。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "xyz", bindingText: "abc",
                lastSyncedText: "abc", hasMarkedText: false
            ),
            .pullFromField
        )
    }

    func testPlainFieldSyncPushesOnExternalChange() {
        // 提交后外部清空密码：binding 偏离上次同步值 ⇒ 推入。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "abc", bindingText: "",
                lastSyncedText: "abc", hasMarkedText: false
            ),
            .pushToField
        )
        // 外部预填（Apple ID 回填）同理。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "", bindingText: "user@example.com",
                lastSyncedText: "", hasMarkedText: false
            ),
            .pushToField
        )
    }

    func testPlainFieldSyncNeverTouchesMarkedText() {
        // 组合输入（拼音未上屏）期间无论哪边领先都不碰字段，
        // 否则取消组合、吞掉未定稿字符。
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "abcni", bindingText: "abc",
                lastSyncedText: "abc", hasMarkedText: true
            ),
            .none
        )
        XCTAssertEqual(
            PlainFieldSync.action(
                fieldText: "abcni", bindingText: "",
                lastSyncedText: "abc", hasMarkedText: true
            ),
            .none
        )
    }

    // MARK: - 显示/隐藏切换

    func testSecureEntryFollowsVisibilityToggle() {
        XCTAssertTrue(
            SignInFieldLogic.isSecureEntry(isPasswordVisible: false)
        )
        XCTAssertFalse(
            SignInFieldLogic.isSecureEntry(isPasswordVisible: true)
        )
    }

    func testSecureToggleRestoresClearedTextOnly() {
        // 系统切换密文呈现清掉文本 ⇒ 恢复原文，一字符不少。
        XCTAssertEqual(
            SignInFieldLogic.textToRestoreAfterSecureToggle(
                before: "Ab c!", after: ""
            ),
            "Ab c!"
        )
        // 文本未被改动 ⇒ 不回写（不动光标/选择）。
        XCTAssertNil(
            SignInFieldLogic.textToRestoreAfterSecureToggle(
                before: "Ab c!", after: "Ab c!"
            )
        )
    }

    // MARK: - 长度提示口径

    func testCharacterCountUsesGraphemeClusters() {
        XCTAssertEqual(SignInFieldLogic.characterCount(of: ""), 0)
        XCTAssertEqual(SignInFieldLogic.characterCount(of: "Ab c!"), 5)
        // 组合字符 e + U+0301 按用户感知算 1 个字符。
        XCTAssertEqual(
            SignInFieldLogic.characterCount(of: "e\u{0301}x"), 2
        )
        // 首尾空白计入字段提示长度（提交长度则已 trim，
        // 两者不一致即暴露混入空白）。
        XCTAssertEqual(
            SignInFieldLogic.characterCount(of: " Ab1 "), 5
        )
        XCTAssertEqual(
            SignInFieldLogic.characterCount(
                of: AccountSessionService.normalizedPassword(" Ab1 ")
            ),
            3
        )
    }

    func testPasswordLengthHintTemplateAndFallback() {
        XCTAssertEqual(
            SignInFieldLogic.passwordLengthHint(
                characterCount: 12,
                template: "Password length: %lld characters"
            ),
            "Password length: 12 characters"
        )
        // 缺键时模板即 key（无占位符）⇒ 英文兜底，不显示 key。
        XCTAssertEqual(
            SignInFieldLogic.passwordLengthHint(
                characterCount: 3,
                template: "account.signin.password.length"
            ),
            "Password length: 3 characters"
        )
    }

    func testErrorMessageAppendsSubmittedLengthOnly() {
        XCTAssertEqual(
            SignInFieldLogic.errorMessage(
                "Wrong credentials",
                submittedPasswordLength: 12,
                template: "%1$@\nSubmitted password length: %2$lld characters"
            ),
            "Wrong credentials\nSubmitted password length: 12 characters"
        )
        XCTAssertEqual(
            SignInFieldLogic.errorMessage(
                "Wrong credentials",
                submittedPasswordLength: 3,
                template: "account.signin.error.passwordLength"
            ),
            "Wrong credentials\nSubmitted password length: 3 characters"
        )
    }

    func testLocalizedOrFallback() {
        XCTAssertEqual(
            SignInFieldLogic.localizedOrFallback(
                key: "account.signin.password.show",
                localized: "account.signin.password.show",
                fallback: "Show password"
            ),
            "Show password"
        )
        XCTAssertEqual(
            SignInFieldLogic.localizedOrFallback(
                key: "account.signin.password.show",
                localized: "Show",
                fallback: "Show password"
            ),
            "Show"
        )
    }
}

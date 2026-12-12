// RenewalSigningAuditTests.swift — 共享签名管线审计修复测试
//
// 覆盖 D2（每门户请求现拉新会话）、D6（session expired
// 判定形态扩展 + 重试现拉失败保留原始信息）、D7（配额
// 计数排除已过期 App ID + 下载 profile 实读校验）、
// D9（存量 364 天展示修正入口）。D8 / D10 分别在
// RenewalNotificationTests / SigningErrorMappingTests。

import Foundation
import XCTest

@testable import LiveStore

final class RenewalSigningAuditTests: XCTestCase {

    // MARK: - 替身构造

    private func makePortalSession(
        oneTimePassword: String
    ) -> PortalSession {
        PortalSession(
            session: SideSign.Session(
                dsid: "dsid",
                authToken: "token",
                anisetteData: SideSign.AnisetteData(
                    machineID: "machine",
                    oneTimePassword: oneTimePassword,
                    localUserID: "lu",
                    routingInfo: "17106176",
                    deviceID: "device",
                    serialNumber: "0",
                    clientInfo: "client",
                    userAgent: "agent",
                    clientTime: "2026-12-10T00:00:00Z",
                    locale: "en_US",
                    timeZone: "CST"
                ),
                xcodeVersion: "16.0"
            ),
            team: SideSign.Team(
                identifier: "TEAMID1234", name: "Team", type: .free
            )
        )
    }

    private final class SessionSource: @unchecked Sendable {
        private let lock = NSLock()
        private var counter = 0
        private(set) var fetchCount = 0
        private(set) var usedPasswords: [String] = []

        func next() -> Int {
            lock.withLock {
                counter += 1
                fetchCount = counter
                return counter
            }
        }

        func recordUsed(_ password: String) {
            lock.withLock { usedPasswords.append(password) }
        }
    }

    // MARK: - D2 每请求现拉

    /// 整批三个门户请求（fetchAppIDs / addAppID /
    /// download 形态）各自现拉：现拉次数 == 请求次数，
    /// 每请求拿到不同的 one-time password，不回放。
    func testPerRequestFreshSessionFetchesNewHeaderEachTime() async throws {
        let source = SessionSource()
        for _ in 0..<3 {
            try await PortalPerRequestFreshSession.run(
                freshSession: {
                    self.makePortalSession(
                        oneTimePassword: "otp-\(source.next())"
                    )
                },
                operation: { session in
                    source.recordUsed(
                        session.session.anisetteData.oneTimePassword
                    )
                }
            )
        }
        XCTAssertEqual(source.fetchCount, 3)
        XCTAssertEqual(source.usedPasswords, ["otp-1", "otp-2", "otp-3"])
        XCTAssertEqual(Set(source.usedPasswords).count, 3)
        // 指纹随头变化，日志可证明每请求新头。
        let fingerprints = source.usedPasswords.map {
            PortalRequestDiagnostics.otpFingerprint($0)
        }
        XCTAssertEqual(Set(fingerprints).count, 3)
    }

    /// 现拉失败时请求不执行、不回退旧头。
    func testPerRequestFreshSessionFailureSkipsOperation() async {
        var operationRan = false
        do {
            try await PortalPerRequestFreshSession.run(
                freshSession: {
                    throw AppError.network(reason: "anisette down")
                },
                operation: { _ in operationRan = true }
            )
            XCTFail("应抛错")
        } catch {
            XCTAssertFalse(operationRan)
        }
    }

    // MARK: - D6 session expired 判定形态

    func testSessionExpiredRecognizedForms() {
        // ServerError underlying 原文（原有形态）。
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.underlyingError(
                code: -1,
                message: "Your session has expired. Please log in."
            )
        ))
        // ServerError 其余分支 reason / 载荷带明确短语。
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.badServerResponse(
                reason: "session expired", jsonPayload: ""
            )
        ))
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.invalidResponseFormat(
                rawPayload: "<string>Your session has expired.</string>"
            )
        ))
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.missingKey(
                key: "appIds",
                jsonPayload: "expired session, log in again"
            )
        ))
        // DeveloperPortalError cause 带明确短语。
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            DeveloperPortalError.invalidAnisetteData(
                cause: "Your session has expired. Please log in."
            )
        ))
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            DeveloperPortalError.unknown(
                cause: "Session expired"
            )
        ))
        // HTTP 层包装错误描述带明确短语。
        XCTAssertTrue(DeveloperPortalErrorMapping.isSessionExpired(
            NSError(
                domain: "HTTPErrorDomain", code: 401,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Your session has expired. Please log in."
                ]
            )
        ))
    }

    func testSessionExpiredRejectsNonExplicitForms() {
        // HTTP 401 本身不是明确证据（也可能是凭据问题）。
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            NSError(
                domain: "HTTPErrorDomain", code: 401,
                userInfo: [
                    NSLocalizedDescriptionKey: "Unauthorized"
                ]
            )
        ))
        // session 与 expired 分散出现不算明确短语。
        XCTAssertFalse(
            DeveloperPortalErrorMapping.isSessionExpiredMessage(
                "session token for the expired certificate"
            )
        )
        // 非 session expired 的门户错误不误重试。
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            DeveloperPortalError.maximumAppIDLimitReached(
                cause: "Maximum App ID limit reached"
            )
        ))
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            ServerError.underlyingError(
                code: 37, message: "Maximum App ID limit reached"
            )
        ))
        // 已映射 AppError 不反推可重试。
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            AppError.network(
                reason: "Your session has expired. Please log in."
            )
        ))
        // URLError 网络失败不误判。
        XCTAssertFalse(DeveloperPortalErrorMapping.isSessionExpired(
            URLError(.timedOut)
        ))
    }

    /// D6：重试现拉新头失败时，最终文案保留首次
    /// session expired 原始信息并附现拉失败原因，
    /// 不套「现拉后仍被拒」文案。
    func testRetryFreshFetchFailurePreservesOriginalSessionExpired() async throws {
        do {
            _ = try await PortalSessionExpiredRetry.run(
                attempt: { () async throws -> Int in
                    throw ServerError.underlyingError(
                        code: -1,
                        message: "Your session has expired. Please log in."
                    )
                },
                retryWithFreshSession: { () async throws -> Int in
                    throw PortalFreshSessionFetchFailed(
                        underlying: AppError.network(
                            reason: "anisette fetch failed marker"
                        )
                    )
                },
                mapError: { error, afterFreshRetry in
                    SigningErrorMapping.appError(
                        for: error, afterFreshRetry: afterFreshRetry
                    )
                }
            )
            XCTFail("应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "network")
            XCTAssertTrue(
                error.message.contains(
                    "Your session has expired. Please log in."
                ),
                "应保留原始 session expired 信息，实际：\(error.message)"
            )
            XCTAssertTrue(
                error.message.contains("anisette fetch failed marker"),
                "应附现拉失败原因，实际：\(error.message)"
            )
            XCTAssertFalse(
                error.message.contains("fresh Anisette data. This is often"),
                "现拉失败不得套现拉后仍被拒文案，实际：\(error.message)"
            )
        } catch {
            XCTFail("应为 AppError，实际 \(error)")
        }
    }

    /// D6：DeveloperPortalError 形态的 session expired
    /// 同样触发重试一次。
    func testRetryTriggersForDeveloperPortalErrorForm() async throws {
        var attempts = 0
        let value = try await PortalSessionExpiredRetry.run(
            attempt: { () async throws -> Int in
                attempts += 1
                throw DeveloperPortalError.invalidAnisetteData(
                    cause: "Your session has expired. Please log in."
                )
            },
            retryWithFreshSession: { 42 },
            mapError: { error, _ in error }
        )
        XCTAssertEqual(value, 42)
        XCTAssertEqual(attempts, 1)
    }

    // MARK: - D7 配额计数排除已过期

    func testQuotaExcludesExpiredAppIDs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let past = now.addingTimeInterval(-day)
        let future = now.addingTimeInterval(3 * day)
        // 10 个里 1 个已过期：未过期只有 9 个，不拦截。
        var dates: [Date?] = Array(repeating: future, count: 9)
        dates.append(past)
        XCTAssertEqual(
            ResignedAppIDResolver.activeAppIDCount(
                expirationDates: dates, now: now
            ),
            9
        )
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                expirationDates: dates, isFreeTeam: true, now: now
            ),
            .allowed
        )
        // 10 个未过期 + 若干已过期：拦截且最早过期日
        // 只报未来日期，不报过去。
        dates = Array(repeating: future, count: 10)
        dates.append(past)
        dates.append(now.addingTimeInterval(-30 * day))
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                expirationDates: dates, isFreeTeam: true, now: now
            ),
            .blocked(earliestExpiration: future)
        )
        // 旧签名口径同样过滤过去日期。
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                registeredCount: 10,
                isFreeTeam: true,
                expirationDates: [past, future],
                now: now
            ),
            .blocked(earliestExpiration: future)
        )
        // 过期日未知计数（不猜已释放），且不提供日期。
        XCTAssertEqual(
            ResignedAppIDResolver.quotaDecision(
                expirationDates: Array(repeating: nil, count: 10),
                isFreeTeam: true, now: now
            ),
            .blocked(earliestExpiration: nil)
        )
        XCTAssertTrue(ResignedAppIDResolver.isExpiredAppID(
            expirationDate: past, now: now
        ))
        XCTAssertFalse(ResignedAppIDResolver.isExpiredAppID(
            expirationDate: nil, now: now
        ))
        XCTAssertFalse(ResignedAppIDResolver.isExpiredAppID(
            expirationDate: future, now: now
        ))
    }

    // MARK: - D7 下载 profile 实读校验

    private func makeProfileData(
        bundleIdentifier: String,
        teamIdentifier: String,
        expirationDate: Date
    ) throws -> Data {
        let dict: [String: Any] = [
            "Name": "Test Profile",
            "UUID": UUID().uuidString,
            "TeamIdentifier": [teamIdentifier],
            "TeamName": "Team",
            "CreationDate": expirationDate.addingTimeInterval(-86_400),
            "ExpirationDate": expirationDate,
            "Entitlements": [
                "application-identifier":
                    "\(teamIdentifier).\(bundleIdentifier)"
            ],
        ]
        // 真实 profile 是 CMS 容器，XML 前有签名头字节；
        // 解析器 Scanner 在 0 位置 scanUpToString 返回 nil，
        // fixture 必须带前缀才与真实数据同形。
        var data = Data([0x30, 0x82, 0x00, 0x00])
        data.append(try PropertyListSerialization.data(
            fromPropertyList: dict, format: .xml, options: 0
        ))
        return data
    }

    private func makeDownloadedProfile(
        data: Data,
        claimedBundleIdentifier: String,
        claimedTeamIdentifier: String,
        claimedExpiration: Date
    ) -> ProvisioningProfile {
        // 结构体字段故意与字节不一致，模拟字段掩盖错配：
        // 校验必须以实读字节为准。
        ProvisioningProfile(
            name: "Claimed",
            uuid: UUID(),
            bundleIdentifier: claimedBundleIdentifier,
            teamIdentifier: claimedTeamIdentifier,
            teamName: "Team",
            creationDate: claimedExpiration.addingTimeInterval(-86_400),
            expirationDate: claimedExpiration,
            data: data
        )
    }

    func testDownloadedProfileValidationAcceptsMatchingProfile() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(7 * 86_400)
        let data = try makeProfileData(
            bundleIdentifier: "com.example.app.TEAMID1234",
            teamIdentifier: "TEAMID1234",
            expirationDate: expiry
        )
        let downloaded = makeDownloadedProfile(
            data: data,
            claimedBundleIdentifier: "com.example.app.TEAMID1234",
            claimedTeamIdentifier: "TEAMID1234",
            claimedExpiration: expiry
        )
        let validated = try DownloadedProfileValidation.validatedProfile(
            downloaded,
            bundleIdentifier: "com.example.app.TEAMID1234",
            teamIdentifier: "TEAMID1234",
            now: now
        )
        XCTAssertEqual(
            validated.bundleIdentifier, "com.example.app.TEAMID1234"
        )
        XCTAssertEqual(validated.expirationDate, expiry)
        XCTAssertEqual(validated.teamIdentifier, "TEAMID1234")
    }

    func testDownloadedProfileValidationRejectsExpired() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try makeProfileData(
            bundleIdentifier: "com.example.app.TEAMID1234",
            teamIdentifier: "TEAMID1234",
            expirationDate: now.addingTimeInterval(-86_400)
        )
        // 字段声称未过期，字节已过期：以字节为准拒绝。
        let downloaded = makeDownloadedProfile(
            data: data,
            claimedBundleIdentifier: "com.example.app.TEAMID1234",
            claimedTeamIdentifier: "TEAMID1234",
            claimedExpiration: now.addingTimeInterval(7 * 86_400)
        )
        XCTAssertThrowsError(
            try DownloadedProfileValidation.validatedProfile(
                downloaded,
                bundleIdentifier: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234",
                now: now
            )
        ) { error in
            let message = (error as? AppError)?.message ?? "\(error)"
            XCTAssertTrue(
                message.contains("expired"), "实际：\(message)"
            )
        }
    }

    func testDownloadedProfileValidationRejectsBundleMismatch() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(7 * 86_400)
        // 字节是别的 App 的 profile，字段填目标 ID 掩盖。
        let data = try makeProfileData(
            bundleIdentifier: "com.other.app.TEAMID1234",
            teamIdentifier: "TEAMID1234",
            expirationDate: expiry
        )
        let downloaded = makeDownloadedProfile(
            data: data,
            claimedBundleIdentifier: "com.example.app.TEAMID1234",
            claimedTeamIdentifier: "TEAMID1234",
            claimedExpiration: expiry
        )
        XCTAssertThrowsError(
            try DownloadedProfileValidation.validatedProfile(
                downloaded,
                bundleIdentifier: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234",
                now: now
            )
        ) { error in
            let message = (error as? AppError)?.message ?? "\(error)"
            XCTAssertTrue(
                message.contains("com.other.app.TEAMID1234"),
                "应报实读 ID，实际：\(message)"
            )
        }
    }

    func testDownloadedProfileValidationRejectsTeamMismatch() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(7 * 86_400)
        let data = try makeProfileData(
            bundleIdentifier: "com.example.app.OTHERTEAM1",
            teamIdentifier: "OTHERTEAM1",
            expirationDate: expiry
        )
        let downloaded = makeDownloadedProfile(
            data: data,
            claimedBundleIdentifier: "com.example.app.OTHERTEAM1",
            claimedTeamIdentifier: "TEAMID1234",
            claimedExpiration: expiry
        )
        XCTAssertThrowsError(
            try DownloadedProfileValidation.validatedProfile(
                downloaded,
                bundleIdentifier: "com.example.app.OTHERTEAM1",
                teamIdentifier: "TEAMID1234",
                now: now
            )
        ) { error in
            let message = (error as? AppError)?.message ?? "\(error)"
            XCTAssertTrue(
                message.contains("OTHERTEAM1"), "实际：\(message)"
            )
        }
    }

    func testDownloadedProfileValidationRejectsUnparseableData() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let downloaded = makeDownloadedProfile(
            data: Data([0x00, 0x01, 0x02]),
            claimedBundleIdentifier: "com.example.app.TEAMID1234",
            claimedTeamIdentifier: "TEAMID1234",
            claimedExpiration: now.addingTimeInterval(7 * 86_400)
        )
        XCTAssertThrowsError(
            try DownloadedProfileValidation.validatedProfile(
                downloaded,
                bundleIdentifier: "com.example.app.TEAMID1234",
                teamIdentifier: "TEAMID1234",
                now: now
            )
        )
    }

    // MARK: - D9 存量展示修正入口

    func testNonHostDisplayExpirationCorrectsLegacy364() {
        let refreshed = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let legacy = refreshed.addingTimeInterval(364 * day)
        // 非宿主 + 已知免费团队：364 天修正为 7 天。
        XCTAssertEqual(
            ProfileExpiration.nonHostDisplayExpiration(
                expiration: legacy,
                refreshedDate: refreshed,
                isFreeTeam: true,
                isHost: false
            ),
            refreshed.addingTimeInterval(7 * day)
        )
        // 宿主行走 embedded 同步口径，不在此修正。
        XCTAssertEqual(
            ProfileExpiration.nonHostDisplayExpiration(
                expiration: legacy,
                refreshedDate: refreshed,
                isFreeTeam: true,
                isHost: true
            ),
            legacy
        )
        // 付费 / 未知团队不猜，原样展示。
        XCTAssertEqual(
            ProfileExpiration.displayExpiration(
                expiration: legacy,
                refreshedDate: refreshed,
                isFreeTeam: false
            ),
            legacy
        )
        XCTAssertEqual(
            ProfileExpiration.displayExpiration(
                expiration: legacy,
                refreshedDate: refreshed,
                isFreeTeam: nil
            ),
            legacy
        )
        // 已是 profile 口径不动；无过期日仍未知。
        let profileExpiry = refreshed.addingTimeInterval(7 * day)
        XCTAssertEqual(
            ProfileExpiration.displayExpiration(
                expiration: profileExpiry,
                refreshedDate: refreshed,
                isFreeTeam: true
            ),
            profileExpiry
        )
        XCTAssertNil(ProfileExpiration.displayExpiration(
            expiration: nil,
            refreshedDate: refreshed,
            isFreeTeam: true
        ))
    }

    func testRecordDisplayExpirationEntry() {
        let refreshed = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let record = InstalledAppRecord(
            bundleIdentifier: "com.example.app.TEAMID1234",
            name: "Example",
            target: "sideloaded",
            isActive: true,
            expirationDate: refreshed.addingTimeInterval(364 * day),
            refreshedDate: refreshed
        )
        XCTAssertEqual(
            ProfileExpiration.displayExpiration(
                for: record, isHost: false, isFreeTeam: true
            ),
            refreshed.addingTimeInterval(7 * day)
        )
        XCTAssertEqual(
            ProfileExpiration.displayExpiration(
                for: record, isHost: true, isFreeTeam: true
            ),
            refreshed.addingTimeInterval(364 * day)
        )
    }

    // MARK: - 门户瞬时重试（对齐一体版 LC）

    /// Anisette 现拉超时（账号层包装形态）/ URLError /
    /// session expired 均为瞬时；硬错误与取消不重试。
    func testPortalTransientClassification() {
        let anisetteTimeout = AppError.network(reason: LocalizedText.string(
            "account.error.anisetteFetchFailed", "请求超时"
        ))
        XCTAssertTrue(PortalTransientRetry.isTransient(anisetteTimeout))
        XCTAssertTrue(PortalTransientRetry.isTransient(
            URLError(.timedOut)
        ))
        XCTAssertTrue(PortalTransientRetry.isTransient(
            ServerError.underlyingError(
                code: -1,
                message: "Your session has expired. Please log in."
            )
        ))
        XCTAssertFalse(PortalTransientRetry.isTransient(
            AppError.network(reason: "maximum App ID limit reached")
        ))
        XCTAssertFalse(PortalTransientRetry.isTransient(
            AppError.signing(reason: "bad certificate")
        ))
        XCTAssertFalse(PortalTransientRetry.isTransient(
            CancellationError()
        ))
    }

    /// 瞬时失败重试到成功：尝试次数与 onRetry 回调一致，
    /// 每次重试都重新执行 operation（现拉新头在内）。
    func testPortalTransientRetrySucceedsWithinBound() async throws {
        var attempts = 0
        var retries: [Int] = []
        let value = try await PortalTransientRetry.run(
            delay: 0,
            onRetry: { attempt, _ in retries.append(attempt) }
        ) { () async throws -> String in
            attempts += 1
            if attempts < 3 { throw URLError(.timedOut) }
            return "ok"
        }
        XCTAssertEqual(value, "ok")
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(retries, [1, 2])
    }

    /// 瞬时失败耗尽 3 次如实抛出；硬错误只尝试一次。
    func testPortalTransientRetryBoundAndHardError() async {
        var attempts = 0
        do {
            _ = try await PortalTransientRetry.run(delay: 0) {
                () async throws -> String in
                attempts += 1
                throw URLError(.timedOut)
            }
            XCTFail("应抛错")
        } catch {
            XCTAssertEqual(attempts, PortalTransientRetry.maxAttempts)
        }
        attempts = 0
        do {
            _ = try await PortalTransientRetry.run(delay: 0) {
                () async throws -> String in
                attempts += 1
                throw AppError.network(reason: "9120")
            }
            XCTFail("应抛错")
        } catch {
            XCTAssertEqual(attempts, 1, "硬错误不得重试")
        }
    }

    // MARK: - 已注册 App ID 列表短时缓存（perf）

    func testRegisteredAppIDsCacheTTLAndTeamKey() {
        let cache = RegisteredAppIDsCache()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let appID = SideSign.AppID(
            identifier: "ABC1234567",
            name: "SampleApp",
            bundleIdentifier: "com.example.sample.TEAMID1234"
        )
        XCTAssertNil(cache.appIDs(teamIdentifier: "TEAMID1234", now: start))
        cache.store(
            teamIdentifier: "TEAMID1234",
            appIDs: [appID],
            now: start
        )
        // 窗口内同团队命中。
        XCTAssertEqual(
            cache.appIDs(
                teamIdentifier: "TEAMID1234",
                now: start.addingTimeInterval(29)
            )?.map(\.bundleIdentifier),
            ["com.example.sample.TEAMID1234"]
        )
        // 超窗不命中（回门户重取）。
        XCTAssertNil(cache.appIDs(
            teamIdentifier: "TEAMID1234",
            now: start.addingTimeInterval(31)
        ))
        // 换团队不命中（切团队不串列表）。
        XCTAssertNil(cache.appIDs(
            teamIdentifier: "OTHERTEAM1",
            now: start.addingTimeInterval(1)
        ))
    }
}

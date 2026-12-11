// AccountSessionService.swift — LiveStore Phase 7 Wave 1b
//
// Apple ID 登录 / 门户会话接线：实现 `PortalSessionProvider`（消费侧
// SideSignAdapterImpl / CertificateServiceImpl）与 `SigningCenterStore`
//（账户页 UI）。底层全部复用 vendored SideSign（GrandSlam SRP 登录 +
// 2FA 回调 + AnisetteDataManager 三模式），本文件只做宿主接线：
// 模式选择、会话持久化（Keychain）、团队选择、错误映射。
//
// Anisette 模式决策（按 Configuration，base 语义核实后定）：
// 1. isAnisetteOfflineMode → .localODA（只用已下载到本机的 ADI 库，
//    库缺失明确报错，不联网）；
// 2. customAnisetteURL 非空 → .remote(server: 自定义地址)，覆盖默认；
//    地址无效明确报错，不静默回退；
// 3. useOnDeviceAnisette（默认开，base 语义）→ .remoteODA：从服务器
//    列表源下载 ADI 库到本机后本地生成；ADI blob 可缺省，缺省时
//    AnisetteDataManager 本地 provisioning 并返回新 blob 持久化，
//    无回退远程服务器（与 base 一致，失败明确报错）；
// 4. 否则 → .remote(server: Info.plist ALTAnisetteURL，缺省
//    https://ani.sidestore.io）。
//
// 密码只用于本次 authenticate 调用，绝不落盘。会话过期时
// currentPortalSession() 返回 nil 触发重登，snapshot 标
// needsVerification；未过期时每次现拉 Anisette 头覆盖持久化
// 记录里的登录时旧头（P8-024，旧头回放会被 Apple 报 session
// expired）。登录后顺带 registerDevice（UDID 来自配对接缝
// Configuration.lcDeviceUDID），失败只记日志不阻断登录（未真机验证）。

import Combine
import Foundation
@_exported import SideSign
#if canImport(UIKit)
import UIKit
#endif

/// 门户操作窄接缝：只暴露登录流程用到的三个操作，生产实现为
/// vendored `DeveloperPortal`，测试注入替身（不真联网）。
protocol AccountPortalOperations: Sendable {
    func authenticate(
        appleID: String,
        password: String,
        anisetteData: SideSign.AnisetteData,
        xcodeVersion: String,
        machinePassword: String?,
        accountRepairHandler: DeveloperPortal.AccountRepairHandler,
        verificationHandler: DeveloperPortal.VerificationHandler?
    ) async throws -> SideSign.AuthSession

    func fetchTeams(for account: SideSign.Account, session: SideSign.Session) async throws -> [SideSign.Team]

    func registerDevice(
        name: String,
        identifier: String,
        type: SideSign.DeviceType,
        team: SideSign.Team,
        session: SideSign.Session
    ) async throws -> SideSign.Device

    func fetchAppIDs(for team: SideSign.Team, session: SideSign.Session) async throws -> [SideSign.AppID]

    func fetchDevices(for team: SideSign.Team, types: SideSign.DeviceType, session: SideSign.Session) async throws -> [SideSign.Device]
}

extension DeveloperPortal: AccountPortalOperations {}

@MainActor
public final class AccountSessionService: ObservableObject, SigningCenterStore, PortalSessionProvider {

    /// Anisette 获取接缝（测试注入替身，不真联网）。请求头由
    /// 客户端配置覆盖构造（P8-009，与 SideStore makeRequestHeaders
    /// 同语义），不再回放上次登录保存的 Anisette 头。
    typealias AnisetteFetcher = @Sendable (
        _ mode: SideSign.AnisetteMode,
        _ identifier: UUID,
        _ existingAdiBlob: Data?,
        _ headers: AnisetteRequestHeaders
    ) async throws -> (data: SideSign.AnisetteData, newAdiBlob: Data?)

    @Published public private(set) var snapshot: SigningCenterSnapshot

    private let configuration: Configuration
    private let storage: any AccountSessionStorage
    private let portal: any AccountPortalOperations
    private let anisetteFetcher: AnisetteFetcher
    private let logger: UnifiedLogger
    private var isSigningIn = false

    /// 生产组装：Keychain 存储 + SideSign 共享门户 + AnisetteDataManager。
    public convenience init(configuration: Configuration, logger: UnifiedLogger = .shared) {
        self.init(
            configuration: configuration,
            storage: KeychainAccountSessionStorage(logger: logger),
            portal: DeveloperPortal.shared,
            anisetteFetcher: { mode, identifier, existingAdiBlob, headers in
                try await AnisetteDataManager.shared.fetchAnisetteData(
                    mode: mode,
                    identifier: identifier,
                    existingAdiBlob: existingAdiBlob,
                    headers: headers
                )
            },
            logger: logger
        )
    }

    init(
        configuration: Configuration,
        storage: any AccountSessionStorage,
        portal: any AccountPortalOperations,
        anisetteFetcher: @escaping AnisetteFetcher,
        logger: UnifiedLogger = .shared
    ) {
        self.configuration = configuration
        self.storage = storage
        self.portal = portal
        self.anisetteFetcher = anisetteFetcher
        self.logger = logger
        let record = try? storage.loadRecord()
        self.snapshot = Self.makeSnapshot(record: record ?? nil)
    }

    // MARK: - PortalSessionProvider

    /// 当前门户会话；未登录或会话过期返回 nil（触发重登，不伪造）。
    ///
    /// Anisette 头必须每次现拉（P8-024，真机 2026-12-10 导入报
    /// 「Your session has expired. Please log in.」根因）：持久化
    /// 记录里的 `session.anisetteData` 是登录那一刻的头，其
    /// one-time password / clientTime 是时效性的，回放旧头会被
    /// Apple 以 session expired 拒绝——登录后紧接着的 fetchTeams
    /// 因头还新鲜而成功，稍后导入必失败。SideStore
    /// `getAuthenticatedSession()` 同理每次现拉（注释 "one time
    /// pass"），只持久化 dsid + token；SideSign CLI 每次门户操作
    /// 前也现拉并覆盖 `session.anisetteData`。
    ///
    /// 现拉失败是瞬时网络问题，抛 `AppError.network` 提示重试，
    /// 绝不返回 nil 冒充未登录 / 会话过期误导重新登录。
    public nonisolated func currentPortalSession() async throws -> PortalSession? {
        guard let record = try storage.loadRecord() else { return nil }
        guard !record.authSession.session.isExpired else { return nil }
        guard var team = record.teams.first(where: { $0.identifier == record.selectedTeamID })
            ?? record.teams.first
        else { return nil }
        // Team 的 Codable 不带 account，读回时重新组装。
        team.account = record.authSession.account

        let mode = try Self.resolveAnisetteMode(configuration: configuration)
        let identifier = try Self.resolveAnisetteIdentifier(storage: storage)
        let existingBlob = try storage.loadAdiBlob()
        let clientConfiguration = AnisetteClientConfiguration(
            configuration: configuration
        )
        let fresh: (data: SideSign.AnisetteData, newAdiBlob: Data?)
        do {
            fresh = try await anisetteFetcher(
                mode, identifier, existingBlob,
                clientConfiguration.makeRequestHeaders()
            )
        } catch let error as AppError {
            throw error
        } catch {
            logger.error(
                error,
                context: "取门户会话时获取 Anisette 数据失败（瞬时失败，提示重试而非重新登录）",
                category: .signing
            )
            throw AppError.network(reason: LocalizedText.string(
                "account.error.anisetteFetchFailed",
                error.localizedDescription
            ))
        }
        // provisioning 产生的新 blob / 头尽力持久化（与登录一致）；
        // 保存失败只记日志不阻断本次门户操作——令牌本身有效，
        // 下次现拉会重新 provisioning。
        if let newAdiBlob = fresh.newAdiBlob {
            do {
                try storage.saveAdiBlob(newAdiBlob)
            } catch {
                logger.warning(
                    "保存新 ADI blob 失败（不阻断本次操作）：\(error.localizedDescription)",
                    category: .signing
                )
            }
        }
        do {
            try storage.saveAnisetteHeaders(fresh.data)
        } catch {
            logger.warning(
                "保存 Anisette 头失败（不阻断本次操作）：\(error.localizedDescription)",
                category: .signing
            )
        }

        var session = record.authSession.session
        session.anisetteData = fresh.data
        session.xcodeVersion = clientConfiguration.resolvedXcodeVersion
        return PortalSession(session: session, team: team)
    }

    // MARK: - SigningCenterStore

    public func signIn(
        appleID: String,
        password: String,
        verificationHandler: @escaping AccountVerificationHandler
    ) async throws {
        let trimmedID = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        // 密码同样去首尾空白（P8-008 深查）：SideStore
        // AuthenticationViewController.validate() 对 Apple ID 与
        // 密码都 trimmingCharacters(.whitespacesAndNewlines) 后才
        // 提交；此前本服务只 trim Apple ID、密码原样进 SRP，粘贴 /
        // 自动填充 / 中文键盘带入的首尾空格（含全角空格）会让
        // 正确密码也被 Apple 判错。内部字符一律不动。
        let trimmedPassword = Self.normalizedPassword(password)
        guard !trimmedID.isEmpty, !trimmedPassword.isEmpty else {
            let error = AppError.validation(reason: LocalizedText.string("account.error.emptyCredentials"))
            logger.warning(
                presentedMessage: error.message,
                context: "Apple ID 登录失败",
                category: .signing
            )
            throw error
        }
        guard !isSigningIn else {
            let error = AppError.validation(reason: LocalizedText.string("account.error.signInInProgress"))
            logger.warning(
                presentedMessage: error.message,
                context: "Apple ID 登录失败",
                category: .signing
            )
            throw error
        }
        isSigningIn = true
        defer { isSigningIn = false }

        do {
            let mode = try Self.resolveAnisetteMode(configuration: configuration)
            let identifier = try resolveAnisetteIdentifier()
            let existingBlob = try storage.loadAdiBlob()
            let clientConfiguration = AnisetteClientConfiguration(
                configuration: configuration
            )

            let (anisetteData, newAdiBlob) = try await anisetteFetcher(
                mode, identifier, existingBlob,
                clientConfiguration.makeRequestHeaders()
            )
            // ADI blob / 头在 provisioning 成功后立即持久化（与 base 一致），
            // 即使后续认证失败也保留，避免重复 provisioning。
            if let newAdiBlob {
                try storage.saveAdiBlob(newAdiBlob)
            }
            try storage.saveAnisetteHeaders(anisetteData)

            let authSession = try await portal.authenticate(
                appleID: trimmedID,
                password: trimmedPassword,
                anisetteData: anisetteData,
                xcodeVersion: clientConfiguration.resolvedXcodeVersion,
                machinePassword: nil,
                accountRepairHandler: DeveloperPortal.defaultAccountRepairHandler,
                verificationHandler: { request in
                    let response = try await verificationHandler(Self.mapRequest(request))
                    return Self.mapResponse(response)
                }
            )

            let teams = try await portal.fetchTeams(
                for: authSession.account,
                session: authSession.session
            )
            guard !teams.isEmpty else {
                throw AppError.signing(reason: LocalizedText.string("account.error.noTeam"))
            }
            let previousRecord = (try? storage.loadRecord()) ?? nil
            let preferredTeamID = (previousRecord?.authSession.account.appleID == authSession.account.appleID)
                ? previousRecord?.selectedTeamID
                : nil
            guard let selectedTeam = Self.selectTeam(from: teams, preferredTeamID: preferredTeamID) else {
                throw AppError.signing(reason: LocalizedText.string("account.error.noTeam"))
            }

            let record = StoredAccountRecord(
                authSession: authSession,
                teams: teams,
                selectedTeamID: selectedTeam.identifier
            )
            try storage.saveRecord(record)
            persistMetadata(record: record)
            snapshot = Self.makeSnapshot(record: record)
            logger.info("Apple ID 登录成功，团队 \(selectedTeam.identifier)。", category: .signing)

            await registerDeviceBestEffort(record: record, team: selectedTeam)
        } catch let error as AppError {
            // 登录失败统一记 error 日志（弹窗同时可见，P8-023）；
            // 非 AppError 经 mapError 记录，不重复。
            logger.error(error, context: "Apple ID 登录失败", category: .signing)
            throw error
        } catch {
            throw mapError(error)
        }
    }

    /// 提交前密码规范化（P8-008）：只去首尾空白/换行，与
    /// SideStore validate() 同语义；大小写、内部空格、Unicode
    /// 组合形式一律原样。UI 用同一函数算「本次提交密码长度」，
    /// 保证提示长度与真正进 SRP 的一致。只算长度、绝不记录内容。
    nonisolated static func normalizedPassword(_ password: String) -> String {
        password.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func refreshAccountStatus() async throws {
        let record = try storage.loadRecord()
        snapshot = Self.makeSnapshot(record: record)
    }

    /// 登出：会话条目总是删除；ADI blob + 标识、Anisette 头按
    /// keepAnisetteDataAfterLogout / keepAnisetteHeadersAfterLogout
    /// 决定是否保留供下次登录复用（默认都保留，与 base 一致）。
    public func signOut() async throws {
        var firstError: Error?
        func attempt(_ operation: () throws -> Void) {
            do { try operation() } catch { if firstError == nil { firstError = error } }
        }
        attempt { try storage.deleteRecord() }
        if !configuration.keepAnisetteDataAfterLogout {
            attempt { try storage.deleteAdiBlob() }
            attempt { try storage.deleteAnisetteIdentifier() }
        }
        if !configuration.keepAnisetteHeadersAfterLogout {
            attempt { try storage.deleteAnisetteHeaders() }
        }
        configuration.accountDisplayName = nil
        configuration.accountEmail = nil
        configuration.accountTeamID = nil
        configuration.accountTeamIsFree = nil
        // lcCertificateTeamId 是证书元数据，不随登出清除。
        snapshot = Self.makeSnapshot(record: (try? storage.loadRecord()) ?? nil)
        if let firstError {
            throw firstError
        }
        logger.info("Apple ID 已退出登录。", category: .signing)
    }

    /// Reset adi.pb（P8-009/P8-008，与 SideStore 同语义）：无条件清
    /// ADI blob + 保存的 Anisette 头并登出，下次登录重新
    /// provisioning；Anisette identifier 与签名证书保留（SideStore
    /// clearSignInInfo(keepAnisetteData: false) 只清 adiPb，不动
    /// identifier——换 identifier 会让 Apple 把本机当新设备）。
    public func resetAnisetteProvisioning() async throws {
        var firstError: Error?
        func attempt(_ operation: () throws -> Void) {
            do { try operation() } catch { if firstError == nil { firstError = error } }
        }
        attempt { try storage.deleteAdiBlob() }
        attempt { try storage.deleteAnisetteHeaders() }
        attempt { try storage.deleteRecord() }
        configuration.accountDisplayName = nil
        configuration.accountEmail = nil
        configuration.accountTeamID = nil
        configuration.accountTeamIsFree = nil
        AnisetteDataManager.shared.clearCache()
        snapshot = Self.makeSnapshot(record: (try? storage.loadRecord()) ?? nil)
        if let firstError {
            throw firstError
        }
        logger.info("已重置 adi.pb 并退出登录（证书与 identifier 保留）。", category: .signing)
    }

    public func switchTeam(teamIdentifier: String) async throws {
        guard var record = try storage.loadRecord() else {
            throw AppError.signing(reason: LocalizedText.string("account.error.notSignedInSwitchTeam"))
        }
        guard record.teams.contains(where: { $0.identifier == teamIdentifier }) else {
            throw AppError.validation(reason: LocalizedText.string("account.error.teamNotInAccount", teamIdentifier))
        }
        record.selectedTeamID = teamIdentifier
        try storage.saveRecord(record)
        persistMetadata(record: record)
        snapshot = Self.makeSnapshot(record: record)
    }

    /// 门户总览（只读）：当前团队 App ID + 设备列表。
    public func fetchPortalOverview() async throws -> PortalOverview {
        guard let portalSession = try await currentPortalSession() else {
            throw AppError.signing(reason: LocalizedText.string("account.error.sessionExpired"))
        }
        async let appIDs = portal.fetchAppIDs(for: portalSession.team, session: portalSession.session)
        async let devices = portal.fetchDevices(for: portalSession.team, types: .all, session: portalSession.session)
        let (fetchedAppIDs, fetchedDevices) = try await (appIDs, devices)
        return PortalOverview(
            appIDs: fetchedAppIDs.map {
                PortalAppIDInfo(
                    identifier: $0.identifier,
                    name: $0.name,
                    bundleIdentifier: $0.bundleIdentifier,
                    expirationDate: $0.expirationDate
                )
            }.sorted { $0.bundleIdentifier < $1.bundleIdentifier },
            devices: fetchedDevices.map {
                PortalDeviceInfo(identifier: $0.identifier, name: $0.name, status: $0.status)
            }.sorted { $0.name < $1.name }
        )
    }

    // MARK: - Anisette 模式与标识

    /// 按 Configuration 选 Anisette 模式（决策见文件头）。
    nonisolated static func resolveAnisetteMode(configuration: Configuration) throws -> SideSign.AnisetteMode {
        if configuration.isAnisetteOfflineMode {
            return .localODA(libsDir: AnisetteDataManager.shared.libsDir)
        }
        if let custom = configuration.customAnisetteURL?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty
        {
            guard let url = URL(string: custom), url.scheme != nil, url.host != nil else {
                throw AppError.validation(reason: LocalizedText.string("account.error.invalidAnisetteURL", custom))
            }
            return .remote(server: url)
        }
        if configuration.useOnDeviceAnisette {
            // base 语义：服务器列表源 + ODA 元数据回退地址（AppConstants）。
            return .remoteODA(
                sourceURL: URL(string: "https://servers.sidestore.io/servers.json")!,
                fallbackURL: URL(string: "https://zzz.haus/oda.json")!
            )
        }
        return .remote(server: defaultRemoteAnisetteURL())
    }

    /// 默认远程 Anisette 地址：Info.plist ALTAnisetteURL，缺省官方地址。
    nonisolated static func defaultRemoteAnisetteURL() -> URL {
        if let value = Bundle.main.object(forInfoDictionaryKey: "ALTAnisetteURL") as? String,
           let url = URL(string: value), url.host != nil
        {
            return url
        }
        return URL(string: "https://ani.sidestore.io")!
    }

    /// 稳定的 Anisette 设备标识：已存则复用，否则生成并持久化。
    private func resolveAnisetteIdentifier() throws -> UUID {
        try Self.resolveAnisetteIdentifier(storage: storage)
    }

    /// 同上，nonisolated 版供 `currentPortalSession()` 现拉共用。
    nonisolated static func resolveAnisetteIdentifier(
        storage: any AccountSessionStorage
    ) throws -> UUID {
        if let stored = try storage.loadAnisetteIdentifier(),
           let uuid = UUID(uuidString: stored)
        {
            return uuid
        }
        let generated = UUID()
        try storage.saveAnisetteIdentifier(generated.uuidString)
        return generated
    }

    // MARK: - 团队选择与快照

    /// 选团队：同账号重登优先保留上次选择；否则免费团队优先，
    /// 无免费团队取第一个。
    nonisolated static func selectTeam(from teams: [SideSign.Team], preferredTeamID: String?) -> SideSign.Team? {
        if let preferredTeamID,
           let preferred = teams.first(where: { $0.identifier == preferredTeamID })
        {
            return preferred
        }
        return teams.first(where: { $0.type == .free }) ?? teams.first
    }

    nonisolated static func makeSnapshot(record: StoredAccountRecord?) -> SigningCenterSnapshot {
        guard let record else { return SigningCenterSnapshot() }
        let expired = record.authSession.session.isExpired
        let selected = record.teams.first(where: { $0.identifier == record.selectedTeamID })
            ?? record.teams.first
        return SigningCenterSnapshot(
            isSignedIn: !expired,
            accountName: record.authSession.account.name,
            accountEmail: record.authSession.account.appleID,
            teamIdentifier: selected?.identifier,
            teamName: selected?.name,
            teams: record.teams.map {
                SigningTeamInfo(identifier: $0.identifier, name: $0.name, isFree: $0.type == .free)
            },
            needsVerification: expired
        )
    }

    private func persistMetadata(record: StoredAccountRecord) {
        configuration.accountDisplayName = record.authSession.account.name
        configuration.accountEmail = record.authSession.account.appleID
        configuration.accountTeamID = record.selectedTeamID
        // P8-046：选中团队是否免费（门户 Team.type）。无选中团队
        // （团队列表为空或 ID 对不上）时写 nil = 未知，判定层
        // 保守按免费处理；不以团队名或 Team ID 推断。
        if let selected = record.teams.first(where: { $0.identifier == record.selectedTeamID }) {
            configuration.accountTeamIsFree = selected.type == .free
        } else {
            configuration.accountTeamIsFree = nil
        }
        configuration.lcCertificateTeamId = record.selectedTeamID
    }

    // MARK: - 设备注册（尽力而为，未真机验证）

    private func registerDeviceBestEffort(record: StoredAccountRecord, team: SideSign.Team) async {
        let udid = configuration.lcDeviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !udid.isEmpty else {
            logger.debug("无设备 UDID（配对未完成），跳过登录后设备注册。", category: .signing)
            return
        }
        var teamWithAccount = team
        teamWithAccount.account = record.authSession.account
        do {
            _ = try await portal.registerDevice(
                name: Self.deviceName(),
                identifier: udid,
                type: Self.deviceType(),
                team: teamWithAccount,
                session: record.authSession.session
            )
            configuration.isDeviceRegistered = true
            logger.info("登录后设备注册完成。", category: .signing)
        } catch let error as SideSign.DeveloperPortalError {
            if case .deviceAlreadyRegistered = error {
                configuration.isDeviceRegistered = true
                logger.debug("设备已在团队中注册。", category: .signing)
            } else {
                logger.warning("登录后设备注册失败（不阻断登录）：\(error.localizedDescription)", category: .signing)
            }
        } catch {
            logger.warning("登录后设备注册失败（不阻断登录）：\(error.localizedDescription)", category: .signing)
        }
    }

    private static func deviceName() -> String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return "LiveStore"
        #endif
    }

    private static func deviceType() -> SideSign.DeviceType {
        #if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #else
        return .iPhone
        #endif
    }

    // MARK: - 2FA 镜像类型互译

    nonisolated static func mapRequest(_ request: SideSign.TwoFactorRequest) -> AccountVerificationRequest {
        switch request {
        case .selectDeliveryMethod(let preferredMode, let phoneNumbers):
            return .selectDeliveryMethod(
                preferredMode: mapMode(preferredMode),
                phoneNumbers: phoneNumbers.map { AccountTrustedPhoneNumber(id: $0.id, number: $0.number) }
            )
        case .trustedDevice(let error):
            return .trustedDevice(error: error)
        case .sms(let phoneNumbers, let activeID, let error):
            return .sms(
                phoneNumbers: phoneNumbers.map { AccountTrustedPhoneNumber(id: $0.id, number: $0.number) },
                activeID: activeID,
                error: error
            )
        case .voice(let phoneNumbers, let activeID, let error):
            return .voice(
                phoneNumbers: phoneNumbers.map { AccountTrustedPhoneNumber(id: $0.id, number: $0.number) },
                activeID: activeID,
                error: error
            )
        }
    }

    nonisolated static func mapResponse(_ response: AccountVerificationResponse) -> SideSign.TwoFactorResponse {
        switch response {
        case .verificationCode(let code):
            return .verificationCode(code)
        case .requestTrustedDevice:
            return .requestTrustedDevice
        case .requestSMS(let phoneID):
            return .requestSMS(phoneID: phoneID)
        case .requestVoice(let phoneID):
            return .requestVoice(phoneID: phoneID)
        case .cancel:
            return .cancel
        }
    }

    private nonisolated static func mapMode(_ mode: SideSign.TwoFactorDeliveryMode) -> AccountVerificationDeliveryMode {
        switch mode {
        case .trustedDevice: return .trustedDevice
        case .sms: return .sms
        case .voice: return .voice
        }
    }

    // MARK: - 错误映射

    /// 本地化主文案 + Apple 原文附注（P8-008）：cause 是 Apple 返回
    /// 的错误描述（GrandSlam `em` 等），不含密码；为空、与主文案
    /// 重复或疑似整页 HTML 时不附，避免把页面原文甩给用户。
    nonisolated static func withAppleDetail(main: String, cause: String?) -> String {
        guard let cause else { return main }
        let detail = cause.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty, detail != main, !detail.contains("<html") else {
            return main
        }
        let composed = LocalizedText.string("account.error.appleDetail", main, detail)
        // 新键补进 xcstrings 前 LocalizedText 回退为 key 本身，
        // 此时手动拼接，保证原文附注不丢（补键后走本地化模板）。
        return composed == "account.error.appleDetail"
            ? "\(main)\nApple: \(detail)"
            : composed
    }

    /// 底层错误 → AppError：本地化主文案打头，Apple 原文（cause）
    /// 作附注透传（P8-008），不再只进日志。无 cause 的 case
    /// （userCancelled / requiresTwoFactorAuthentication / noTeams）
    /// 只有主文案；其余 case 走 default，localizedDescription 本身
    /// 已含 cause 原文。accountRepairRequired 已带 Apple message。
    private func mapError(_ error: Error) -> AppError {
        logger.error(error, context: "Apple ID 登录失败", category: .signing)
        if let portalError = error as? SideSign.DeveloperPortalError {
            switch portalError {
            case .incorrectCredentials(let cause):
                return .signing(reason: Self.withAppleDetail(
                    main: LocalizedText.string("account.error.wrongCredentials"),
                    cause: cause
                ))
            case .userCancelled:
                return .signing(reason: LocalizedText.string("account.error.signInCancelled"))
            case .requiresTwoFactorAuthentication:
                return .signing(reason: LocalizedText.string("account.error.twoFactorIncomplete"))
            case .incorrectVerificationCode(let cause):
                return .signing(reason: Self.withAppleDetail(
                    main: LocalizedText.string("account.error.wrongVerificationCode"),
                    cause: cause
                ))
            case .noTeams:
                return .signing(reason: LocalizedText.string("account.error.noTeam"))
            case .tooManyAttempts(let cause):
                return .signing(reason: Self.withAppleDetail(
                    main: LocalizedText.string("account.error.tooManyAttempts"),
                    cause: cause
                ))
            case .appSpecificPasswordRequired(let cause):
                return .signing(reason: Self.withAppleDetail(
                    main: LocalizedText.string("account.error.appSpecificPasswordRequired"),
                    cause: cause
                ))
            case .accountRepairRequired(_, let message):
                return .signing(reason: LocalizedText.string("account.error.accountRepairRequired", message))
            case .invalidAnisetteData(let cause):
                return .network(reason: Self.withAppleDetail(
                    main: LocalizedText.string("account.error.anisetteDataInvalid"),
                    cause: cause
                ))
            default:
                return .signing(reason: portalError.localizedDescription)
            }
        }
        if let serverError = error as? SideSign.ServerError {
            // Apple 报 session expired 多为 Anisette 头瞬时失效的
            // 误报（旧 fork 教训 / P8-024），先提示重试、仍失败
            // 再重新登录，不直接断言真过期。
            if case .underlyingError(_, let message) = serverError,
               DeveloperPortalErrorMapping.isSessionExpiredMessage(message)
            {
                return DeveloperPortalErrorMapping.sessionExpiredAppError(
                    appleMessage: message
                )
            }
            // Apple 503 返回整页 HTML，不要把原文甩给用户（P8-008）。
            let raw = serverError.localizedDescription
            if raw.contains("503") || raw.contains("<html") {
                return .network(reason: LocalizedText.string("account.error.appleUnavailable"))
            }
        }
        if let anisetteError = error as? SideSign.AnisetteError {
            return .network(reason: LocalizedText.string("account.error.anisetteFetchFailed", anisetteError.localizedDescription))
        }
        return .signing(reason: error.localizedDescription)
    }
}

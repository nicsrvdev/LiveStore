// AccountViewModel.swift — LiveStore Phase 7 Wave 1b
//
// 账户页 ViewModel：UI 层只依赖本类型（模块依赖方向：UI 不直接引用
// Features Store 协议，与 LoopbackConfigViewModel 同款分层）。
// 持有 SigningCenterStore 与双重验证桥，把快照与错误发布给账户页
// 与登录 sheet；动作失败以 errorMessage 明确呈现，不静默吞掉。

import Combine
import Foundation

/// 自动获取证书的触发点（P8-027）：已登录但本机无可用
/// 活动证书时自动同步，不靠用户去设置手动获取。
public enum CertificateAutoSyncTrigger: String, Sendable {
    /// App 启动 / 登录态恢复后。
    case appLaunch
    /// 进入账户 / 设置页刷新时。
    case accountPage
    /// 删除证书后（删到无可用证书）。
    case certificateDeleted
    /// 进入「我的应用」时。
    case myApps
    /// ID 签名导入检查前。
    case beforeInstall
}

/// 自动获取证书的结果：调用方（删证书页 / 安装检查）
/// 据此如实呈现，未登录与会话过期明确区分，不把
/// 「证书库为空」误报成「未登录」。
public enum CertificateAutoSyncResult: Equatable, Sendable {
    /// 已有 / 已获取可用活动证书。
    case ready
    /// 未登录 Apple ID。
    case notSignedIn
    /// 已存会话已过期，需重新登录。
    case sessionExpired
    /// 上次自动同步失败，退避期内不反复申请。
    case backingOff(until: Date)
    /// 同步失败（文案已入日志与状态行）。
    case failed(message: String)
    /// 证书服务未注入。
    case unavailable

    /// 阻断后续动作时的用户文案；`.ready` 为 nil。
    public var failureMessage: String? {
        switch self {
        case .ready:
            return nil
        case .notSignedIn, .unavailable:
            return LocalizedText.string("cert.sync.notSignedIn")
        case .sessionExpired:
            return LocalizedText.string("cert.sync.sessionExpired")
        case .backingOff(let until):
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return LocalizedText.string(
                "cert.sync.backingOff",
                formatter.string(from: until)
            )
        case .failed(let message):
            return message
        }
    }
}

@MainActor
public final class AccountViewModel: ObservableObject {

    /// 当前账号快照（登录 / 登出 / 切团队后刷新）。
    @Published public private(set) var snapshot: SigningCenterSnapshot
    /// 最近一次动作失败原因；UI 以 alert 呈现后清掉。
    @Published public var errorMessage: String?
    /// 本机统一证书库的证书张数（与证书库一致的唯一计数
    /// 来源）；nil 表示尚未加载 / 证书服务未注入。
    @Published public private(set) var certificateCount: Int?
    /// 本机是否有活动证书；nil 表示尚未加载。
    @Published public private(set) var hasActiveCertificate: Bool?
    /// 是否正在同步 / 重新加载证书（行内 spinner）。
    @Published public private(set) var isSyncingCertificate = false
    /// 最近一次证书同步的完成反馈；失败走 errorMessage。
    @Published public var certificateStatusMessage: String?

    /// 双重验证桥：登录 sheet 观察其 pendingRequest 渲染验证码输入。
    public let twoFactorBridge = TwoFactorBridge()

    private let store: any SigningCenterStore
    private let certificateService: (any CertificateService)?
    private let logger: UnifiedLogger
    private let nowProvider: @Sendable () -> Date

    /// 进行中的证书同步（防重入）：自动触发、登录同步、
    /// 手动重新加载并发时只跑一份、共享结果。
    private var syncTask: (
        id: UUID,
        task: Task<Result<CertificateSyncOutcome, Error>, Never>
    )?
    /// 最近一次同步失败（团队 + 时刻）：自动触发退避
    /// 判定用；切团队后旧团队的失败不挡新团队。
    private var lastSyncFailure: (teamIdentifier: String?, at: Date)?

    public init(
        store: any SigningCenterStore,
        certificateService: (any CertificateService)? = nil,
        logger: UnifiedLogger = .shared,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.certificateService = certificateService
        self.logger = logger
        self.nowProvider = nowProvider
        self.snapshot = store.snapshot
    }

    /// 进页 / 动作后刷新快照与证书计数。
    public func refresh() async {
        do {
            try await store.refreshAccountStatus()
        } catch {
            logger.error(error, context: "账户状态刷新失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        snapshot = store.snapshot
        await refreshCertificateStatus()
        // 进账户 / 设置页时已登录空库自动获取（P8-027）；
        // 判定与退避在 ensure 内，已有可用证不触发。
        _ = await ensureCertificateIfNeeded(trigger: .accountPage)
    }

    /// 重读统一证书库的计数与活动状态（账户页计数与证书
    /// 库一致；查询失败保持 nil 显示「—」，不填假 0）。
    public func refreshCertificateStatus() async {
        guard let certificateService else { return }
        do {
            let certificates = try await certificateService.listCertificates()
            certificateCount = certificates.count
            hasActiveCertificate = certificates.contains(where: \.isActive)
        } catch {
            logger.error(error, context: "账户页证书计数刷新失败", category: .signing)
        }
    }

    /// 登录；成功返回 true。双重验证经 twoFactorBridge 与 UI 交互，
    /// 取消时登录明确失败并返回 false（错误进 errorMessage）。
    public func signIn(appleID: String, password: String) async -> Bool {
        let bridge = twoFactorBridge
        do {
            try await store.signIn(
                appleID: appleID,
                password: password,
                verificationHandler: { request in
                    await bridge.handle(request)
                }
            )
            snapshot = store.snapshot
            // 登录成功后自动同步证书（真机 2026-12-10：此前
            // 登录只注册设备、从不拉证书，删掉导入证后账户
            // 页静默 0 张）。同步失败不推翻登录成功，但必须
            // 明确报错并留重新加载入口，绝不静默。
            await syncCertificateAfterSignIn()
            return true
        } catch {
            // 登录失败已在 AccountSessionService 记 error 日志，
            // 此处只呈现，不重复记录（P8-023）。
            errorMessage = error.localizedDescription
            snapshot = store.snapshot
            return false
        }
    }

    public func signOut() async {
        do {
            try await store.signOut()
        } catch {
            logger.error(error, context: "退出登录失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        snapshot = store.snapshot
        certificateStatusMessage = nil
        await refreshCertificateStatus()
    }

    public func switchTeam(teamIdentifier: String) async {
        do {
            try await store.switchTeam(teamIdentifier: teamIdentifier)
            snapshot = store.snapshot
            // 切团队同理：新团队无本机可用证书时自动同步，
            // 不留「已登录但 0 张」的静默状态。
            await syncCertificateAfterSignIn()
            return
        } catch {
            logger.error(error, context: "切换团队失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        snapshot = store.snapshot
    }

    /// 账户页一键重新加载证书：与登录自动同步、证书页
    /// 获取行共用同一后端 `syncCertificateFromPortal`。
    /// 手动触发不受自动退避约束；未登录 / 达上限时后端
    /// 如实报错，进 errorMessage。
    public func reloadCertificate() async {
        guard certificateService != nil else {
            errorMessage = LocalizedText.string("cert.error.sessionRequired")
            return
        }
        guard !isSyncingCertificate else { return }
        certificateStatusMessage = nil
        switch await runSyncCoalesced() {
        case .success(let outcome):
            certificateStatusMessage = Self.statusMessage(for: outcome)
        case .failure(let error):
            logger.error(error, context: "重新加载证书失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        await refreshCertificateStatus()
    }

    /// 已登录但本机无可用活动证书时自动获取证书
    /// （P8-027）：启动恢复、删证书后、进我的应用、
    /// 导入前、账户页共用此入口，复用 P8-025 同步链路。
    ///
    /// 判定必须在会话恢复完成后：先 `refreshAccountStatus`
    /// 从 Keychain 重读已存记录并重算过期，再判定——
    /// 不拿启动瞬间可能未恢复的快照误判未登录。会话
    /// 真丢失（无记录）与已存会话过期（needsVerification）
    /// 结果明确区分。防重入与失败退避见
    /// `CertificateAutoSyncLogic`；失败入 error 日志并
    /// 写状态行 / errorMessage，不静默。
    @discardableResult
    public func ensureCertificateIfNeeded(
        trigger: CertificateAutoSyncTrigger
    ) async -> CertificateAutoSyncResult {
        do {
            try await store.refreshAccountStatus()
        } catch {
            logger.error(
                error, context: "自动获取证书前恢复登录态失败",
                category: .signing
            )
            return .failed(message: error.localizedDescription)
        }
        snapshot = store.snapshot
        guard let certificateService else { return .unavailable }
        let certificates: [CertificateRecord]
        do {
            certificates = try await certificateService.listCertificates()
        } catch {
            logger.error(
                error, context: "自动获取证书前读取证书库失败",
                category: .signing
            )
            return .failed(message: error.localizedDescription)
        }
        let lastFailureAt = lastSyncFailure.flatMap { failure in
            failure.teamIdentifier == snapshot.teamIdentifier
                ? failure.at : nil
        }
        let decision = CertificateAutoSyncLogic.decide(
            isSignedIn: snapshot.isSignedIn,
            certificates: certificates,
            expectedTeamIdentifier: snapshot.teamIdentifier,
            isSyncing: syncTask != nil,
            lastFailureAt: lastFailureAt,
            now: nowProvider()
        )
        switch decision {
        case .skipNotSignedIn:
            if snapshot.needsVerification {
                certificateStatusMessage = LocalizedText.string(
                    "cert.sync.sessionExpired"
                )
                return .sessionExpired
            }
            return .notSignedIn
        case .skipAlreadyHasUsableCertificate:
            await refreshCertificateStatus()
            return .ready
        case .skipBackoff(let until):
            logger.info(
                "自动获取证书退避中（\(trigger.rawValue)），\(until) 后再试。",
                category: .signing
            )
            return .backingOff(until: until)
        case .skipInFlight, .sync:
            if decision == .sync {
                certificateStatusMessage = LocalizedText.string(
                    "cert.sync.inProgress"
                )
                logger.info(
                    "已登录但无可用活动证书，自动获取证书（\(trigger.rawValue)）。",
                    category: .signing
                )
            }
            let result = await runSyncCoalesced()
            await refreshCertificateStatus()
            switch result {
            case .success(let outcome):
                certificateStatusMessage = Self.statusMessage(for: outcome)
                return .ready
            case .failure(let error):
                logger.error(
                    error,
                    context: "自动获取证书失败（\(trigger.rawValue)）",
                    category: .signing
                )
                let composed = LocalizedText.string(
                    "cert.sync.failed", error.localizedDescription
                )
                let message = composed == "cert.sync.failed"
                    ? "Automatic certificate sync failed: \(error.localizedDescription)"
                    : composed
                certificateStatusMessage = message
                errorMessage = message
                return .failed(message: message)
            }
        }
    }

    /// 登录 / 切团队后的自动同步：失败只报错不推翻登录，
    /// 文案说明可点重新加载重试；成功只更新计数，不弹窗。
    private func syncCertificateAfterSignIn() async {
        guard certificateService != nil else {
            await refreshCertificateStatus()
            return
        }
        switch await runSyncCoalesced() {
        case .success:
            break
        case .failure(let error):
            logger.error(error, context: "登录后证书同步失败", category: .signing)
            let composed = LocalizedText.string(
                "cert.sync.failedAfterSignIn",
                error.localizedDescription
            )
            errorMessage = composed == "cert.sync.failedAfterSignIn"
                ? "Signed in, but certificate sync failed: \(error.localizedDescription) Use Reload Certificate on the account page to try again."
                : composed
        }
        await refreshCertificateStatus()
    }

    /// 同步防重入合并：已有同步在跑时等同一份结果，
    /// 不重复向门户申请。成功清失败记录，失败记时刻
    /// 供自动触发退避（手动重新加载不受退避约束，
    /// 但其失败同样更新退避起点）。
    private func runSyncCoalesced() async
        -> Result<CertificateSyncOutcome, Error>
    {
        if let syncTask {
            let result = await syncTask.task.value
            if self.syncTask?.id == syncTask.id {
                self.syncTask = nil
                isSyncingCertificate = false
            }
            return result
        }
        guard let certificateService else {
            return .failure(AppError.signing(
                reason: LocalizedText.string("cert.error.sessionRequired")
            ))
        }
        isSyncingCertificate = true
        let teamIdentifier = snapshot.teamIdentifier
        let task = Task<Result<CertificateSyncOutcome, Error>, Never> {
            do {
                return .success(try await certificateService
                    .syncCertificateFromPortal(
                        expectedTeamIdentifier: teamIdentifier
                    ))
            } catch {
                return .failure(error)
            }
        }
        let id = UUID()
        syncTask = (id: id, task: task)
        let result = await task.value
        if syncTask?.id == id {
            syncTask = nil
            isSyncingCertificate = false
        }
        switch result {
        case .success:
            lastSyncFailure = nil
        case .failure:
            lastSyncFailure = (teamIdentifier, nowProvider())
        }
        return result
    }

    /// 同步结果的用户文案（沿用已有证时不谎称新获取）。
    static func statusMessage(for outcome: CertificateSyncOutcome) -> String {
        switch outcome {
        case .created:
            return LocalizedText.string("cert.generate.done")
        case .alreadyActive, .activatedExisting:
            let composed = LocalizedText.string("cert.sync.alreadyAvailable")
            return composed == "cert.sync.alreadyAvailable"
                ? "A usable certificate is already on this device and is now active."
                : composed
        }
    }
}

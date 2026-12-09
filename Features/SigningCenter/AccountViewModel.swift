// AccountViewModel.swift — LiveStore Phase 7 Wave 1b
//
// 账户页 ViewModel：UI 层只依赖本类型（模块依赖方向：UI 不直接引用
// Features Store 协议，与 LoopbackConfigViewModel 同款分层）。
// 持有 SigningCenterStore 与双重验证桥，把快照与错误发布给账户页
// 与登录 sheet；动作失败以 errorMessage 明确呈现，不静默吞掉。

import Combine
import Foundation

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

    public init(
        store: any SigningCenterStore,
        certificateService: (any CertificateService)? = nil,
        logger: UnifiedLogger = .shared
    ) {
        self.store = store
        self.certificateService = certificateService
        self.logger = logger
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
    /// 未登录 / 达上限时后端如实报错，进 errorMessage。
    public func reloadCertificate() async {
        guard let certificateService else {
            errorMessage = LocalizedText.string("cert.error.sessionRequired")
            return
        }
        guard !isSyncingCertificate else { return }
        isSyncingCertificate = true
        certificateStatusMessage = nil
        defer { isSyncingCertificate = false }
        do {
            let outcome = try await certificateService
                .syncCertificateFromPortal(
                    expectedTeamIdentifier: snapshot.teamIdentifier
                )
            certificateStatusMessage = Self.statusMessage(for: outcome)
        } catch {
            logger.error(error, context: "重新加载证书失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        await refreshCertificateStatus()
    }

    /// 登录 / 切团队后的自动同步：失败只报错不推翻登录，
    /// 文案说明可点重新加载重试；成功只更新计数，不弹窗。
    private func syncCertificateAfterSignIn() async {
        guard let certificateService else {
            await refreshCertificateStatus()
            return
        }
        isSyncingCertificate = true
        defer { isSyncingCertificate = false }
        do {
            _ = try await certificateService.syncCertificateFromPortal(
                expectedTeamIdentifier: snapshot.teamIdentifier
            )
        } catch {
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

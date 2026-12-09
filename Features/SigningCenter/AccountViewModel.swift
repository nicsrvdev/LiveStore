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

    /// 双重验证桥：登录 sheet 观察其 pendingRequest 渲染验证码输入。
    public let twoFactorBridge = TwoFactorBridge()

    private let store: any SigningCenterStore
    private let logger: UnifiedLogger

    public init(store: any SigningCenterStore, logger: UnifiedLogger = .shared) {
        self.store = store
        self.logger = logger
        self.snapshot = store.snapshot
    }

    /// 进页 / 动作后刷新快照。
    public func refresh() async {
        do {
            try await store.refreshAccountStatus()
        } catch {
            logger.error(error, context: "账户状态刷新失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        snapshot = store.snapshot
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
    }

    public func switchTeam(teamIdentifier: String) async {
        do {
            try await store.switchTeam(teamIdentifier: teamIdentifier)
        } catch {
            logger.error(error, context: "切换团队失败", category: .signing)
            errorMessage = error.localizedDescription
        }
        snapshot = store.snapshot
    }
}

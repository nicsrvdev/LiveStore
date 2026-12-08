// TwoFactorBridge.swift — LiveStore Phase 7 Wave 1b
//
// 双重验证 UI 桥：登录流程（后台任务）经 verificationHandler 挂起等待，
// SwiftUI sheet 观察 `pendingRequest` 渲染验证码输入，用户决定经
// `respond(_:)` 恢复 continuation。
//
// 取消语义（不得挂死）：
// - UI 点取消 / sheet 被划掉 → `cancelPending()` 以 `.cancel` 恢复，
//   登录流程收到后以明确错误结束（SideSign 抛 userCancelled）。
// - 登录任务本身被取消 → continuation 以 `.cancel` 恢复。
// - 新请求到达时旧请求未决（正常流程不会发生）→ 旧的以 `.cancel` 恢复。

import Combine
import Foundation

@MainActor
public final class TwoFactorBridge: ObservableObject {

    /// 当前待用户响应的双重验证请求；nil 表示无待决请求。
    @Published public private(set) var pendingRequest: AccountVerificationRequest?

    private var continuation: CheckedContinuation<AccountVerificationResponse, Never>?

    public init() {}

    /// 供 `signIn(appleID:password:verificationHandler:)` 的 handler：
    /// 发布请求并挂起，直到 UI 响应或取消。
    public func handle(_ request: AccountVerificationRequest) async -> AccountVerificationResponse {
        // 旧请求未决时先以取消恢复，避免 continuation 泄漏挂死。
        resume(with: .cancel)
        pendingRequest = request
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // 任务在 continuation 落位前已被取消时直接以取消恢复，
                // 不把 continuation 存下等一个永远不会来的 UI 响应。
                if Task.isCancelled {
                    self.pendingRequest = nil
                    continuation.resume(returning: .cancel)
                } else {
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.resume(with: .cancel)
            }
        }
    }

    /// UI 给出决定（验证码 / 换投递方式 / 取消）。
    public func respond(_ response: AccountVerificationResponse) {
        resume(with: response)
    }

    /// UI 取消（点取消或 sheet 被划掉）：以 `.cancel` 恢复登录流程。
    public func cancelPending() {
        resume(with: .cancel)
    }

    private func resume(with response: AccountVerificationResponse) {
        guard let continuation else { return }
        self.continuation = nil
        pendingRequest = nil
        continuation.resume(returning: response)
    }
}

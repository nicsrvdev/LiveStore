// DeviceOwnerAuthenticator.swift — LiveStore P8-018
//
// 设备主人验证（面容 / 指纹 + 设备密码回退），语义与原版
// LiveContainer `LCUtils.authenticateUser` 一致：
// - 策略 `.deviceOwnerAuthentication`：生物识别优先，失败 /
//   不可用时系统自动回退设备密码；
// - 设备未设密码（`passcodeNotSet`）视为验证通过——没有
//   密码可验，拦截只会把主人锁在外面；
// - 用户取消 / 系统取消单独成类，调用方给可见反馈、
//   不显示受保护内容（原版静默返回，P8-018 要求不静默）。
//
// 协议可注入，测试用假认证器覆盖成功 / 失败 / 取消。

import Foundation
import LocalAuthentication

/// 设备主人验证结果。
public enum DeviceOwnerAuthResult: Equatable, Sendable {
    /// 验证通过（含设备未设密码）。
    case authenticated
    /// 用户或系统取消，未验证。
    case cancelled
    /// 验证失败或不可用，附系统错误说明（可空）。
    case failed(String?)
}

/// 设备主人认证器（可注入）。
public protocol DeviceOwnerAuthenticating: Sendable {
    /// 发起一次验证；`reason` 显示在系统验证弹窗中。
    func authenticate(reason: String) async -> DeviceOwnerAuthResult
}

/// 真实现：`LAContext` + `.deviceOwnerAuthentication`。
public struct LiveDeviceOwnerAuthenticator: DeviceOwnerAuthenticating {
    public init() {}

    public func authenticate(reason: String) async -> DeviceOwnerAuthResult {
        // 与权限中心共用同一触发记录：隐藏 / 锁定应用验证
        // 触发过系统 Face ID 授权后，权限状态不再报「未请求」。
        // 本路径含密码回退，成功不证明 Face ID 已授权，
        // 故只记触发不记成功（成功证据只来自权限中心的
        // 纯生物识别验证）。
        PermissionRecordStore.shared.recordFaceIDAttempt(succeeded: false)
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthentication, error: &policyError
        ) else {
            if let laError = policyError as? LAError,
               laError.code == .passcodeNotSet {
                return .authenticated
            }
            return .failed(policyError?.localizedDescription)
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: reason
            ) { success, evaluationError in
                if success {
                    continuation.resume(returning: .authenticated)
                    return
                }
                if let laError = evaluationError as? LAError,
                   laError.code == .userCancel
                    || laError.code == .appCancel
                    || laError.code == .systemCancel {
                    continuation.resume(returning: .cancelled)
                    return
                }
                continuation.resume(
                    returning: .failed(evaluationError?.localizedDescription)
                )
            }
        }
    }
}

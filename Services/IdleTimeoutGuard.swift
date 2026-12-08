// IdleTimeoutGuard.swift — LiveStore Phase 7 Wave 4a
//
// 「禁用空闲超时」真开关的生效点：刷新 / 安装管线运行期间置
// `UIApplication.isIdleTimerDisabled = true` 阻止自动休眠，
// 管线结束恢复。开关关时完全不碰 idle timer（系统默认行为）。
// 引用计数：并发管线（刷新批次 + 安装）叠加时，最后一个结束
// 才恢复，不提前放开。

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 空闲超时守卫（进程单例，引用计数）。
@MainActor
public final class IdleTimeoutGuard {

    public static let shared = IdleTimeoutGuard()

    private var activeCount = 0
    /// 进入前 idle timer 的原值（恢复时写回，不假设原为 false）。
    private var previousValue = false

    public init() {}

    /// 管线开始：开关开时禁用空闲超时并计数；关时无操作。
    /// - Returns: 本次是否真的禁用了（结束时凭此配对恢复）。
    @discardableResult
    public func begin(configuration: Configuration) -> Bool {
        guard configuration.disableIdleTimeoutDuringRefresh else { return false }
        if activeCount == 0 {
            #if canImport(UIKit)
            previousValue = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        activeCount += 1
        return true
    }

    /// 管线结束：与 `begin` 返回 true 配对调用；计数归零恢复原值。
    public func end(began: Bool) {
        guard began, activeCount > 0 else { return }
        activeCount -= 1
        if activeCount == 0 {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = previousValue
            #endif
        }
    }

    /// 当前是否处于禁用空闲超时状态（测试 / 诊断读）。
    public var isActive: Bool { activeCount > 0 }
}

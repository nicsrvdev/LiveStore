// DiagnosticsUnlock.swift — LiveStore Phase 7 Wave 4a
//
// 诊断分类解锁手势状态机：设置页三指上滑三次切换诊断行
// 显示 / 隐藏，解锁态持久化在 Configuration.diagnosticsUnlocked。
// 纯状态机（时间注入），手势识别在 UI 层，判定在这里可单测。

import Foundation

/// 三指上滑计数状态机：连续三次（间隔 ≤2 秒）触发一次切换，
/// 超时重新计数；触发后计数清零（再三次切回去）。
public struct DiagnosticsUnlockMachine: Sendable, Equatable {
    /// 触发所需连续上滑次数。
    public static let requiredSwipes = 3
    /// 相邻两次上滑的最大间隔（秒）。
    public static let maxInterval: TimeInterval = 2

    public private(set) var count = 0
    private var lastSwipeAt: Date?

    public init() {}

    /// 记录一次三指上滑；返回 true 表示本次触发切换。
    public mutating func registerSwipe(at now: Date = Date()) -> Bool {
        if let lastSwipeAt, now.timeIntervalSince(lastSwipeAt) > Self.maxInterval {
            count = 0
        }
        lastSwipeAt = now
        count += 1
        guard count >= Self.requiredSwipes else { return false }
        count = 0
        lastSwipeAt = nil
        return true
    }

    /// 重置计数（离开设置页时调用，避免跨页累计）。
    public mutating func reset() {
        count = 0
        lastSwipeAt = nil
    }
}

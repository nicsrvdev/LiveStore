// SourceUpdateCheck.swift — 软件源更新自动检查与更新徽标纯逻辑
// （srv 2026-12-10 软件源更新改版）。
//
// 节流口径：启动自动查一次（每进程一次，由 ViewModel 守卫）；
// 后台回前台时按持久化的上次检查时间节流，距上次检查
// ≥12 小时才再查。检查尝试（成败都算）即写入上次检查时间，
// 失败只记日志不打扰，下次启动 / 满 12 小时回前台 / 手动
// 刷新全部源时再试。
//
// 进度口径：更新中徽标的进度只用现有真实下载进度
// （AppState.downloadProgressByTask）。该字典按下载任务
// 索引、不带 Bundle ID，无法把某个任务的进度归属到具体
// 应用：仅当全应用只有一个下载任务时，其进度必然属于
// 正在更新的这个应用（与首页下载细线取同一数据源）；
// 零个任务（下载未开始 / 已下完进入签名安装阶段）或
// 多个任务（归属不明）一律不定进度，绝不造假百分比。

import Foundation

/// 自动更新检查触发时机。
public enum SourceUpdateCheckTrigger: Sendable, Equatable {
    /// 应用启动（每进程只自动查一次）。
    case launch
    /// 从后台回到前台。
    case foreground
}

/// 自动更新检查节流判定（纯逻辑，单测钉死）。
public enum SourceUpdateCheckPolicy {

    /// 回前台再查的最小间隔（12 小时）。
    public static let foregroundInterval: TimeInterval = 12 * 60 * 60

    /// 是否应执行一次自动检查。
    /// - Parameters:
    ///   - trigger: 触发时机；启动恒查（一次守卫在调用方），
    ///     回前台按上次检查时间节流。
    ///   - lastCheckAt: 持久化的上次检查尝试时间；nil（从未
    ///     检查）回前台也查。
    ///   - now: 当前时间（注入便于单测）。
    /// 上次检查时间在未来（系统时钟回拨）视为到期，避免
    /// 节流被未来时间戳长期锁死。
    public static func shouldCheck(
        trigger: SourceUpdateCheckTrigger,
        lastCheckAt: Date?,
        now: Date
    ) -> Bool {
        switch trigger {
        case .launch:
            return true
        case .foreground:
            guard let lastCheckAt else { return true }
            if lastCheckAt > now { return true }
            return now.timeIntervalSince(lastCheckAt) >= foregroundInterval
        }
    }
}

/// 首页客人图标下方更新徽标状态（图标下方中间，箭头 /
/// 同高度进度条二选一；无更新时调用方不传状态、不渲染）。
public enum SourceUpdateBadgeState: Equatable, Sendable {
    /// 有可用更新：显示更新箭头，点按直接更新。
    case available
    /// 更新进行中：箭头位置改显进度条。progress 为真实
    /// 下载进度（0...1）；nil 为不定进度（下载阶段之外
    /// 或进度归属不明，不造假）。
    case updating(progress: Double?)
}

/// 更新徽标状态组装（纯逻辑，单测钉死）。
public enum SourceUpdateBadge {

    /// 由「该应用是否正在更新」与现有下载进度字典组装徽标。
    /// - Parameters:
    ///   - isUpdating: 该应用的更新是否进行中（源层安装
    ///     管线占用中）。
    ///   - downloadProgressByTask: 现有下载进度（按任务
    ///     索引）；仅单任务时归属明确，取其进度并夹到
    ///     0...1，非有限值按不定进度处理。
    public static func state(
        isUpdating: Bool,
        downloadProgressByTask: [UUID: Double]
    ) -> SourceUpdateBadgeState {
        guard isUpdating else { return .available }
        guard downloadProgressByTask.count == 1,
              let progress = downloadProgressByTask.values.first,
              progress.isFinite
        else { return .updating(progress: nil) }
        return .updating(progress: min(max(progress, 0), 1))
    }
}

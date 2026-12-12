import Foundation
import Combine

/// 健康 verdict：与 base `HealthCheckViewModel.evaluateOverallHealth()` 的四核
/// （网络、VPN 隧道、设备可达、配对文件）结论对应。Phase 2 由 `Features/Health`
/// 的真实探针写入；本文件只定义状态，不做探测。
public enum HealthVerdict: String, Sendable {
    /// 尚未完成一次完整评估。
    case unknown
    /// 四核全部通过。
    case healthy
    /// 部分通过（可降级使用）。
    case degraded
    /// 核心项失败。
    case unhealthy
}

/// 自动续签蜂窝提醒状态（srv 2026-12-10 简化）：有应用
/// 剩余 < 设定天数、当前为蜂窝时，首页「ID签」药丸变黄色
/// 抖动提醒，不自动转跳。`promptDismissed` 为本轮已取消过
/// 确认弹窗：药丸保留黄色，但点按不再弹窗（直达 ID 签页），
/// 网络切回 Wi-Fi 后按规则自动执行或恢复正常。状态只由
/// `AutoRenewService` 状态机写入，本类型只承载呈现结论。
public enum AutoRenewReminderState: Equatable, Sendable {
    /// 无提醒：药丸按健康结论着色，点按进 ID 签页。
    case none
    /// 蜂窝待确认：药丸黄色抖动；未取消时点按先弹确认。
    case cellularPending(promptDismissed: Bool)

    /// 是否处于黄色提醒（取消后仍提醒，只是不再弹窗）。
    public var isPending: Bool {
        if case .cellularPending = self { return true }
        return false
    }

    /// 点按药丸是否应先弹蜂窝转跳确认（优先于进 ID 签页）。
    public var shouldPromptOnTap: Bool {
        self == .cellularPending(promptDismissed: false)
    }
}

/// 刷新状态：首页刷新卡与快捷指令共享的同一份状态。
public enum RefreshState: String, Sendable {
    case idle
    case running
    case waiting
    case completed
    case failed
}

/// 单个下载任务的字节进度（按字节加权算总进度用）。
public struct DownloadTaskProgress: Equatable, Sendable {
    /// 已写字节。
    public var writtenBytes: Int64
    /// 总字节；服务端未给总长时为 nil，该任务不计入总进度。
    public var totalBytes: Int64?

    public init(writtenBytes: Int64, totalBytes: Int64?) {
        self.writtenBytes = writtenBytes
        self.totalBytes = totalBytes
    }

    /// 该任务自身的进度（0...1）；总长未知或非正时为 nil。
    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(writtenBytes) / Double(totalBytes)))
    }
}

/// 全局 UI 状态：`@MainActor` 隔离的 `ObservableObject`。
///
/// 只放状态字段与发布，不放任何业务调用——探测、刷新、下载、签名等行为
/// 全部由各 Features / Services 模块执行，完成后把结果写进这里。
/// 业务模块不得直接持有 `AppState` 以外的 UI 状态副本。
@MainActor
public final class AppState: ObservableObject {

    /// 健康 verdict，初始 `.unknown`（未评估），不得默认为绿灯。
    @Published public var healthVerdict: HealthVerdict = .unknown

    /// 健康检查是否进行中（自动/手动同源，由刷新中心写入）。
    /// 药丸据此显示检查中指示；重检期间保留旧结论不闪烁，
    /// 首次检查（结论仍 .unknown）显示「检查中」而非「待检查」。
    @Published public var isHealthChecking = false

    /// 配对文件是否已加载（健康检查 pairing 项写入；
    /// 已加载含握手失败 / 对端不可达）。自动开启回环
    /// 判定输入，初始 false（未检查不假定已配对）。
    @Published public var pairingFileLoaded = false

    /// 网络是否可达（健康检查 net 项写入）。自动开启
    /// 回环判定输入，初始 false。
    @Published public var networkReachable = false

    /// 网络环境种类（健康检查同一次探测写入；未检查 /
    /// 探测不可知为 .unknown）。自动开启回环判定用它
    /// 区分 Wi-Fi 放宽与蜂窝不放宽。
    @Published public var networkKind: NetworkEnvironmentKind = .unknown

    /// 自动续签蜂窝提醒（黄色抖动药丸）；由自动续签状态机
    /// 在打开/回前台/网络变化复查后写入，首页药丸只读呈现。
    @Published public var autoRenewReminder: AutoRenewReminderState = .none

    /// 当前签名证书的到期日；未导入证书时为 nil。
    @Published public var certificateExpiryDate: Date?

    /// 当前签名证书的 Team ID；未导入证书时为 nil。
    @Published public var certificateTeamID: String?

    /// 各下载任务的字节进度，按任务 id 索引。
    @Published public var downloadProgressByTask: [UUID: DownloadTaskProgress] = [:]

    /// 当前刷新状态。
    @Published public var refreshState: RefreshState = .idle

    /// 最近一次刷新完成（成功或失败）的时间。
    @Published public var lastRefreshDate: Date?

    /// 最近一次刷新失败的错误码（与 `AppError.code` 同一套取值）；成功时为 nil。
    @Published public var lastRefreshErrorCode: String?

    /// 启动时 `selected` 入口分支失败时记录的可见错误（启动记录过期或
    /// Guest 启动失败）；成功时为 nil。Phase 7 由界面以提示方式呈现。
    @Published public var lastLaunchError: String?

    public init() {}
}

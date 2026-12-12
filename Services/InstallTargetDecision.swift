// InstallTargetDecision.swift→ P8-050 固定分流
//
// 2026-12-12 P8-050：询问安装位置已去除，固定分流取代 D-11 弹选择：
// - 首页 + 安装（文件 / 链接）→ 容器（.guest），恒直达；
// - 侧载页 + 导入 → 侧载（.sideloaded），恒直达；
// - 源内首次安装 → 侧载（.sideloaded），恒直达（带侧载门控）；
// - 源内更新 → 原安装目标覆盖；
// - 深链 / 快捷指令「安装 IPA」→ 容器（.guest），恒直达（后台无 UI 可弹选择）。
//
// 侧载门控（`SideloadGate`）：健康红（.unhealthy）或免费/未知帐户
// 活动侧载 ≥ 3 时锁住侧载入口（按钮变灰 + 门控说明）；付费帐户
// 不限（P8-046）。计数未知（数据库不可用）时放行，只剩健康
// 检查兜底，与旧导入行为一致。
//
// 帐户类型来自登录会话的选中团队（门户 Team.type），经
// Configuration.accountTeamIsFree（nil = 未知）传入；
// 判定层不读团队名、Team ID、描述文件或证书来推断类型。

import Foundation

/// 免费帐户侧载上限（P8-046）：活动侧载应用达到此数后不再允许
/// 新装侧载；付费帐户不受此限。
public enum SideloadLimit {
    public static let maxActiveSideloadedApps = 3
}

/// 侧载门控原因（P8-050）。
public enum SideloadGateReason: Sendable, Equatable {
    /// 健康结论红（核心项失败）。
    case healthRed
    /// 免费/未知帐户活动侧载已满 3 个。
    case limitReached
}

/// 侧载入口门控结果（P8-050）：侧载页导入与源内首次安装共用。
public struct SideloadGate: Sendable, Equatable {
    public var allowed: Bool
    public var reason: SideloadGateReason?

    public init(allowed: Bool, reason: SideloadGateReason? = nil) {
        self.allowed = allowed
        self.reason = reason
    }
}

/// 侧载门控解析器：读活动侧载计数 + 当前选中团队是否免费，
///
/// 结合传入的健康结论产出侧载门控。UI 入口（侧载页导入、源内
/// 首次安装）共用；Wave 4 源内安装与我的应用导入不再另写判断。
/// 帐户类型经 `configuration.accountTeamIsFree` 读取
/// （nil = 未知，保守按免费处理；付费无 3 上限）。
public struct InstallTargetResolver: Sendable {

    private let configuration: Configuration
    private let database: DatabaseStack?

    public init(configuration: Configuration, database: DatabaseStack?) {
        self.configuration = configuration
        self.database = database
    }

    /// 侧载门控（P8-050）：健康红锁住；免费/未知帐户活动侧载
    /// ≥ 3 锁住；付费帐户不限。计数未知（数据库不可用）时放行，
    /// 只剩健康检查兜底，与旧导入行为一致。
    ///
    /// - Parameter autoLoopbackRelaxed: 自动开启回环放宽
    ///   （开关开 + 不绿 + 配对已加载 + 网络可达 + Wi-Fi，
    ///   由 `AutoLoopbackDecision.importSourceRelaxed` 判定）：
    ///   为 true 时跳过健康红锁（转跳开启回环后可继续），
    ///   3 上限锁保留不变。默认 false，旧调用判定不变。
    public func sideloadGate(
        healthVerdict: HealthVerdict,
        autoLoopbackRelaxed: Bool = false
    ) async -> SideloadGate {
        if healthVerdict == .unhealthy && !autoLoopbackRelaxed {
            return SideloadGate(allowed: false, reason: .healthRed)
        }
        if configuration.accountTeamIsFree != false {
            if let database,
               let count = try? await database.activeSideloadedApps().count,
               count >= SideloadLimit.maxActiveSideloadedApps {
                return SideloadGate(allowed: false, reason: .limitReached)
            }
        }
        return SideloadGate(allowed: true)
    }
}

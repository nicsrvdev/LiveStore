// DashboardStore.swift — LiveStore Phase 1 接口层
//
// 首页（Dashboard）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §10 Shell · 单页壳（无底栏：首页 + 顶部设置，健康 pill 居中置顶）
// - FEATURE_INVENTORY §2 Refresh · 证书有效期跟踪 / 到期警告通知 / 首页到期横幅
// - FEATURE_INVENTORY §2 Refresh · [FORK] 四核健康 verdict（net / vpn / ping / pairing 为核心，ipsec 仅在适用时计入，DDI/JIT 不计入）
// - FEATURE_INVENTORY §5 Runtime · 下载（URL 下载、断点续传、暂停/恢复、后台会话）
// - FEATURE_INVENTORY §5 Runtime · [FORK] 下载圆圈（固定 44pt 可拖动圆形进度，可吸附边缘、展开为胶囊，位置持久化）
// - FEATURE_INVENTORY §5 Runtime · [FORK] 三阶段风扇快速切换（A 按距离渐显+轻震动、B 上下选择松手打开、C 越过弧边重震动回 LC）

import Combine
import Foundation

/// 首页状态快照（只读）。
public struct DashboardSnapshot: Sendable, Equatable {
    /// 健康结论（横幅颜色）。
    public var healthVerdict: HealthBannerVerdict
    /// 证书最近过期日期（nil 表示无证书或无到期风险）。
    public var nextCertificateExpiry: Date?
    /// 首页应用列表（Guest 应用）。
    public var guestApps: [GuestApp]
    /// 当前下载进度（0.0–1.0；无下载时为 nil）。
    public var downloadProgress: Double?

    /// 创建一个首页状态快照。
    public init(
        healthVerdict: HealthBannerVerdict = .grey,
        nextCertificateExpiry: Date? = nil,
        guestApps: [GuestApp] = [],
        downloadProgress: Double? = nil
    ) {
        self.healthVerdict = healthVerdict
        self.nextCertificateExpiry = nextCertificateExpiry
        self.guestApps = guestApps
        self.downloadProgress = downloadProgress
    }
}

/// 首页 Store 协议。
@MainActor
public protocol DashboardStore: AnyObject, ObservableObject {
    /// 当前首页状态快照（只读）。
    var snapshot: DashboardSnapshot { get }

    /// 刷新健康状态（重新执行健康检查）。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshHealth() async throws

    /// 刷新证书到期横幅（重新查询最近过期日期）。
    ///
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func refreshCertificateBanner() async throws

    /// 刷新首页应用列表。
    ///
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func refreshGuestApps() async throws
}

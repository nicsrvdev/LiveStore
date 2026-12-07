// AppLibraryStore.swift — LiveStore Phase 1 接口层
//
// 我的应用（AppLibrary）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §4 Container · 已安装应用列表（活动 / 非活动 / 可更新分组，Core Data）
// - FEATURE_INVENTORY §4 Container · 应用停用 / 重新激活
// - FEATURE_INVENTORY §4 Container · 应用删除（含已停用应用删除）
// - FEATURE_INVENTORY §4 Container · 应用备份 / 恢复（备份数据随重装恢复）
// - FEATURE_INVENTORY §4 Container · 应用重装 / 重新签名（reinstall / resign 入口）
// - FEATURE_INVENTORY §4 Container · 应用缓存清理
// - FEATURE_INVENTORY §2 Refresh · [FORK] My Apps 顶部刷新历史头（上次刷新 · 方式 · 时间，可点开历史）
// - FEATURE_INVENTORY §2 Refresh · [FORK] 单步进卡片（每任务一张嵌入式进度卡，下载 4 步 / 刷新 4 步 / 跳转 6 步）

import Combine
import Foundation

/// 已安装应用行（只读展示模型）。
public struct InstalledAppRow: Sendable, Equatable, Identifiable {
    /// 应用标识（Bundle ID）。
    public var id: String
    /// 显示名称。
    public var displayName: String?
    /// 是否为活动应用。
    public var isActive: Bool
    /// 证书剩余天数（nil 表示未知）。
    public var daysRemaining: Int?
    /// 是否有可用更新。
    public var hasUpdate: Bool

    /// 创建一个已安装应用行。
    public init(id: String, displayName: String? = nil, isActive: Bool = true, daysRemaining: Int? = nil, hasUpdate: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.isActive = isActive
        self.daysRemaining = daysRemaining
        self.hasUpdate = hasUpdate
    }
}

/// 我的应用状态快照（只读）。
public struct AppLibrarySnapshot: Sendable, Equatable {
    /// 活动应用列表。
    public var activeApps: [InstalledAppRow]
    /// 非活动应用列表。
    public var inactiveApps: [InstalledAppRow]
    /// 上次刷新时间（nil 表示无刷新记录）。
    public var lastRefreshAt: Date?
    /// 上次刷新方式（nil 表示无刷新记录）。
    public var lastRefreshMethod: RefreshMethod?

    /// 创建一个我的应用状态快照。
    public init(
        activeApps: [InstalledAppRow] = [],
        inactiveApps: [InstalledAppRow] = [],
        lastRefreshAt: Date? = nil,
        lastRefreshMethod: RefreshMethod? = nil
    ) {
        self.activeApps = activeApps
        self.inactiveApps = inactiveApps
        self.lastRefreshAt = lastRefreshAt
        self.lastRefreshMethod = lastRefreshMethod
    }
}

/// 我的应用 Store 协议。
@MainActor
public protocol AppLibraryStore: AnyObject, ObservableObject {
    /// 当前我的应用状态快照（只读）。
    var snapshot: AppLibrarySnapshot { get }

    /// 刷新应用列表。
    ///
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func refreshApps() async throws

    /// 停用一个应用。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 停用失败时抛出 Core 的 `AppError`。
    func deactivateApp(bundleID: String) async throws

    /// 重新激活一个应用。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 激活失败时抛出 Core 的 `AppError`。
    func activateApp(bundleID: String) async throws

    /// 删除一个应用。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteApp(bundleID: String) async throws

    /// 重装一个应用。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 重装失败时抛出 Core 的 `AppError`。
    func reinstallApp(bundleID: String) async throws

    /// 重新签名一个应用。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 重签失败时抛出 Core 的 `AppError`。
    func resignApp(bundleID: String) async throws
}

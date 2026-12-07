// SourceManagerStore.swift — LiveStore Phase 1 接口层
//
// 源管理（SourceManager）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §6 SourceManager · 源列表 / 添加源 / 删除源
// - FEATURE_INVENTORY §6 SourceManager · 源详情 / 源内应用浏览
// - FEATURE_INVENTORY §6 SourceManager · 源抓取 / 刷新全部源 / 已知源更新
// - FEATURE_INVENTORY §6 SourceManager · 应用详情页（介绍、截图、权限、版本）
// - FEATURE_INVENTORY §6 SourceManager · 应用更新检测 / 更新页（自动检查更新）
// - FEATURE_INVENTORY §6 SourceManager · 新闻流（源新闻）
// - FEATURE_INVENTORY §6 SourceManager · 应用权限审查页（安装前展示权限清单）
// - FEATURE_INVENTORY §6 SourceManager · 应用截图浏览 / 预览
// - FEATURE_INVENTORY §6 SourceManager · 源图标 / 源安装提示 Toast

import Combine
import Foundation

/// 源行（只读展示模型）。
public struct SourceRow: Sendable, Equatable, Identifiable {
    /// 源标识（URL）。
    public var id: String
    /// 源名称。
    public var name: String
    /// 该源内应用数量。
    public var appCount: Int

    /// 创建一个源行。
    public init(id: String, name: String, appCount: Int = 0) {
        self.id = id
        self.name = name
        self.appCount = appCount
    }
}

/// 源管理状态快照（只读）。
public struct SourceManagerSnapshot: Sendable, Equatable {
    /// 源列表。
    public var sources: [SourceRow]
    /// 有可用更新的应用 Bundle ID 列表。
    public var appsWithUpdates: [String]

    /// 创建一个源管理状态快照。
    public init(sources: [SourceRow] = [], appsWithUpdates: [String] = []) {
        self.sources = sources
        self.appsWithUpdates = appsWithUpdates
    }
}

/// 源管理 Store 协议。
@MainActor
public protocol SourceManagerStore: AnyObject, ObservableObject {
    /// 当前源管理状态快照（只读）。
    var snapshot: SourceManagerSnapshot { get }

    /// 刷新全部源。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshSources() async throws

    /// 添加一个源。
    ///
    /// - Parameter sourceURL: 源的 URL。
    /// - Throws: 添加失败时抛出 Core 的 `AppError`。
    func addSource(url sourceURL: URL) async throws

    /// 删除一个源。
    ///
    /// - Parameter sourceID: 源的标识（URL）。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func removeSource(sourceID: String) async throws

    /// 检查应用更新。
    ///
    /// - Throws: 检查失败时抛出 Core 的 `AppError`。
    func checkForUpdates() async throws
}

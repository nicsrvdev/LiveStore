// ContainerManagerStore.swift — LiveStore Phase 1 接口层
//
// 容器管理（ContainerManager）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §4 Container · Guest 列表（网格 / 列表、搜索、自定义排序）
// - FEATURE_INVENTORY §4 Container · Guest 导入 IPA（文件选择 / URL 安装 / 解压 / 替换选项）
// - FEATURE_INVENTORY §4 Container · Guest 模型（运行状态、签名状态、隐藏/锁定、语言）
// - FEATURE_INVENTORY §4 Container · 多容器（容器创建 / 选择 / 切换，数据隔离）
// - FEATURE_INVENTORY §4 Container · Guest 设置页（每应用偏好：容器、签名、JIT 等）
// - FEATURE_INVENTORY §4 Container · Guest 更新 / 重签（网格内重签）
// - FEATURE_INVENTORY §4 Container · Guest 删除 / 卸载（可选择是否删除数据）
// - FEATURE_INVENTORY §4 Container · 隐藏应用（隐藏 / 严格隐藏模式）
// - FEATURE_INVENTORY §4 Container · 锁定应用
// - FEATURE_INVENTORY §4 Container · 分享 IPA / 保存图标 / 复制启动 URL / 打开数据文件夹
// - FEATURE_INVENTORY §4 Container · 创建 App Clip
// - FEATURE_INVENTORY §4 Container · 多 LC 实例管理
// - FEATURE_INVENTORY §4 Container · 数据管理 / 存储管理（容器占用、清理）

import Combine
import Foundation

/// 容器管理状态快照（只读）。
public struct ContainerManagerSnapshot: Sendable, Equatable {
    /// Guest 应用列表。
    public var guestApps: [GuestApp]
    /// 容器列表。
    public var containers: [ContainerInfo]

    /// 创建一个容器管理状态快照。
    public init(guestApps: [GuestApp] = [], containers: [ContainerInfo] = []) {
        self.guestApps = guestApps
        self.containers = containers
    }
}

/// 容器管理 Store 协议。
@MainActor
public protocol ContainerManagerStore: AnyObject, ObservableObject {
    /// 当前容器管理状态快照（只读）。
    var snapshot: ContainerManagerSnapshot { get }

    /// 刷新 Guest 列表与容器列表。
    ///
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func refreshContainers() async throws

    /// 导入一个 IPA 为 Guest 应用。
    ///
    /// - Parameter sourceURL: IPA 文件或下载 URL。
    /// - Throws: 导入失败时抛出 Core 的 `AppError`。
    func importGuestIPA(from sourceURL: URL) async throws

    /// 删除 / 卸载一个 Guest 应用。
    ///
    /// - Parameters:
    ///   - bundleID: 应用的 Bundle ID。
    ///   - deleteData: 是否同时删除容器数据。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func uninstallGuest(bundleID: String, deleteData: Bool) async throws

    /// 创建一个新容器。
    ///
    /// - Parameter name: 容器名称。
    /// - Throws: 创建失败时抛出 Core 的 `AppError`。
    func createContainer(name: String) async throws

    /// 删除一个容器。
    ///
    /// - Parameters:
    ///   - containerID: 待删除容器的标识。
    ///   - deleteData: 是否同时删除容器内数据。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteContainer(containerID: String, deleteData: Bool) async throws
}

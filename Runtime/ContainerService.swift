// ContainerService.swift — LiveStore Phase 1 接口层
//
// 容器服务接口。对应 FEATURE_INVENTORY §4 Container · 多容器 / 数据管理 /
// 存储管理，以及 §9 Data · App Group / Keychain 共享容器（容器侧）。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`，模型版本步骤由 Core 的
// `MigrationRunner` 承载（本文件不重定义；D-12：不做旧数据迁移）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 容器信息。
///
/// 一个数据隔离单元；每个 Guest 应用归属一个容器，容器之间数据隔离。
public struct ContainerInfo: Sendable, Equatable, Identifiable {
    /// 容器标识。
    public var id: String
    /// 容器名称。
    public var name: String
    /// 归属该容器的应用 Bundle ID 列表。
    public var appIdentifiers: [String]
    /// 是否为共享容器（多应用共用数据）。
    public var isShared: Bool

    /// 创建一个容器信息。
    public init(id: String, name: String, appIdentifiers: [String] = [], isShared: Bool = false) {
        self.id = id
        self.name = name
        self.appIdentifiers = appIdentifiers
        self.isShared = isShared
    }
}

/// 容器迁移钩子。
///
/// 模型版本迁移前后调用的钩子；钩子只做容器侧的准备与收尾，不直接搬运
/// 数据。D-12：不做旧数据迁移，本钩子保留给未来的模型版本迁移。
public protocol ContainerMigrationHook: AnyObject, Sendable {
    /// 迁移前准备（如停止运行中的 Guest、关闭打开的文件句柄）。
    ///
    /// - Parameter containerID: 待迁移容器的标识。
    /// - Throws: 准备失败时抛出 Core 的 `AppError`。
    func prepareMigration(containerID: String) async throws

    /// 迁移后收尾（如重建容器映射、校验数据完整性）。
    ///
    /// - Parameter containerID: 已迁移容器的标识。
    /// - Throws: 收尾失败时抛出 Core 的 `AppError`。
    func finishMigration(containerID: String) async throws
}

/// 容器服务协议。
public protocol ContainerService: AnyObject, Sendable {
    /// 创建一个新容器。
    ///
    /// - Parameter name: 容器名称。
    /// - Returns: 新容器的信息。
    /// - Throws: 创建失败时抛出 Core 的 `AppError`。
    func createContainer(name: String) async throws -> ContainerInfo

    /// 列出全部容器。
    ///
    /// - Returns: 容器信息列表。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func listContainers() async throws -> [ContainerInfo]

    /// 删除一个容器。
    ///
    /// - Parameters:
    ///   - containerID: 待删除容器的标识。
    ///   - deleteData: 是否同时删除容器内数据。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteContainer(containerID: String, deleteData: Bool) async throws

    /// 把一个应用切换到指定容器（数据隔离切换）。
    ///
    /// - Parameters:
    ///   - bundleID: 应用的 Bundle ID。
    ///   - containerID: 目标容器的标识。
    /// - Throws: 切换失败时抛出 Core 的 `AppError`。
    func moveApp(bundleID: String, toContainer containerID: String) async throws

    /// 查询一个容器的占用大小（字节）。
    ///
    /// - Parameter containerID: 容器的标识。
    /// - Returns: 占用字节数。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func containerStorageSize(containerID: String) async throws -> Int64

    /// 注册一个容器迁移钩子。
    ///
    /// - Parameter hook: 待注册的钩子。
    func registerMigrationHook(_ hook: any ContainerMigrationHook)
}

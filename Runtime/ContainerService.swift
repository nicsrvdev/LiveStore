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

    /// 列出指定应用的容器（LCContainers 顺序，首个为当前容器）。
    func containers(forApp bundleID: String) async throws -> [ContainerInfo]

    /// 指定应用的当前容器；无容器时为 nil。
    func currentContainer(forApp bundleID: String) async throws -> ContainerInfo?

    /// 保证应用至少有一个容器：无容器时建默认容器并指定（幂等）。
    func ensureDefaultContainer(forApp bundleID: String) async throws -> ContainerInfo


    /// 重命名容器：更新 `LCContainerInfo.plist` 的 `name`，并同步
    /// 所有引用该容器的应用 `LCContainers` 条目名。
    func renameContainer(containerID: String, name: String) async throws

    /// 更新容器的 App Group 隔离开关（`isolateAppGroup`）。
    func setIsolateAppGroup(_ value: Bool, containerID: String) async throws

    /// 更新容器的 identifierForVendor 伪装开关
    /// （`spoofIdentifierForVendor`）；开启且尚无伪装标识时
    /// 生成一个新的 UUID 写入 `spoofedIdentifierForVendor`
    /// （原版 `LCContainer` didSet 语义），关闭时保留已有标识。
    func setSpoofIdentifierForVendor(_ value: Bool, containerID: String) async throws

    /// 解绑：从应用的 `LCContainers` 移除该容器，数据保留在
    /// 磁盘上。若解绑的是当前/默认容器，`LCDataUUID` 改指
    /// 剩余首个容器；无剩余容器时移除 `LCDataUUID`。
    func unbindContainer(bundleID: String, containerID: String) async throws

    /// 删除容器数据：清空容器文件夹内容，保留文件夹本身与
    /// `LCContainerInfo.plist`（原版「删除数据」语义）。
    func deleteContainerData(containerID: String) async throws

    /// 清除该容器的钥匙串条目（以容器文件夹名为 label 的五类
    /// 条目，原版 `LCUtils.removeAppKeychain(dataUUID:)` 语义）。
    /// 任一类删除失败（非成功/不存在）时抛错，不静默吞掉。
    func clearKeychain(containerID: String) async throws

    /// 导入外部容器文件夹（安全作用域书签）：把文件夹登记为
    /// 应用的一个容器。已有 `LCContainerInfo.plist` 时沿用其
    /// 名称；没有时写入新 plist 并分配未占用钥匙串组。
    /// - Returns: 导入后的容器信息（id 为文件夹名）。
    func importExternalContainer(bundleID: String, folderURL: URL) async throws -> ContainerInfo

    /// 扫描未使用容器：数据根下未被任何应用 `LCContainers`
    /// 引用的容器文件夹（私有与共享根都扫）。
    func unusedContainers() async throws -> [ContainerInfo]

    /// 把一个未使用容器绑定到应用（追加到 `LCContainers`；
    /// 钥匙串组缺失/无效时分配未占用组）。容器已被其它应用
    /// 引用时抛错；已绑定到本应用时为无操作。
    func bindContainer(bundleID: String, containerID: String) async throws
}

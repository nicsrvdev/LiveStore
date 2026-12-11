// ContainerAndReloadTests.swift — P8-015 / P8-016 UI 测试
//
// 覆盖：长按菜单容器动作可用性矩阵、列表重载触发判定
//（数据库保存实体过滤）与 ReloadGate 合并逻辑、容器
// 指定状态判定、数据文件夹 URL、容器管理 ViewModel
//（加载 / 切换指定 / 新建并指定 / 删除数据 / 失败弹窗）。

import Foundation
import XCTest

@testable import LiveStore

// MARK: - 替身

private final class FakeContainerService: ContainerService,
    @unchecked Sendable
{
    var containers: [ContainerInfo] = []
    var sizes: [String: Int64] = [:]
    var moveError: Error? = nil
    var createError: Error? = nil
    private(set) var movedTo: [String] = []
    private(set) var deleted: [(String, Bool)] = []

    func createContainer(name: String) async throws -> ContainerInfo {
        if let createError { throw createError }
        let info = ContainerInfo(
            id: "created-\(containers.count)", name: name
        )
        containers.append(info)
        return info
    }

    func listContainers() async throws -> [ContainerInfo] { containers }

    func deleteContainer(
        containerID: String, deleteData: Bool
    ) async throws {
        deleted.append((containerID, deleteData))
        containers.removeAll { $0.id == containerID }
    }

    func moveApp(
        bundleID: String, toContainer containerID: String
    ) async throws {
        if let moveError { throw moveError }
        movedTo.append(containerID)
        // 模拟后端 moveApp：LCContainers 换成单目标。
        for index in containers.indices {
            containers[index].appIdentifiers.removeAll { $0 == bundleID }
            if containers[index].id == containerID {
                containers[index].appIdentifiers.append(bundleID)
            }
        }
    }

    func containerStorageSize(
        containerID: String
    ) async throws -> Int64 {
        sizes[containerID] ?? 0
    }

    func containers(forApp bundleID: String) async throws -> [ContainerInfo] {
        containers.filter { $0.appIdentifiers.contains(bundleID) }
    }

    func currentContainer(
        forApp bundleID: String
    ) async throws -> ContainerInfo? {
        try await containers(forApp: bundleID).first
    }

    func ensureDefaultContainer(
        forApp bundleID: String
    ) async throws -> ContainerInfo {
        if let current = try await currentContainer(forApp: bundleID) {
            return current
        }
        let info = try await createContainer(name: bundleID)
        try await moveApp(bundleID: bundleID, toContainer: info.id)
        return info
    }

    private(set) var renamed: [(String, String)] = []
    func renameContainer(containerID: String, name: String) async throws {
        renamed.append((containerID, name))
        for index in containers.indices where containers[index].id == containerID {
            containers[index].name = name
        }
    }

    private(set) var isolateAppGroupUpdates: [(String, Bool)] = []
    func setIsolateAppGroup(_ value: Bool, containerID: String) async throws {
        isolateAppGroupUpdates.append((containerID, value))
    }

    private(set) var spoofUpdates: [(String, Bool)] = []
    func setSpoofIdentifierForVendor(_ value: Bool, containerID: String) async throws {
        spoofUpdates.append((containerID, value))
    }

    private(set) var unbound: [(String, String)] = []
    func unbindContainer(bundleID: String, containerID: String) async throws {
        unbound.append((bundleID, containerID))
        for index in containers.indices where containers[index].id == containerID {
            containers[index].appIdentifiers.removeAll { $0 == bundleID }
        }
    }

    private(set) var dataDeleted: [String] = []
    func deleteContainerData(containerID: String) async throws {
        dataDeleted.append(containerID)
    }

    private(set) var keychainCleared: [String] = []
    func clearKeychain(containerID: String) async throws {
        keychainCleared.append(containerID)
    }

    func importExternalContainer(
        bundleID: String, folderURL: URL
    ) async throws -> ContainerInfo {
        let info = ContainerInfo(
            id: folderURL.lastPathComponent,
            name: folderURL.lastPathComponent,
            appIdentifiers: [bundleID]
        )
        containers.append(info)
        return info
    }

    func unusedContainers() async throws -> [ContainerInfo] {
        containers.filter { $0.appIdentifiers.isEmpty }
    }

    private(set) var bound: [(String, String)] = []
    func bindContainer(bundleID: String, containerID: String) async throws {
        bound.append((bundleID, containerID))
        for index in containers.indices where containers[index].id == containerID {
            containers[index].appIdentifiers.append(bundleID)
        }
    }
}

final class ContainerAndReloadTests: XCTestCase {

    private func makeApp() -> InstalledAppListItem {
        InstalledAppListItem(
            id: "com.example.guest", name: "Guest", version: "1.0",
            expirationDate: nil, isActive: true, target: "guest"
        )
    }

    // MARK: 菜单可用性含容器动作（P8-016）

    func testMenuAvailabilityContainers() {
        // 客人 + 容器服务接线：容器 / 打开数据文件夹在
        // 启动后（P8-019：客人无刷新，canRefresh
        // 传 true 也不出现）。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true,
                canManageContainers: true
            ),
            [.launch, .containers, .openDataFolder, .deleteGuest]
        )
        // 复制启动链接接线时在数据文件夹后。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true,
                canManageContainers: true, canCopyLaunchURL: true
            ),
            [
                .launch, .containers, .openDataFolder,
                .copyLaunchURL, .deleteGuest,
            ]
        )
        // 无容器也能指定：只有容器服务时菜单仍有入口
        //（启动报无容器时正是需要它的时候）。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: false, canModify: false,
                canManageContainers: true
            ),
            [.containers, .openDataFolder]
        )
        // 容器服务未接线：不出现假入口（旧矩阵不变）。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .guest, isHidden: false, isActive: true,
                canLaunch: true, canRefresh: true, canModify: true
            ),
            [.launch, .deleteGuest]
        )
        // 侧载无容器 / 启动链接概念：即使传 true 也不出现，
        // 刷新保留。
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canCopyLaunchURL: true
            ),
            [.refresh, .info, .deactivate, .deleteRecord]
        )
        XCTAssertEqual(
            AppMenuAvailability.actions(
                target: .sideloaded, isHidden: false, isActive: true,
                canLaunch: false, canRefresh: true, canModify: true,
                canManageContainers: true
            ),
            [.refresh, .info, .deactivate, .deleteRecord]
        )
    }

    // MARK: 复制启动链接拼接（P8-019）

    func testGuestLaunchURL() {
        // 带容器：与原版 copyLaunchUrl 同形态（scheme /
        // host 换 livestore）。
        XCTAssertEqual(
            GuestLaunchURL.string(
                relativeBundlePath: "Guest.app",
                containerFolderName: "ABC-123"
            ),
            "livestore://livestore-launch?bundle-name=Guest.app"
                + "&container-folder-name=ABC-123"
        )
        // 无容器：省略 container-folder-name。
        XCTAssertEqual(
            GuestLaunchURL.string(
                relativeBundlePath: "Guest.app",
                containerFolderName: nil
            ),
            "livestore://livestore-launch?bundle-name=Guest.app"
        )
        // bundle 名含空格 / &：百分号编码不拼坏查询。
        XCTAssertEqual(
            GuestLaunchURL.string(
                relativeBundlePath: "My App&.app",
                containerFolderName: ""
            ),
            "livestore://livestore-launch?bundle-name=My%20App%26.app"
        )
        // 空 bundle 名：不拼假链接。
        XCTAssertNil(
            GuestLaunchURL.string(
                relativeBundlePath: "", containerFolderName: "ABC-123"
            )
        )
    }

    // MARK: 重载触发判定（P8-015）

    func testShouldReloadForChangedEntities() {
        // 安装落盘 InstalledApp → 重载（全入口覆盖点）。
        XCTAssertTrue(InstalledAppsReload.shouldReload(
            changedEntityNames: ["InstalledApp"]
        ))
        XCTAssertTrue(InstalledAppsReload.shouldReload(
            changedEntityNames: ["InstalledApp", "RefreshHistory"]
        ))
        // 刷新历史行落盘 → 重载（D3：失败/拦截/客人记录
        // 只写 RefreshAttempt，历史头不能停在无记录）。
        XCTAssertTrue(InstalledAppsReload.shouldReload(
            changedEntityNames: ["RefreshAttempt"]
        ))
        // 无关保存 → 不重载。
        XCTAssertFalse(InstalledAppsReload.shouldReload(
            changedEntityNames: ["RefreshHistory"]
        ))
        // 信息不可解析 / 为空 → fail-open 多载一次。
        XCTAssertTrue(InstalledAppsReload.shouldReload(
            changedEntityNames: nil
        ))
        XCTAssertTrue(InstalledAppsReload.shouldReload(
            changedEntityNames: []
        ))
    }

    func testReloadGateCoalesces() {
        var gate = ReloadGate()
        XCTAssertFalse(gate.isLoading)
        // 首次请求立即加载。
        XCTAssertTrue(gate.request())
        XCTAssertTrue(gate.isLoading)
        // 加载中多次请求合并为一次待补跑。
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertTrue(gate.hasPendingReload)
        // 结束 → 补跑一次；补跑期间无新请求 → 空闲。
        XCTAssertTrue(gate.finish())
        XCTAssertTrue(gate.isLoading)
        XCTAssertFalse(gate.hasPendingReload)
        XCTAssertFalse(gate.finish())
        XCTAssertFalse(gate.isLoading)
        // 空闲后可再次加载。
        XCTAssertTrue(gate.request())
        XCTAssertFalse(gate.finish())
    }

    // MARK: 容器指定判定

    func testContainerAssignment() {
        let containers = [
            ContainerInfo(
                id: "a", name: "A",
                appIdentifiers: ["com.example.guest"]
            ),
            ContainerInfo(
                id: "b", name: "B",
                appIdentifiers: ["com.example.other"]
            ),
            ContainerInfo(id: "c", name: "C"),
        ]
        XCTAssertEqual(
            ContainerAssignment.currentContainerIDs(
                bundleID: "com.example.guest", containers: containers
            ),
            ["a"]
        )
        XCTAssertTrue(ContainerAssignment.isSoleCurrent(
            containerID: "a", bundleID: "com.example.guest",
            containers: containers
        ))
        XCTAssertFalse(ContainerAssignment.isSoleCurrent(
            containerID: "b", bundleID: "com.example.guest",
            containers: containers
        ))
        // 无容器（P8-016 场景）：当前集合为空。
        XCTAssertTrue(ContainerAssignment.currentContainerIDs(
            bundleID: "com.example.none", containers: containers
        ).isEmpty)
        // 多容器时任一都不是唯一当前，点按切换收敛单目标。
        let multi = [
            ContainerInfo(
                id: "a", name: "A",
                appIdentifiers: ["com.example.guest"]
            ),
            ContainerInfo(
                id: "b", name: "B",
                appIdentifiers: ["com.example.guest"]
            ),
        ]
        XCTAssertFalse(ContainerAssignment.isSoleCurrent(
            containerID: "a", bundleID: "com.example.guest",
            containers: multi
        ))
    }

    func testDataFolderURL() {
        let paths = RuntimePaths(
            docRoot: URL(fileURLWithPath: "/tmp/root"),
            groupRoot: URL(fileURLWithPath: "/tmp/group")
        )
        let privateContainer = ContainerInfo(id: "abc-123", name: "A")
        XCTAssertEqual(
            ContainerAssignment.dataFolderURL(
                container: privateContainer, paths: paths
            )?.absoluteString,
            "shareddocuments:///tmp/root/Data/Application/abc-123"
        )
        // 共享容器不给数据文件夹入口（LC 原版同款）。
        XCTAssertNil(ContainerAssignment.dataFolderURL(
            container: ContainerInfo(
                id: "abc", name: "S", isShared: true
            ),
            paths: paths
        ))
        // 非法标识不拼路径（防穿越）。
        XCTAssertNil(ContainerAssignment.dataFolderURL(
            container: ContainerInfo(id: "../escape", name: "X"),
            paths: paths
        ))
    }

    // MARK: 容器管理 ViewModel

    @MainActor
    func testContainerViewModelAssignCreateDelete() async {
        let service = FakeContainerService()
        service.containers = [
            ContainerInfo(id: "a", name: "A"),
            ContainerInfo(
                id: "b", name: "B",
                appIdentifiers: ["com.example.guest"]
            ),
        ]
        service.sizes = ["a": 1024, "b": 2048]
        let viewModel = ContainerManagementViewModel(
            app: makeApp(), containerService: service
        )
        await viewModel.load()
        XCTAssertEqual(viewModel.containers.count, 2)
        XCTAssertEqual(viewModel.currentContainers.map(\.id), ["b"])
        XCTAssertEqual(viewModel.storageSizes["a"], 1024)
        XCTAssertNil(viewModel.loadError)

        // 切换指定到已有容器。
        await viewModel.assign(service.containers[0])
        XCTAssertEqual(service.movedTo, ["a"])
        XCTAssertEqual(viewModel.currentContainers.map(\.id), ["a"])
        XCTAssertNotNil(viewModel.feedback)
        XCTAssertNil(viewModel.actionError)

        // 已是唯一当前：点按不重复切换。
        await viewModel.assign(viewModel.containers[0])
        XCTAssertEqual(service.movedTo, ["a"])

        // 新建并指定。
        viewModel.newContainerName = "  Fresh  "
        await viewModel.createAndAssign()
        XCTAssertEqual(viewModel.newContainerName, "")
        XCTAssertEqual(viewModel.currentContainers.first?.name, "Fresh")
        XCTAssertNotNil(viewModel.feedback)

        // 空名称：就近反馈，不调用后端。
        viewModel.newContainerName = "   "
        let countBefore = service.containers.count
        await viewModel.createAndAssign()
        XCTAssertEqual(service.containers.count, countBefore)
        XCTAssertNotNil(viewModel.feedback)

        // 删除当前容器数据：deleteData true，删后无当前容器。
        let current = viewModel.currentContainers[0]
        await viewModel.deleteData(current)
        XCTAssertEqual(service.deleted.count, 1)
        XCTAssertEqual(service.deleted.first?.0, current.id)
        XCTAssertEqual(service.deleted.first?.1, true)
        XCTAssertTrue(viewModel.currentContainers.isEmpty)
        XCTAssertNotNil(viewModel.feedback)
    }

    @MainActor
    func testContainerViewModelFailureSurfaces() async {
        let service = FakeContainerService()
        service.containers = [ContainerInfo(id: "a", name: "A")]
        service.moveError = AppError.validation(reason: "boom")
        let viewModel = ContainerManagementViewModel(
            app: makeApp(), containerService: service
        )
        await viewModel.load()
        await viewModel.assign(service.containers[0])
        // 失败弹窗说明就位，不假装已指定。
        XCTAssertNotNil(viewModel.actionError)
        XCTAssertTrue(viewModel.currentContainers.isEmpty)

        // 服务未接线：加载给出真实不可用说明。
        let unwired = ContainerManagementViewModel(
            app: makeApp(), containerService: nil
        )
        await unwired.load()
        XCTAssertNotNil(unwired.loadError)
        XCTAssertTrue(unwired.containers.isEmpty)
    }
}

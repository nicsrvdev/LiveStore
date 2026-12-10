// GuestUninstallTests.swift — LiveStore 客人卸载
//
// 覆盖：长按菜单卸载显隐（共享 / 私有 bundle 都出现——
// 自装客人在 App Group 共享根，沿原版「共享无卸载」会
// 全部隐藏，srv 2026-12-10 真机回归）、删数据第二段
// 显隐、卸载容器全集合并去重、运行中容器先停、卸载
// 后列表 / 计数即时更新 + 小组件发布、选删数据但容器
// 服务未接线时如实报错不假装删干净。

import Foundation
import XCTest

@testable import LiveStore

private final class FakeUninstallRuntimeService: RuntimeService,
    @unchecked Sendable
{
    private(set) var terminatedBundleIDs: [String] = []

    func launchGuest(bundleID: String) async throws {}
    func launchGuest(
        bundleID: String, mode: GuestLaunchMode
    ) async throws {}
    func forceResignGuest(bundleID: String) async throws {}
    func terminateGuest(bundleID: String) async throws {
        terminatedBundleIDs.append(bundleID)
    }
    func guestState(bundleID: String) async throws -> ContainerState {
        .notRunning
    }
    func listGuests() async throws -> [GuestApp] { [] }
}

final class GuestUninstallTests: XCTestCase {

    private func info(
        shared: Bool,
        containers: [GuestMenuContainer] = []
    ) -> GuestAppMenuInfo {
        GuestAppMenuInfo(
            bundlePath: URL(fileURLWithPath: "/tmp/Guest.app"),
            isShared: shared,
            containers: containers
        )
    }

    // MARK: - 菜单显隐

    func testUninstallVisibleForSharedAndPrivateGuests() {
        // 共享 bundle（自装客人的实际落点）必须有卸载。
        let shared = GuestMenuVisibility(
            info: info(shared: true),
            canLaunch: true, canModify: true,
            canManageContainers: true
        )
        XCTAssertTrue(shared.showsDelete)
        // 私有 bundle 同样有。
        let priv = GuestMenuVisibility(
            info: info(shared: false),
            canLaunch: true, canModify: true,
            canManageContainers: true
        )
        XCTAssertTrue(priv.showsDelete)
        // bundle 已不在磁盘（info 为 nil）仍可删记录。
        let missing = GuestMenuVisibility(
            info: nil,
            canLaunch: true, canModify: true,
            canManageContainers: true
        )
        XCTAssertTrue(missing.showsDelete)
        // 数据库未接线不出现假入口。
        let unwired = GuestMenuVisibility(
            info: info(shared: true),
            canLaunch: true, canModify: false,
            canManageContainers: true
        )
        XCTAssertFalse(unwired.showsDelete)
    }

    func testDeleteDataPromptVisibility() {
        let container = GuestMenuContainer(
            id: "UUID-1", name: "Main", isShared: true
        )
        // 有容器数据且容器服务接线：第二段问是否删数据
        // （共享容器同等对待）。
        let withData = GuestMenuVisibility(
            info: info(shared: true, containers: [container]),
            canLaunch: true, canModify: true,
            canManageContainers: true
        )
        XCTAssertTrue(withData.showsDeleteDataPrompt)
        // 无容器：一段确认直接卸载，数据无从删。
        let noData = GuestMenuVisibility(
            info: info(shared: true),
            canLaunch: true, canModify: true,
            canManageContainers: true
        )
        XCTAssertFalse(noData.showsDeleteDataPrompt)
        // 容器服务未接线：不问删数据（问了也删不了）。
        let unwired = GuestMenuVisibility(
            info: info(shared: true, containers: [container]),
            canLaunch: true, canModify: true,
            canManageContainers: false
        )
        XCTAssertFalse(unwired.showsDeleteDataPrompt)
    }

    // MARK: - 卸载计划

    func testContainerIDsMergeSnapshotAndScanned() {
        XCTAssertEqual(
            GuestUninstallPlan.containerIDs(
                snapshot: ["A", "B"],
                scanned: ["B", "C", ""]
            ),
            ["A", "B", "C"]
        )
        XCTAssertEqual(
            GuestUninstallPlan.containerIDs(
                snapshot: [], scanned: []
            ),
            []
        )
    }

    // MARK: - 运行中先停

    func testTerminateAppsStopsOnlyRunningContainers() async {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        MultitaskManager.registerMultitaskContainer(container: "RUN-1")
        MultitaskManager.registerMultitaskContainer(container: "RUN-2")

        // 模拟宿主真关：退出清理注销容器。
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        let stopped = await MultitaskManager.terminateApps(
            containers: ["RUN-1", "IDLE-1"]
        )
        XCTAssertEqual(stopped, ["RUN-1"])
        XCTAssertFalse(MultitaskManager.isUsing(container: "RUN-1"))
        // 不在卸载清单里的运行容器不受影响。
        XCTAssertTrue(MultitaskManager.isUsing(container: "RUN-2"))
    }

    // MARK: - 卸载执行（记录路径 + 即时刷新 + 小组件）

    @MainActor
    func testDeleteGuestRemovesRowPublishesWidgetAndStops() async throws {
        MultitaskManager.resetForTests()
        defer { MultitaskManager.resetForTests() }
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer {
            UserDefaults(suiteName: suiteName)?
                .removePersistentDomain(forName: suiteName)
        }
        let configuration = Configuration(
            standard: suite, appGroup: suite
        )
        let viewModel = HomeViewModel(configuration: configuration)
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.uninstall",
            target: .guest,
            installedAt: Date()
        ))
        let app = InstalledAppListItem(
            id: "com.example.uninstall", name: "Guest",
            version: "1.0", expirationDate: nil,
            isActive: true, target: "guest"
        )
        viewModel.apps = [app]
        viewModel.guestMenuInfo[app.id] = info(
            shared: true,
            containers: [GuestMenuContainer(
                id: "RUN-UNINSTALL", name: "Main", isShared: true
            )]
        )
        MultitaskManager.registerMultitaskContainer(
            container: "RUN-UNINSTALL"
        )

        // 模拟宿主真关：退出清理注销容器。
        MultitaskManager.virtualWindowCloserOverride = { container in
            MultitaskManager.unregisterMultitaskContainer(
                container: container
            )
            return true
        }
        let runtime = FakeUninstallRuntimeService()
        let published = LockedCounter()
        await viewModel.deleteGuest(
            app,
            deleteData: false,
            containerService: nil,
            database: database,
            certificateService: nil,
            appStateExpiry: nil,
            runtimeService: runtime,
            publishWidgetData: { published.increment() }
        )
        // 运行中先停（舞台注销 + 运行时状态清除）。
        XCTAssertFalse(
            MultitaskManager.isUsing(container: "RUN-UNINSTALL")
        )
        XCTAssertEqual(
            runtime.terminatedBundleIDs, ["com.example.uninstall"]
        )
        // 列表即时移除、计数归零、菜单快照清除。
        XCTAssertTrue(viewModel.apps.isEmpty)
        XCTAssertEqual(viewModel.bottomCount, 0)
        XCTAssertNil(viewModel.guestMenuInfo[app.id])
        XCTAssertNil(viewModel.actionError)
        // 小组件快照已发布一次。
        XCTAssertEqual(published.value, 1)
        // 数据库记录真删。
        let record = try await database.installedAppRecord(
            bundleID: "com.example.uninstall"
        )
        XCTAssertNil(record)
    }

    @MainActor
    func testDeleteDataWithoutContainerServiceReportsError() async throws {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer {
            UserDefaults(suiteName: suiteName)?
                .removePersistentDomain(forName: suiteName)
        }
        let configuration = Configuration(
            standard: suite, appGroup: suite
        )
        let viewModel = HomeViewModel(configuration: configuration)
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: UUID().uuidString,
            bundleIdentifier: "com.example.uninstalldata",
            target: .guest,
            installedAt: Date()
        ))
        let app = InstalledAppListItem(
            id: "com.example.uninstalldata", name: "Guest",
            version: "1.0", expirationDate: nil,
            isActive: true, target: "guest"
        )
        viewModel.apps = [app]
        viewModel.guestMenuInfo[app.id] = info(
            shared: true,
            containers: [GuestMenuContainer(
                id: "DATA-1", name: "Main", isShared: true
            )]
        )
        // 选了删数据但容器服务未接线：应用照删、数据实际
        // 保留，必须如实报错。
        await viewModel.deleteGuest(
            app,
            deleteData: true,
            containerService: nil,
            database: database,
            certificateService: nil,
            appStateExpiry: nil
        )
        XCTAssertTrue(viewModel.apps.isEmpty)
        XCTAssertNotNil(viewModel.actionError)
    }
}

/// 跨并发回调计数（小组件发布闭包是 @Sendable）。
private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

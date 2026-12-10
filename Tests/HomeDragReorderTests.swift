// HomeDragReorderTests.swift — 首页长按拖动排序测试
//
// 覆盖（srv 2026-12-10）：手动序纯逻辑（区内移动 /
// 跨区拒绝 / 编解码清洗 / 新装追加 / 卸载清理）、
// 排序模式三选与旧键推导、名称模式拖动自动切手动
// 并以当前显示序为种子、升 / 降序不破坏手动序存储、
// 搜索中拖动禁用、无障碍前移 / 后移、手动序持久化
// 重启保留；拖动灰蒙版多路清除（srv 2026-12-11 长按
// 松手蒙版不消失）与边缘返回 pop 判定（刷新记录页
// 左边缘右划返回不与左划删单条冲突）。

import Foundation
import XCTest

@testable import LiveStore

final class HomeDragReorderTests: XCTestCase {

    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
        suiteNames = []
        super.tearDown()
    }

    private func makeConfiguration() -> Configuration {
        let name = "livestore-dragsort-\(UUID().uuidString)"
        suiteNames.append(name)
        return Configuration(
            standard: UserDefaults(suiteName: name)!,
            appGroup: nil
        )
    }

    private func makeItem(
        _ id: String, name: String, hidden: Bool = false
    ) -> InstalledAppListItem {
        InstalledAppListItem(
            id: id, name: name, version: "1.0",
            expirationDate: nil, isActive: true,
            target: "guest", isHidden: hidden
        )
    }

    // MARK: - 纯逻辑：区内移动 / 跨区约束

    func testApplyingMoveWithinSection() {
        let order = ["a", "b", "c", "d"]
        // 向后拖：落到目标原位置。
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "a", targetID: "c",
                sectionIDs: order
            ),
            ["b", "c", "a", "d"]
        )
        // 向前拖：落到目标原位置。
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "d", targetID: "b",
                sectionIDs: order
            ),
            ["a", "d", "b", "c"]
        )
        // 拖到自己：接受且不变（落点不回弹）。
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "b", targetID: "b",
                sectionIDs: order
            ),
            order
        )
        // 拖到区首 / 区尾。
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "c", targetID: "a",
                sectionIDs: order
            ),
            ["c", "a", "b", "d"]
        )
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "b", targetID: "d",
                sectionIDs: order
            ),
            ["a", "c", "d", "b"]
        )
    }

    func testApplyingMoveKeepsOtherSectionSlots() {
        // 全序交错：普通 a/c/e、隐藏 h1/h2。普通区内
        // 移动只换普通占位，隐藏占位与相对序不动。
        let order = ["a", "h1", "c", "h2", "e"]
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "e", targetID: "a",
                sectionIDs: ["a", "c", "e"]
            ),
            ["e", "h1", "a", "h2", "c"]
        )
        // 隐藏区内移动同理，普通区不动。
        XCTAssertEqual(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "h2", targetID: "h1",
                sectionIDs: ["h1", "h2"]
            ),
            ["a", "h2", "c", "h1", "e"]
        )
    }

    func testApplyingMoveRejectsCrossSection() {
        let order = ["a", "b", "h1"]
        // 目标不在被拖所在区：不接受（视图回弹）。
        XCTAssertNil(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "a", targetID: "h1",
                sectionIDs: ["a", "b"]
            )
        )
        // 被拖不在区内（搜索子集等）：不接受。
        XCTAssertNil(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "h1", targetID: "a",
                sectionIDs: ["a", "b"]
            )
        )
        XCTAssertNil(
            HomeManualOrder.applyingMove(
                order: order, draggedID: "ghost", targetID: "a",
                sectionIDs: ["a", "b"]
            )
        )
    }

    func testAdjacentTargetBounds() {
        let section = ["a", "b", "c"]
        XCTAssertEqual(
            HomeManualOrder.adjacentTarget(
                sectionIDs: section, id: "b", offset: -1
            ),
            "a"
        )
        XCTAssertEqual(
            HomeManualOrder.adjacentTarget(
                sectionIDs: section, id: "b", offset: 1
            ),
            "c"
        )
        // 区首前移 / 区尾后移 / 不在区内：无目标，不跨区。
        XCTAssertNil(
            HomeManualOrder.adjacentTarget(
                sectionIDs: section, id: "a", offset: -1
            )
        )
        XCTAssertNil(
            HomeManualOrder.adjacentTarget(
                sectionIDs: section, id: "c", offset: 1
            )
        )
        XCTAssertNil(
            HomeManualOrder.adjacentTarget(
                sectionIDs: section, id: "h1", offset: 1
            )
        )
    }

    // MARK: - 纯逻辑：编解码 / 追加 / 清理

    func testSanitizedCodec() {
        XCTAssertEqual(
            HomeManualOrder.sanitized(["b", "", "a", "b", "c", "a"]),
            ["b", "a", "c"]
        )
        XCTAssertEqual(HomeManualOrder.sanitized([]), [])
        XCTAssertEqual(HomeManualOrder.sanitized(["", ""]), [])
    }

    func testReconciledAppendAndPrune() {
        // 新装追加末尾（传入名称升序），既有相对序不动。
        XCTAssertEqual(
            HomeManualOrder.reconciled(
                stored: ["c", "a"],
                installedIDs: ["a", "b", "c", "d"]
            ),
            ["c", "a", "b", "d"]
        )
        // 已卸载残留清理。
        XCTAssertEqual(
            HomeManualOrder.reconciled(
                stored: ["c", "gone", "a"],
                installedIDs: ["a", "c"]
            ),
            ["c", "a"]
        )
        // 脏存储先清洗再对账。
        XCTAssertEqual(
            HomeManualOrder.reconciled(
                stored: ["a", "a", ""],
                installedIDs: ["a", "b"]
            ),
            ["a", "b"]
        )
        XCTAssertEqual(
            HomeManualOrder.removing(["a", "b", "c"], id: "b"),
            ["a", "c"]
        )
        XCTAssertEqual(
            HomeManualOrder.removing(["a"], id: "ghost"), ["a"]
        )
    }

    func testManualFilterOrderingAndUnknownAppend() {
        let apps = [
            makeItem("com.q.alpha", name: "Alpha"),
            makeItem("com.q.delta", name: "Delta"),
            makeItem("com.q.mike", name: "Mike"),
            makeItem("com.q.zula", name: "Zula", hidden: true),
            makeItem("com.q.hotel", name: "Hotel", hidden: true),
        ]
        // 手动序区内相对序即显示序，隐藏区整段在后。
        var visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true,
            sortMode: .manual,
            manualOrder: [
                "com.q.mike", "com.q.zula", "com.q.alpha",
                "com.q.hotel", "com.q.delta",
            ]
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Mike", "Alpha", "Delta", "Zula", "Hotel"]
        )
        // 不在序中的新装排已排序之后、彼此名称升序。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "", showHidden: true,
            sortMode: .manual,
            manualOrder: ["com.q.delta"]
        )
        XCTAssertEqual(
            visible.map(\.name),
            ["Delta", "Alpha", "Mike", "Hotel", "Zula"]
        )
        // 搜索在手动模式下只过滤、区内保持手动序。
        visible = HomeAppListFilter.visibleApps(
            apps, searchText: "a", showHidden: true,
            sortMode: .manual,
            manualOrder: [
                "com.q.delta", "com.q.alpha", "com.q.zula",
            ]
        )
        XCTAssertEqual(visible.map(\.name), ["Delta", "Alpha", "Zula"])
    }

    // MARK: - 排序模式持久化 / 旧键推导

    func testSortModeStorageAndLegacyDerivation() {
        // 旧版本只有 homeSortAscending：推导升 / 降序。
        XCTAssertEqual(
            HomeSortMode(storageValue: nil, legacyAscending: true),
            .nameAscending
        )
        XCTAssertEqual(
            HomeSortMode(storageValue: nil, legacyAscending: false),
            .nameDescending
        )
        // 未知值回退推导，不崩。
        XCTAssertEqual(
            HomeSortMode(storageValue: "bogus", legacyAscending: false),
            .nameDescending
        )
        XCTAssertEqual(
            HomeSortMode(storageValue: "manual", legacyAscending: true),
            .manual
        )

        let configuration = makeConfiguration()
        XCTAssertNil(configuration.homeSortMode)
        XCTAssertEqual(configuration.homeManualOrder, [])
        // 旧键降序 → 新 VM 降序。
        configuration.homeSortAscending = false
        var viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.sortMode, .nameDescending)
        XCTAssertFalse(viewModel.sortAscending)
        // 切手动落盘且不改旧键；重进仍手动。
        viewModel.setSortMode(.manual)
        XCTAssertEqual(configuration.homeSortMode, "manual")
        XCTAssertFalse(configuration.homeSortAscending)
        viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.sortMode, .manual)
        // 切升序同步回写旧键。
        viewModel.setSortMode(.nameAscending)
        XCTAssertEqual(configuration.homeSortMode, "nameAscending")
        XCTAssertTrue(configuration.homeSortAscending)
    }

    func testManualOrderPersistsAcrossRelaunch() {
        let configuration = makeConfiguration()
        configuration.homeManualOrder = ["com.q.b", "com.q.a"]
        configuration.homeSortMode = "manual"
        let viewModel = HomeViewModel(configuration: configuration)
        XCTAssertEqual(viewModel.manualOrder, ["com.q.b", "com.q.a"])
        // 脏存储读回清洗。
        configuration.homeManualOrder = ["com.q.b", "com.q.b", ""]
        XCTAssertEqual(
            HomeViewModel(configuration: configuration).manualOrder,
            ["com.q.b"]
        )
    }

    // MARK: - ViewModel 拖动

    private func makeViewModelWithApps(
        configuration: Configuration
    ) -> HomeViewModel {
        let viewModel = HomeViewModel(configuration: configuration)
        viewModel.apps = [
            makeItem("com.q.alpha", name: "Alpha"),
            makeItem("com.q.delta", name: "Delta"),
            makeItem("com.q.mike", name: "Mike"),
            makeItem("com.q.hotel", name: "Hotel", hidden: true),
            makeItem("com.q.zula", name: "Zula", hidden: true),
        ]
        viewModel.showHiddenApps = true
        return viewModel
    }

    func testDragInNameModeSeedsAndSwitchesToManual() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        XCTAssertEqual(viewModel.sortMode, .nameAscending)
        // 名称升序显示 Alpha/Delta/Mike + Hotel/Zula；
        // 拖 Mike 到 Alpha 位：种子为当前显示序再移动，
        // 其余图标不跳位，模式自动切手动并落盘。
        XCTAssertTrue(
            viewModel.moveApp(
                draggedID: "com.q.mike", toTargetID: "com.q.alpha"
            )
        )
        XCTAssertEqual(viewModel.sortMode, .manual)
        XCTAssertEqual(configuration.homeSortMode, "manual")
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Mike", "Alpha", "Delta"]
        )
        XCTAssertEqual(
            viewModel.filteredSections.hidden.map(\.name),
            ["Hotel", "Zula"]
        )
        XCTAssertEqual(
            configuration.homeManualOrder, viewModel.manualOrder
        )
        // 重进首页手动序保留。
        let relaunched = makeViewModelWithApps(configuration: configuration)
        XCTAssertEqual(relaunched.sortMode, .manual)
        XCTAssertEqual(
            relaunched.filteredSections.regular.map(\.name),
            ["Mike", "Alpha", "Delta"]
        )
    }

    func testNameSortSelectionDoesNotDestroyManualOrder() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        XCTAssertTrue(
            viewModel.moveApp(
                draggedID: "com.q.mike", toTargetID: "com.q.alpha"
            )
        )
        let manual = viewModel.manualOrder
        // 切降序只是显示口径：手动序存储原样保留。
        viewModel.setSortMode(.nameDescending)
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Mike", "Delta", "Alpha"]
        )
        XCTAssertEqual(viewModel.manualOrder, manual)
        XCTAssertEqual(configuration.homeManualOrder, manual)
        // 切回手动恢复原手动序。
        viewModel.setSortMode(.manual)
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Mike", "Alpha", "Delta"]
        )
        XCTAssertEqual(viewModel.manualOrder, manual)
    }

    func testDragCrossSectionAndSearchRejected() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        // 跨区拖动不接受：模式与顺序都不变。
        XCTAssertFalse(
            viewModel.moveApp(
                draggedID: "com.q.alpha", toTargetID: "com.q.hotel"
            )
        )
        XCTAssertFalse(
            viewModel.moveApp(
                draggedID: "com.q.hotel", toTargetID: "com.q.alpha"
            )
        )
        XCTAssertEqual(viewModel.sortMode, .nameAscending)
        XCTAssertTrue(viewModel.manualOrder.isEmpty)
        // 隐藏区内拖动接受，普通区不动。
        XCTAssertTrue(
            viewModel.moveApp(
                draggedID: "com.q.zula", toTargetID: "com.q.hotel"
            )
        )
        XCTAssertEqual(
            viewModel.filteredSections.hidden.map(\.name),
            ["Zula", "Hotel"]
        )
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Alpha", "Delta", "Mike"]
        )
        // 搜索中拖动 / 无障碍移动一律禁用。
        viewModel.searchText = "a"
        XCTAssertFalse(viewModel.canReorder)
        XCTAssertFalse(
            viewModel.moveApp(
                draggedID: "com.q.alpha", toTargetID: "com.q.delta"
            )
        )
        XCTAssertFalse(
            viewModel.moveAppByOffset(id: "com.q.alpha", offset: 1)
        )
        viewModel.searchText = ""
        XCTAssertTrue(viewModel.canReorder)
    }

    func testMoveByOffsetWithinSection() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        // 后移一位（名称模式下同样切手动种序）。
        XCTAssertTrue(
            viewModel.moveAppByOffset(id: "com.q.alpha", offset: 1)
        )
        XCTAssertEqual(viewModel.sortMode, .manual)
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Delta", "Alpha", "Mike"]
        )
        // 区首前移 / 区尾后移不接受、不跨区。
        XCTAssertFalse(
            viewModel.moveAppByOffset(id: "com.q.delta", offset: -1)
        )
        XCTAssertFalse(
            viewModel.moveAppByOffset(id: "com.q.mike", offset: 1)
        )
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Delta", "Alpha", "Mike"]
        )
    }

    func testReconcileOnLoadAppendPruneAndUninstallCleanup() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        XCTAssertTrue(
            viewModel.moveApp(
                draggedID: "com.q.mike", toTargetID: "com.q.alpha"
            )
        )
        // 新装客人（名称升序取序传入）追加末尾：
        // 普通区显示在区尾，既有相对序不动。
        viewModel.apps.append(makeItem("com.q.new", name: "New"))
        viewModel.reconcileManualOrder(installed: viewModel.apps)
        XCTAssertEqual(viewModel.manualOrder.last, "com.q.new")
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Mike", "Alpha", "Delta", "New"]
        )
        // 已卸载残留经对账清理。
        viewModel.apps.removeAll { $0.id == "com.q.delta" }
        viewModel.reconcileManualOrder(installed: viewModel.apps)
        XCTAssertFalse(viewModel.manualOrder.contains("com.q.delta"))
        // 卸载即时清理入口。
        viewModel.removeFromManualOrder(id: "com.q.alpha")
        XCTAssertFalse(viewModel.manualOrder.contains("com.q.alpha"))
        XCTAssertEqual(
            configuration.homeManualOrder, viewModel.manualOrder
        )
        // 已安装集为空不抹序（数据库瞬时为空保护）。
        let kept = viewModel.manualOrder
        viewModel.reconcileManualOrder(installed: [])
        XCTAssertEqual(viewModel.manualOrder, kept)
    }

    func testSwitchToManualWithEmptyOrderSeedsFromDisplay() {
        let configuration = makeConfiguration()
        let viewModel = makeViewModelWithApps(configuration: configuration)
        viewModel.setSortMode(.nameDescending)
        // 手动序为空时切手动：以当前降序显示序为种子，
        // 图标不跳位。
        viewModel.setSortMode(.manual)
        XCTAssertEqual(
            viewModel.filteredSections.regular.map(\.name),
            ["Mike", "Delta", "Alpha"]
        )
        XCTAssertEqual(
            viewModel.filteredSections.hidden.map(\.name),
            ["Zula", "Hotel"]
        )
        XCTAssertEqual(
            configuration.homeManualOrder, viewModel.manualOrder
        )
    }

    // MARK: - 拖动灰蒙版清除（HomeDragDimState）

    func testDragDimSetOnlyByPreviewAppear() {
        XCTAssertEqual(
            HomeDragDimState.next(
                current: nil, event: .previewAppeared, appID: "a"
            ),
            "a"
        )
        // 长按另一图标：蒙版转移，前一个恢复。
        XCTAssertEqual(
            HomeDragDimState.next(
                current: "a", event: .previewAppeared, appID: "b"
            ),
            "b"
        )
    }

    func testDragDimLatePreviewAfterPressEndDoesNotStick() {
        // 菜单胜出竞态：松手已清蒙版，拖动预览 onAppear
        // 迟到——手指已不在卡上，不得重新置位，否则灰
        // 蒙版松手不消失、长按另一图标才恢复。
        XCTAssertNil(HomeDragDimState.next(
            current: nil, event: .previewAppeared, appID: "a",
            isPressing: false
        ))
        // 迟到预览也不得抢走新长按卡的蒙版。
        XCTAssertEqual(
            HomeDragDimState.next(
                current: "b", event: .previewAppeared, appID: "a",
                isPressing: false
            ),
            "b"
        )
        // 手指仍按住时预览出现照常置位（真拖动）。
        XCTAssertEqual(
            HomeDragDimState.next(
                current: nil, event: .previewAppeared, appID: "a",
                isPressing: true
            ),
            "a"
        )
    }

    func testDragDimClearedOnEveryEndPath() {
        // 松手 / 取消、预览消失、落点完成、卡消失：
        // 任一到达都清（菜单胜出时预览消失可能不来，
        // 按压结束是主路）。
        for event: HomeDragDimState.Event in [
            .pressEndedOrCancelled, .previewDisappeared,
            .dropCompleted, .cardDisappeared,
        ] {
            XCTAssertNil(
                HomeDragDimState.next(
                    current: "a", event: event, appID: "a"
                ),
                "\(event) 应清除蒙版"
            )
        }
        // 上下文重置无条件清。
        XCTAssertNil(HomeDragDimState.next(
            current: "a", event: .contextReset, appID: nil
        ))
    }

    func testDragDimStaleClearDoesNotClearNewCard() {
        // 前一张卡的迟到清除信号不误清新长按的卡。
        for event: HomeDragDimState.Event in [
            .pressEndedOrCancelled, .previewDisappeared,
            .dropCompleted, .cardDisappeared,
        ] {
            XCTAssertEqual(
                HomeDragDimState.next(
                    current: "b", event: event, appID: "a"
                ),
                "b",
                "\(event) 不应误清其它卡"
            )
        }
        // 无蒙版时清除保持无蒙版。
        XCTAssertNil(HomeDragDimState.next(
            current: nil, event: .pressEndedOrCancelled,
            appID: "a"
        ))
    }

    // MARK: - 边缘返回 pop 判定（InteractivePopDecision）

    func testInteractivePopShouldBegin() {
        XCTAssertTrue(InteractivePopDecision.shouldBegin(
            isPopRecognizer: true, stackDepth: 2,
            isTransitioning: false
        ))
        // 首页（栈深 1）无处可退。
        XCTAssertFalse(InteractivePopDecision.shouldBegin(
            isPopRecognizer: true, stackDepth: 1,
            isTransitioning: false
        ))
        // 转场中不重复触发；非 pop 识别器不放行。
        XCTAssertFalse(InteractivePopDecision.shouldBegin(
            isPopRecognizer: true, stackDepth: 3,
            isTransitioning: true
        ))
        XCTAssertFalse(InteractivePopDecision.shouldBegin(
            isPopRecognizer: false, stackDepth: 3,
            isTransitioning: false
        ))
    }

    func testInteractivePopFailureRelationship() {
        // List 左划删除 / 滚动等非边缘 pan 等 pop 失败：
        // 左划删单条时 pop 立即失败、删除照常，左边缘
        // 右划时 pop 胜出。
        XCTAssertTrue(
            InteractivePopDecision.shouldBeRequiredToFailBy(
                otherIsPan: true, otherIsEdgePan: false
            )
        )
        // 边缘 pan 不自等；非 pan 手势不受影响。
        XCTAssertFalse(
            InteractivePopDecision.shouldBeRequiredToFailBy(
                otherIsPan: true, otherIsEdgePan: true
            )
        )
        XCTAssertFalse(
            InteractivePopDecision.shouldBeRequiredToFailBy(
                otherIsPan: false, otherIsEdgePan: false
            )
        )
    }

    func testEdgeSwipeBackDecision() {
        // 左边缘向右划过阈值：返回（刷新记录页兜底手势）。
        XCTAssertTrue(EdgeSwipeBackDecision.shouldGoBack(
            startX: 8,
            translation: CGSize(width: 80, height: 10)
        ))
        // 触点不在左边缘：不返回（行内右划无动作）。
        XCTAssertFalse(EdgeSwipeBackDecision.shouldGoBack(
            startX: 120,
            translation: CGSize(width: 80, height: 10)
        ))
        // 向左划（删单条方向）：不返回。
        XCTAssertFalse(EdgeSwipeBackDecision.shouldGoBack(
            startX: 8,
            translation: CGSize(width: -80, height: 0)
        ))
        // 右移不足阈值 / 纵向占优（滚动）：不返回。
        XCTAssertFalse(EdgeSwipeBackDecision.shouldGoBack(
            startX: 8,
            translation: CGSize(width: 40, height: 0)
        ))
        XCTAssertFalse(EdgeSwipeBackDecision.shouldGoBack(
            startX: 8,
            translation: CGSize(width: 80, height: 80)
        ))
    }
}

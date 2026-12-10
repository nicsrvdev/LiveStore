// UnifiedRenewalIntentTests.swift — LiveStore 统一续签入口测试
//
// 覆盖 srv 拍板的统一续签分流：Wi-Fi / unknown 分段点火
// 立即返回未结束纸条（开启蜂窝=是，循环不误关数据）并经
// 继续轮询到终局（2026-12-10 Wi-Fi intent 同步等整批撞
// 系统时限 timeout 修复）、蜂窝四步推进、失败只进实体不
// 抛错、Finish 传错参容错、开始蜂窝续签隐藏兼容、旧会话
// 存档容缺解码。

import Foundation
import XCTest

@testable import LiveStore

final class UnifiedRenewalIntentTests: XCTestCase {

    private func temporarySessionURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("unified-renewal-\(UUID().uuidString).json")
    }

    private func result(
        _ bundleID: String, success: Bool, error: String? = nil
    ) -> RefreshResult {
        RefreshResult(
            bundleIdentifier: bundleID,
            isSuccess: success,
            method: .intentWiFi,
            finishedAt: Date(),
            errorDescription: error
        )
    }

    // MARK: Wi-Fi 分段（intent 时限内返回 + Continue 轮询终局）

    func testWiFiReturnsUnfinishedSegmentedStepImmediately() async {
        // 整批耗时远超 intent 时限时首张纸条仍须立即返回：
        // 管线 handler 挂起 10 s，runner 必须远早于它返回
        // （阈值 5 s：CI 模拟器负载下纯内存路径曾测出
        // 3.2 s，1.5 s 阈值假失败；5 s 仍能区分等整批）
        // 未结束纸条，且 cellularEnabled=true——srv 现有循环
        // 内层「开启蜂窝是是→打开，否则→关闭」只打开数据，
        // 绝不误关。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 15
        )
        var cellularBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            beginCellularWorkflow: {
                cellularBegan = true
                throw AppError.runtime(reason: "must not begin cellular")
            },
            beginSegmentedWorkflow: { kind in
                coordinator.beginSegmented(networkKind: kind) {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return RefreshAllResult(results: [
                        self.result("com.example.a", success: true),
                        self.result("com.example.b", success: true),
                    ], finishedAt: Date())
                }
            }
        )
        let started = Date()
        let step = await runner.run()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 5, "Wi-Fi 首张纸条必须在 intent 时限内返回，不等整批")
        XCTAssertFalse(step.finished, "分段首张纸条未结束，循环 Continue 轮询")
        XCTAssertTrue(step.cellularEnabled,
                      "开启蜂窝=是：现有循环只打开数据，绝不误关")
        XCTAssertEqual(step.networkType, NetworkEnvironmentKind.wifi.localizedName)
        XCTAssertFalse(step.continuation.isEmpty, "必须带接续标识供 Continue 轮询")
        XCTAssertFalse(cellularBegan, "Wi-Fi 不得点火蜂窝工作流")
        XCTAssertTrue(coordinator.hasActiveSession)
        XCTAssertFalse(coordinator.hasActiveWorkflowSession,
                       "分段会话不算工作流会话，管线模式不翻 workflowToggle")

        // Continue 轮询到终局：带成功数，终局开启蜂窝=是。
        let terminal = await coordinator.continueSession(
            continuation: step.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.successCount, 2)
        XCTAssertEqual(terminal.failureCount, 0)
        XCTAssertEqual(terminal.state, "succeeded")
        XCTAssertEqual(
            terminal.networkType,
            NetworkEnvironmentKind.wifi.localizedName)
        XCTAssertTrue(
            coordinator.finishSession(continuation: step.continuation))
    }

    func testWiFiPartialFailureTerminalCarriesErrorWithoutThrowing() async {
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            beginCellularWorkflow: {
                throw AppError.runtime(reason: "must not begin cellular")
            },
            beginSegmentedWorkflow: { kind in
                coordinator.beginSegmented(networkKind: kind) {
                    RefreshAllResult(results: [
                        self.result("com.example.a", success: true),
                        self.result(
                            "com.example.b", success: false, error: "boom"),
                    ], finishedAt: Date())
                }
            }
        )
        let begin = await runner.run()
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)
        // 不抛错：失败进终局实体，快捷指令循环不被打断。
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.successCount, 1)
        XCTAssertEqual(terminal.failureCount, 1)
        XCTAssertTrue(terminal.errorMessage.contains("boom"))
        XCTAssertEqual(terminal.state, "failed")
    }

    func testWiFiIgnitionFailureReturnsFinishedStepWithoutThrowing() async {
        var logged: [String] = []
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            beginCellularWorkflow: {
                throw AppError.runtime(reason: "must not begin cellular")
            },
            beginSegmentedWorkflow: { _ in
                throw AppError.runtime(reason: "pipeline down")
            },
            logError: { logged.append($0) }
        )
        let step = await runner.run()
        XCTAssertTrue(step.finished, "点火失败当场终局，不让循环白轮询")
        XCTAssertTrue(step.cellularEnabled, "C-1：失败终局同样 cellularEnabled=true")
        XCTAssertEqual(step.successCount, 0)
        XCTAssertEqual(step.failureCount, 1, "整批失败记 1")
        XCTAssertTrue(step.errorMessage.contains("pipeline down"))
        XCTAssertEqual(logged.count, 1, "点火失败记 error 日志")
    }

    // MARK: 蜂窝四步

    func testCellularReturnsUnfinishedStepAndContinueFinishesWithCounts() async {
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        coordinator.setRefreshHandler { [weak coordinator] in
            guard let coordinator else {
                throw AppError.runtime(reason: "gone")
            }
            _ = await coordinator.requestToggleAndWait(desired: false)
            _ = await coordinator.requestToggleAndWait(desired: true)
            return RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: true,
                    method: .intentCellular, finishedAt: Date()),
                RefreshResult(
                    bundleIdentifier: "com.example.b", isSuccess: false,
                    method: .intentCellular, finishedAt: Date(),
                    errorDescription: "cellular boom"),
            ], finishedAt: Date())
        }
        var segmentedBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .cellular },
            beginCellularWorkflow: { coordinator.begin() },
            beginSegmentedWorkflow: { _ in
                segmentedBegan = true
                throw AppError.runtime(reason: "must not segment")
            }
        )
        let begin = await runner.run()
        XCTAssertFalse(begin.finished, "蜂窝首张纸条未结束")
        XCTAssertTrue(begin.cellularEnabled)
        XCTAssertFalse(begin.continuation.isEmpty, "必须带接续标识")
        XCTAssertEqual(
            begin.networkType,
            NetworkEnvironmentKind.cellular.localizedName)
        XCTAssertFalse(segmentedBegan, "蜂窝不得走 Wi-Fi 分段")

        // 继续推进：关数据宣布 → 开数据宣布 → 结束带计数。
        let step1 = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(step1.finished)
        XCTAssertFalse(step1.cellularEnabled)
        let step2 = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertFalse(step2.finished)
        XCTAssertTrue(step2.cellularEnabled)
        let step3 = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(step3.finished)
        XCTAssertEqual(step3.successCount, 1)
        XCTAssertEqual(step3.failureCount, 1)
        XCTAssertTrue(step3.errorMessage.contains("cellular boom"))
        XCTAssertEqual(
            step3.networkType,
            NetworkEnvironmentKind.cellular.localizedName)
        XCTAssertTrue(
            coordinator.finishSession(continuation: begin.continuation))
    }

    // MARK: 网络不可知

    func testUnknownNetworkSegmentsAndTerminalCarriesFailure() async {
        // C-3 语义不变：unknown 进管线整批拦截（逐应用写
        // 失败历史 + 完成通知由管线负责）；只是改分段点火，
        // 管线内复探翻 Wi-Fi 时整批也不压在 perform 时限内。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 15
        )
        var cellularBegan = false
        var segmentedKind: NetworkEnvironmentKind?
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .unknown },
            beginCellularWorkflow: {
                cellularBegan = true
                throw AppError.runtime(reason: "must not begin cellular")
            },
            beginSegmentedWorkflow: { kind in
                segmentedKind = kind
                return coordinator.beginSegmented(networkKind: kind) {
                    RefreshAllResult(results: [
                        self.result(
                            "com.example.a", success: false,
                            error: "network unknown"),
                    ], finishedAt: Date())
                }
            }
        )
        let begin = await runner.run()
        XCTAssertEqual(segmentedKind, .unknown)
        XCTAssertFalse(cellularBegan, "unknown 不点火蜂窝工作流")
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled, "数据保持开启兜底，不误关")
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(
            terminal.networkType,
            NetworkEnvironmentKind.unknown.localizedName)
        XCTAssertEqual(terminal.failureCount, 1)
        XCTAssertTrue(terminal.errorMessage.contains("network unknown"))
    }

    func testReprobeFlipToCellularBeginsWorkflowInsteadOfPipeline() async {
        // C-2：首探 Wi-Fi、进管线前复探翻蜂窝 → 改道四步
        // 工作流，不进管线走 TurnOffData 转跳（锁屏）。
        var probeCount = 0
        var segmentedBegan = false
        var cellularBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: {
                probeCount += 1
                return probeCount == 1 ? .wifi : .cellular
            },
            beginCellularWorkflow: {
                cellularBegan = true
                return CellularRenewalStep(
                    continuation: "cell-1", cellularEnabled: true,
                    finished: false, state: "running", taskId: "t",
                    sequence: 0)
            },
            beginSegmentedWorkflow: { _ in
                segmentedBegan = true
                throw AppError.runtime(reason: "must not segment")
            }
        )
        let step = await runner.run()
        XCTAssertTrue(cellularBegan, "复探翻蜂窝应改道四步工作流")
        XCTAssertFalse(segmentedBegan, "不得分段进管线转跳 TurnOffData")
        XCTAssertFalse(step.finished)
        XCTAssertEqual(step.continuation, "cell-1")
    }

    func testUnwiredCoordinatorIntentsReturnFallbackStepWithoutThrowing() async throws {
        // 第 8 条：四步 intent 协调员未接线不抛错，返回
        // 兜底纸条（Finish 契约 Bool 返回 false）。
        AutomationIntentServices.register(
            refreshService: nil, coordinator: nil,
            installationService: nil, toggler: nil)
        defer {
            AutomationIntentServices.register(
                refreshService: nil, coordinator: nil,
                installationService: nil, toggler: nil)
        }
        let beginResult = try await BeginCellularRenewalIntent().perform()
        let begin = try XCTUnwrap(beginResult.value)
        XCTAssertTrue(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)
        XCTAssertEqual(begin.failureCount, 1)
        XCTAssertFalse(begin.errorMessage.isEmpty)

        var continueIntent = ContinueCellularRenewalIntent()
        continueIntent.continuation = "cont-x"
        let continuedResult = try await continueIntent.perform()
        let continued = try XCTUnwrap(continuedResult.value)
        XCTAssertTrue(continued.finished)
        XCTAssertTrue(continued.cellularEnabled)
        XCTAssertEqual(continued.failureCount, 1)
        XCTAssertEqual(continued.continuation, "cont-x")

        var finishIntent = FinishCellularRenewalIntent()
        finishIntent.continuation = "cont-x"
        let finished = try await finishIntent.perform()
        XCTAssertEqual(finished.value, false)
    }

    // MARK: Finish 传错参容错（srv 2026-12-10 真机）

    func testFinishWithFinishedBooleanAfterTerminalCleansUp() async {
        // srv 尾部结束续签参数误绑步骤的已结束（传入「否」）：
        // 批次已终局时容错清理返回 true，不吞已发通知、
        // 不回滚终局计数；重复 Finish 幂等 true。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        let begin = coordinator.beginSegmented(networkKind: .cellular) {
            RefreshAllResult(results: [
                self.result("com.example.a", success: true),
            ], finishedAt: Date())
        }
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.successCount, 1)
        XCTAssertTrue(coordinator.finishSession(continuation: "否"),
                      "传错参但已终局：容错清理返回 true")
        XCTAssertFalse(coordinator.hasActiveSession)
        XCTAssertTrue(coordinator.finishSession(continuation: "否"),
                      "重复 Finish 幂等 true")
        XCTAssertTrue(
            coordinator.finishSession(continuation: begin.continuation),
            "清理后再用正确标识 Finish 同样幂等 true")
    }

    func testFinishWithWrongParameterWhileRunningDoesNotCancel() async {
        // 运行中传错参绝不误取消批次：返回 false，管线照常
        // 跑到终局，终局计数完整（通知由管线完成回调发出，
        // 不被 Finish 吞掉）。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5
        )
        let begin = coordinator.beginSegmented(networkKind: .wifi) {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return RefreshAllResult(results: [
                self.result("com.example.a", success: true),
            ], finishedAt: Date())
        }
        XCTAssertFalse(coordinator.finishSession(continuation: "否"),
                       "运行中传错参返回 false")
        XCTAssertTrue(coordinator.hasActiveSession, "批次未被误取消")
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.successCount, 1)
        XCTAssertEqual(terminal.failureCount, 0)
    }

    func testLooksLikeFinishedBoolean() {
        XCTAssertTrue(
            CellularWorkflowCoordinator.looksLikeFinishedBoolean("否"))
        XCTAssertTrue(
            CellularWorkflowCoordinator.looksLikeFinishedBoolean("是"))
        XCTAssertTrue(
            CellularWorkflowCoordinator.looksLikeFinishedBoolean("false"))
        XCTAssertFalse(
            CellularWorkflowCoordinator.looksLikeFinishedBoolean(
                UUID().uuidString))
    }

    // MARK: 实体与兼容

    func testEntityCarriesUnifiedFields() {
        let step = CellularRenewalStep(
            continuation: "cont-1",
            cellularEnabled: false,
            finished: true,
            state: "failed",
            taskId: "task-1",
            sequence: 0,
            networkType: NetworkEnvironmentKind.wifi.localizedName,
            successCount: 3,
            failureCount: 1,
            errorMessage: "some error"
        )
        let entity = CellularRenewalStepEntity(step: step)
        XCTAssertEqual(entity.id, "cont-1")
        XCTAssertTrue(entity.finished)
        XCTAssertFalse(entity.cellularEnabled)
        XCTAssertEqual(entity.networkType, step.networkType)
        XCTAssertEqual(entity.successCount, 3)
        XCTAssertEqual(entity.failureCount, 1)
        XCTAssertEqual(entity.errorMessage, "some error")
    }

    func testBeginCellularIntentHiddenButKeptForCompatibility() {
        XCTAssertFalse(
            BeginCellularRenewalIntent.isDiscoverable,
            "开始蜂窝续签隐藏出动作选择器，既有自动化仍可执行")
        XCTAssertTrue(RefreshAllAppsIntent.isDiscoverable)
        XCTAssertTrue(ContinueCellularRenewalIntent.isDiscoverable)
        XCTAssertTrue(FinishCellularRenewalIntent.isDiscoverable)
    }

    func testOldSessionArchiveDecodesWithoutUnifiedFields() throws {
        // 旧版本落盘格式：无 networkType / 成功失败数 / 错误信息。
        let json = """
        {"continuation":"old-1","taskId":"t","stage":"running",\
        "desiredCellularEnabled":true,"awaitingConfirmation":false,\
        "requestSequence":0,"confirmedSequence":0,\
        "announcedSequence":0,"finished":false,\
        "createdAt":"2026-12-10T00:00:00Z",\
        "updatedAt":"2026-12-10T00:00:00Z"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(
            CellularWorkflowSessionState.self, from: Data(json.utf8))
        XCTAssertEqual(state.continuation, "old-1")
        XCTAssertEqual(state.successCount, 0)
        XCTAssertEqual(state.failureCount, 0)
        XCTAssertEqual(state.errorMessage, "")
        XCTAssertEqual(
            state.networkType,
            NetworkEnvironmentKind.cellular.localizedName)
    }

    func testCellularHungPipelineTerminalCarriesFailureWithoutThrowing() async {
        // srv 2026-12-10 19:24 蜂窝快捷指令空转：管线挂住
        // 时统一入口的循环必须在总时限内拿到终局纸条
        // （失败记 1、期望开数据），不抛错、不耗尽 20 轮。
        let coordinator = CellularWorkflowCoordinator(
            sessionFileURL: temporarySessionURL(),
            toggleConfirmationTimeout: 10,
            continuePollTimeout: 5,
            sessionTimeout: 0.6
        )
        coordinator.setRefreshHandler {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .cellular },
            beginCellularWorkflow: { coordinator.begin() },
            beginSegmentedWorkflow: { _ in
                throw AppError.runtime(reason: "must not segment")
            }
        )
        let begin = await runner.run()
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)
        let terminal = await coordinator.continueSession(
            continuation: begin.continuation)
        XCTAssertTrue(terminal.finished, "挂住管线必须超时终局")
        XCTAssertTrue(terminal.cellularEnabled, "终局期望开数据")
        XCTAssertEqual(terminal.state, "interrupted")
        XCTAssertEqual(terminal.successCount, 0)
        XCTAssertEqual(terminal.failureCount, 1)
        XCTAssertFalse(terminal.errorMessage.isEmpty)
        XCTAssertEqual(
            terminal.networkType,
            NetworkEnvironmentKind.cellular.localizedName)
    }
}

// UnifiedRenewalIntentTests.swift — LiveStore 统一续签入口测试
//
// 覆盖 srv 拍板的统一续签分流：Wi-Fi 直刷返回已结束实体、
// 蜂窝返回未结束 + 接续标识并经继续推进到结束（末张纸条带
// 成功 / 失败数）、失败只进实体不抛错、网络不可知诚实结束、
// 开始蜂窝续签隐藏兼容、旧会话存档容缺解码。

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

    // MARK: Wi-Fi 直刷

    func testWiFiReturnsFinishedStepWithCounts() async {
        var cellularBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            refreshAllViaPipeline: {
                RefreshAllResult(results: [
                    self.result("com.example.a", success: true),
                    self.result("com.example.b", success: true),
                ], finishedAt: Date())
            },
            beginCellularWorkflow: {
                cellularBegan = true
                throw AppError.runtime(reason: "must not begin")
            }
        )
        let step = await runner.run()
        XCTAssertTrue(step.finished, "Wi-Fi 一轮即结束")
        XCTAssertTrue(step.cellularEnabled,
                      "C-1：Wi-Fi 终局纸条 cellularEnabled=true，与全系统终局语义一致")
        XCTAssertEqual(step.networkType, NetworkEnvironmentKind.wifi.localizedName)
        XCTAssertEqual(step.successCount, 2)
        XCTAssertEqual(step.failureCount, 0)
        XCTAssertEqual(step.errorMessage, "")
        XCTAssertEqual(step.state, "succeeded")
        XCTAssertFalse(step.continuation.isEmpty, "实体 id 不得为空")
        XCTAssertFalse(cellularBegan, "Wi-Fi 不得点火蜂窝工作流")
    }

    func testWiFiPartialFailureCarriesErrorInEntityWithoutThrowing() async {
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            refreshAllViaPipeline: {
                RefreshAllResult(results: [
                    self.result("com.example.a", success: true),
                    self.result(
                        "com.example.b", success: false, error: "boom"),
                ], finishedAt: Date())
            },
            beginCellularWorkflow: {
                throw AppError.runtime(reason: "must not begin")
            }
        )
        // 不抛错：失败进实体，快捷指令循环不被打断。
        let step = await runner.run()
        XCTAssertTrue(step.finished)
        XCTAssertEqual(step.successCount, 1)
        XCTAssertEqual(step.failureCount, 1)
        XCTAssertTrue(step.errorMessage.contains("boom"))
        XCTAssertEqual(step.state, "failed")
    }

    func testWiFiThrownErrorCarriesErrorInEntity() async {
        var logged: [String] = []
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .wifi },
            refreshAllViaPipeline: {
                throw AppError.runtime(reason: "pipeline down")
            },
            beginCellularWorkflow: {
                throw AppError.runtime(reason: "must not begin")
            },
            logError: { logged.append($0) }
        )
        let step = await runner.run()
        XCTAssertTrue(step.finished)
        XCTAssertTrue(step.cellularEnabled, "C-1：失败终局同样 cellularEnabled=true")
        XCTAssertEqual(step.successCount, 0)
        XCTAssertEqual(step.failureCount, 1, "整批失败记 1")
        XCTAssertTrue(step.errorMessage.contains("pipeline down"))
        XCTAssertEqual(logged.count, 1, "C-3：无法走管线记 error 日志")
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
        var wifiRefreshed = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .cellular },
            refreshAllViaPipeline: {
                wifiRefreshed = true
                return RefreshAllResult(results: [], finishedAt: Date())
            },
            beginCellularWorkflow: { coordinator.begin() }
        )
        let begin = await runner.run()
        XCTAssertFalse(begin.finished, "蜂窝首张纸条未结束")
        XCTAssertTrue(begin.cellularEnabled)
        XCTAssertFalse(begin.continuation.isEmpty, "必须带接续标识")
        XCTAssertEqual(
            begin.networkType,
            NetworkEnvironmentKind.cellular.localizedName)
        XCTAssertFalse(wifiRefreshed, "蜂窝不得走 Wi-Fi 直刷")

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

    func testUnknownNetworkRunsPipelineForHistoryAndNotification() async {
        // C-3：unknown 走管线整批拦截（逐应用写失败历史 +
        // 完成通知由管线负责），纸条按管线汇总出终局。
        var pipelineRan = false
        var cellularBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .unknown },
            refreshAllViaPipeline: {
                pipelineRan = true
                return RefreshAllResult(results: [
                    self.result(
                        "com.example.a", success: false,
                        error: "network unknown"),
                ], finishedAt: Date())
            },
            beginCellularWorkflow: {
                cellularBegan = true
                throw AppError.runtime(reason: "must not begin")
            }
        )
        let step = await runner.run()
        XCTAssertTrue(pipelineRan, "unknown 必须走管线写历史 + 通知")
        XCTAssertFalse(cellularBegan, "unknown 不点火蜂窝工作流")
        XCTAssertTrue(step.finished)
        XCTAssertTrue(step.cellularEnabled, "数据保持开启兜底")
        XCTAssertEqual(
            step.networkType,
            NetworkEnvironmentKind.unknown.localizedName)
        XCTAssertEqual(step.failureCount, 1)
        XCTAssertTrue(step.errorMessage.contains("network unknown"))
    }

    func testUnknownNetworkEmptyPipelineSummaryStillFails() async {
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: { .unknown },
            refreshAllViaPipeline: {
                RefreshAllResult(results: [], finishedAt: Date())
            },
            beginCellularWorkflow: {
                throw AppError.runtime(reason: "must not begin")
            }
        )
        let step = await runner.run()
        XCTAssertTrue(step.finished)
        XCTAssertEqual(step.failureCount, 1, "无应用时 unknown 仍整批失败")
        XCTAssertFalse(step.errorMessage.isEmpty)
        XCTAssertEqual(step.state, "failed")
    }

    func testReprobeFlipToCellularBeginsWorkflowInsteadOfPipeline() async {
        // C-2：首探 Wi-Fi、进管线前复探翻蜂窝 → 改道四步
        // 工作流，不进管线走 TurnOffData 转跳（锁屏）。
        var probeCount = 0
        var pipelineRan = false
        var cellularBegan = false
        let runner = UnifiedRenewalRunner(
            probeNetworkKind: {
                probeCount += 1
                return probeCount == 1 ? .wifi : .cellular
            },
            refreshAllViaPipeline: {
                pipelineRan = true
                return RefreshAllResult(results: [], finishedAt: Date())
            },
            beginCellularWorkflow: {
                cellularBegan = true
                return CellularRenewalStep(
                    continuation: "cell-1", cellularEnabled: true,
                    finished: false, state: "running", taskId: "t",
                    sequence: 0)
            }
        )
        let step = await runner.run()
        XCTAssertTrue(cellularBegan, "复探翻蜂窝应改道四步工作流")
        XCTAssertFalse(pipelineRan, "不得进管线转跳 TurnOffData")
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
}

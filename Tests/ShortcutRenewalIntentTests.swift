// ShortcutRenewalIntentTests.swift — 快捷指令续签改版测试
//
// 覆盖 srv 2026-12-11 形态：开始 Wi-Fi 续签（点火即返回
// 未结束纸条、带接续标识轮询终局）+ 蜂窝 Begin/Continue/
// Finish 纸条循环（97 版形态，纸条字段对齐 97 版）；
// Begin 取齐描述文件落盘、Continue 确认关数据后只注入、
// 宣布开数据、Finish 写历史发通知只一次；每步幂等、
// 陈旧纸条拒绝、孤儿凭落盘批次续跑、旧统一续签存档
// 不兼容收尾、跨入口忙碌不干扰、无进展超时收尾。
// 网络判断交快捷指令：本层不探测、不分流。

import Foundation
import XCTest

@testable import LiveStore

final class ShortcutRenewalIntentTests: XCTestCase {

    private func temporarySessionURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcut-renewal-\(UUID().uuidString).json")
    }

    private func makeCoordinator(
        url: URL? = nil,
        pollTimeout: TimeInterval = 5,
        sessionTimeout: TimeInterval = 360
    ) -> CellularWorkflowCoordinator {
        CellularWorkflowCoordinator(
            sessionFileURL: url ?? temporarySessionURL(),
            continuePollTimeout: pollTimeout,
            sessionTimeout: sessionTimeout
        )
    }

    private func readyBatch() -> PreparedRefreshBatch {
        PreparedRefreshBatch(apps: [
            PreparedAppRefresh(
                bundleIdentifier: "com.example.a",
                displayName: "A",
                profiles: [PreparedProvisioningProfile(
                    bundleIdentifier: "com.example.a",
                    data: Data([0x01]),
                    expirationDate: Date().addingTimeInterval(7 * 24 * 3600)
                )]
            ),
            PreparedAppRefresh(
                bundleIdentifier: "com.example.b",
                displayName: "B",
                profiles: [PreparedProvisioningProfile(
                    bundleIdentifier: "com.example.b",
                    data: Data([0x02]),
                    expirationDate: Date().addingTimeInterval(7 * 24 * 3600)
                )]
            ),
        ])
    }

    private func successSnapshots(
        _ batch: PreparedRefreshBatch
    ) -> [RefreshResultSnapshot] {
        batch.apps.map {
            RefreshResultSnapshot(
                bundleIdentifier: $0.bundleIdentifier,
                isSuccess: true, finishedAt: Date(),
                displayName: $0.displayName
            )
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    /// 等条件成立（后台 Task 点火等调度竞态）：轮询至
    /// 成立或尝试耗尽，耗尽时断言失败，不静默放过。
    private func waitFor(
        _ description: String,
        attempts: Int = 100,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: @Sendable () -> Bool
    ) async {
        for _ in 0..<attempts where !condition() {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), description, file: file, line: line)
    }

    // MARK: 开始 Wi-Fi 续签

    func testWiFiReturnsUnfinishedStepImmediatelyAndPollsToTerminal() async {
        // 整批远超 intent 时限时首张纸条仍立即返回未结束
        // （开启蜂窝=是，Wi-Fi 不开关数据）；带接续标识
        // 重调轮询到终局，计数在通知 / 历史不在纸条。
        let coordinator = makeCoordinator(pollTimeout: 15)
        let runs = Counter()
        let batchFinished = Counter()
        let started = Date()
        let begin = await coordinator.beginWiFi {
            runs.increment()
            try await Task.sleep(nanoseconds: 4_000_000_000)
            batchFinished.increment()
            return RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: true,
                    method: .intentWiFi, finishedAt: Date()),
                RefreshResult(
                    bundleIdentifier: "com.example.b", isSuccess: true,
                    method: .intentWiFi, finishedAt: Date()),
            ], finishedAt: Date())
        }
        // 立即返回的判据是整批未跑完时纸条已返回，不靠
        // 紧墙钟阈值（CI 负载下调度延迟会误杀）。
        XCTAssertEqual(batchFinished.count, 0,
                       "Wi-Fi 首张纸条必须立即返回，不等整批")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3.5,
                          "Wi-Fi 首张纸条必须立即返回，不等整批")
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)
        XCTAssertEqual(begin.state, "running")
        XCTAssertFalse(begin.continuation.isEmpty)
        XCTAssertFalse(coordinator.hasActiveWorkflowSession,
                       "Wi-Fi 会话不算蜂窝会话")

        // 等后台整批真正点火（Task 调度竞态）再验不重复。
        await waitFor("后台整批应已点火") { runs.count == 1 }
        XCTAssertEqual(runs.count, 1, "后台整批应已点火")
        // 不带标识重调：返回现有会话不重复点火。
        let repeated = await coordinator.beginWiFi {
            runs.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertEqual(repeated.continuation, begin.continuation)
        XCTAssertEqual(runs.count, 1, "不得重复点火整批")

        let terminal = await coordinator.beginWiFi(
            continuation: begin.continuation
        ) {
            runs.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "succeeded")
        XCTAssertEqual(runs.count, 1, "轮询不得重新点火")

        // 终局后不带标识调用开启新一轮。
        let next = await coordinator.beginWiFi {
            runs.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertNotEqual(next.continuation, begin.continuation)
        XCTAssertFalse(next.finished)
    }

    func testWiFiFailureTerminalAndStalePoll() async {
        let coordinator = makeCoordinator()
        let begin = await coordinator.beginWiFi {
            RefreshAllResult(results: [
                RefreshResult(
                    bundleIdentifier: "com.example.a", isSuccess: false,
                    method: .intentWiFi, finishedAt: Date(),
                    errorDescription: "boom"),
            ], finishedAt: Date())
        }
        let terminal = await coordinator.beginWiFi(
            continuation: begin.continuation
        ) { RefreshAllResult(results: [], finishedAt: Date()) }
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "failed")
        XCTAssertTrue(terminal.cellularEnabled)

        let stale = await coordinator.beginWiFi(
            continuation: "stale-token"
        ) { RefreshAllResult(results: [], finishedAt: Date()) }
        XCTAssertTrue(stale.finished)
        XCTAssertTrue(stale.cellularEnabled, "陈旧纸条恒要求开数据兜底")
        XCTAssertEqual(stale.state, "interrupted")
    }

    func testWiFiIgnitionWaitBeforeRepeatedBeginDoesNotDoubleFire() async {
        // 点火等待钉住：首张纸条返回时后台整批可能尚未
        // 被调度，先 waitFor 点火再重调 beginWiFi，验返回
        // 现有会话且不重复点火（不靠固定睡眠赌调度）。
        let coordinator = makeCoordinator()
        let runs = Counter()
        let begin = await coordinator.beginWiFi {
            runs.increment()
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertFalse(begin.finished)
        XCTAssertEqual(begin.state, "running")

        await waitFor("Wi-Fi 后台整批应已点火") { runs.count == 1 }
        XCTAssertEqual(runs.count, 1, "Wi-Fi 后台整批应已点火")

        let repeated = await coordinator.beginWiFi {
            runs.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertEqual(repeated.continuation, begin.continuation,
                       "点火后重调应返回现有会话")
        XCTAssertFalse(repeated.finished)
        XCTAssertEqual(runs.count, 1, "不得重复点火整批")

        let terminal = await coordinator.beginWiFi(
            continuation: begin.continuation
        ) {
            runs.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "succeeded")
        XCTAssertEqual(runs.count, 1, "轮询终局不得重新点火")
    }

    // MARK: 蜂窝 Begin/Continue/Finish 循环

    func testCellularLoopAnnouncesOffThenOnThenFinishFinalizesOnce() async {
        let coordinator = makeCoordinator()
        let prepareRuns = Counter()
        let injectRuns = Counter()
        let finalizeRuns = Counter()

        let begin = coordinator.beginCellular {
            prepareRuns.increment()
            return self.readyBatch()
        }
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled, "首张纸条数据保持开启取文件")
        XCTAssertEqual(begin.sequence, 0)
        XCTAssertTrue(coordinator.hasActiveWorkflowSession)

        // 重复 Begin 返回现有会话不重复取文件。
        let repeatedBegin = coordinator.beginCellular {
            prepareRuns.increment()
            return self.readyBatch()
        }
        XCTAssertEqual(repeatedBegin.continuation, begin.continuation)
        // 取文件段是 beginCellular 返回后由后台 Task.detached
        // 点火：首张纸条立即返回时可能尚未调度，立即断言
        // prepareRuns.count == 1 是竞态（CI #194 0≠1，
        // 同 #191 类 Wi-Fi 点火竞态，已用 waitFor 修过）。
        // 先等点火再断言不重复：若重复 Begin 误点火，
        // 计数为 2，条件永不成立，waitFor 照常失败。
        await waitFor("取文件段应已点火") { prepareRuns.count == 1 }
        XCTAssertEqual(prepareRuns.count, 1)

        // Continue 轮询到宣布关数据。
        let offStep = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in
            injectRuns.increment()
            return self.successSnapshots(batch)
        }
        XCTAssertFalse(offStep.finished)
        XCTAssertFalse(offStep.cellularEnabled, "纸条应要求关蜂窝数据")
        XCTAssertEqual(offStep.state, "dataOffRequested")
        XCTAssertEqual(offStep.sequence, 1)
        XCTAssertEqual(injectRuns.count, 0, "宣布关数据前不得注入")

        // Finish 在等关数据时返回 false 保留会话，不强杀。
        let earlyFinish = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { _ in
            finalizeRuns.increment()
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertFalse(earlyFinish)
        XCTAssertEqual(finalizeRuns.count, 0)
        XCTAssertTrue(coordinator.hasActiveSession)

        // 工头关数据后 Continue：调用即确认，只注入，
        // 宣布开数据（未结束）。
        let onStep = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in
            injectRuns.increment()
            return self.successSnapshots(batch)
        }
        XCTAssertFalse(onStep.finished)
        XCTAssertTrue(onStep.cellularEnabled, "纸条应要求开蜂窝数据")
        XCTAssertEqual(onStep.state, "dataOnRequested")
        XCTAssertEqual(onStep.sequence, 2)
        XCTAssertEqual(injectRuns.count, 1)

        // 重复 Continue（未确认开数据前误调会确认——
        // 协议上工头先开数据再 Continue）：此处直接
        // 验证终局与重复终局一致。
        let terminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertTrue(terminal.finished)
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "succeeded")
        let repeatedTerminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertEqual(repeatedTerminal, terminal,
                       "重复 Continue 返回同一真实终局")
        XCTAssertEqual(injectRuns.count, 1, "不得重复注入")

        // Finish 写历史发通知只一次；重复 Finish 幂等。
        let finalize: @Sendable ([RefreshResultSnapshot]) async -> RefreshAllResult = { snapshots in
            finalizeRuns.increment()
            XCTAssertEqual(snapshots.count, 2)
            XCTAssertTrue(snapshots.allSatisfy(\.isSuccess))
            return RefreshAllResult(
                results: snapshots.map {
                    $0.refreshResult(method: .intentCellular)
                },
                finishedAt: Date())
        }
        let finished = await coordinator.finishCellular(
            continuation: begin.continuation, finalize: finalize)
        XCTAssertTrue(finished)
        XCTAssertEqual(finalizeRuns.count, 1)
        XCTAssertFalse(coordinator.hasActiveSession)
        let repeatedFinish = await coordinator.finishCellular(
            continuation: begin.continuation, finalize: finalize)
        XCTAssertTrue(repeatedFinish, "重复 Finish 幂等 true")
        XCTAssertEqual(finalizeRuns.count, 1, "不得重复写历史 / 发通知")
    }

    func testCellularEmptyBatchSkipsDataOff() async {
        // 空名单 / 取文件全失败：不要求关数据，直接宣布
        // 开数据，Finish 仍落盘发通知。
        let coordinator = makeCoordinator()
        let finalizeRuns = Counter()
        let begin = coordinator.beginCellular {
            PreparedRefreshBatch(apps: [
                PreparedAppRefresh(
                    bundleIdentifier: "com.example.a",
                    displayName: "A",
                    fetchErrorMessage: "portal down",
                    fetchFinishedAt: Date()
                ),
            ])
        }
        let step = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in
            XCTFail("无可注入应用不得注入")
            return []
        }
        XCTAssertFalse(step.finished)
        XCTAssertTrue(step.cellularEnabled, "不得要求关数据")
        XCTAssertEqual(step.state, "dataOnRequested")
        let terminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in [] }
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "failed")
        let finished = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { snapshots in
            finalizeRuns.increment()
            XCTAssertEqual(snapshots.count, 1)
            XCTAssertEqual(snapshots.first?.errorMessage, "portal down")
            return RefreshAllResult(
                results: snapshots.map {
                    $0.refreshResult(method: .intentCellular)
                },
                finishedAt: Date())
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(finalizeRuns.count, 1)
    }

    func testCellularTrulyEmptyBatchAnnouncesDataOnBeforeTerminal() async {
        // 真空批（apps 为空）取文件极快：首个 Continue
        // 只宣布开数据（未结束），不得直接终局跳过宣布；
        // 下一个 Continue 才确认恢复返回终局。无论取文件
        // 段先于首个 Continue 完成（即时宣布）还是被其
        // 轮询等到（轮询记账宣布），顺序恒定。
        let coordinator = makeCoordinator()
        let finalizeRuns = Counter()
        let begin = coordinator.beginCellular {
            PreparedRefreshBatch(apps: [])
        }
        XCTAssertFalse(begin.finished)
        XCTAssertTrue(begin.cellularEnabled)

        let announce = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in
            XCTFail("空批不得注入")
            return []
        }
        XCTAssertFalse(announce.finished,
                       "空批首个 Continue 只宣布，不得直接终局")
        XCTAssertTrue(announce.cellularEnabled, "宣布纸条要求开数据")
        XCTAssertEqual(announce.state, "dataOnRequested")
        XCTAssertEqual(announce.sequence, 2)
        XCTAssertTrue(coordinator.hasActiveSession,
                      "宣布后会话未终局，待确认恢复")

        let terminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in [] }
        XCTAssertTrue(terminal.finished,
                      "宣布后的 Continue 才确认恢复终局")
        XCTAssertTrue(terminal.cellularEnabled)
        XCTAssertEqual(terminal.state, "succeeded")
        XCTAssertNotEqual(terminal.state, announce.state,
                          "终局不得再投宣布纸条")

        let repeatedTerminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in [] }
        XCTAssertEqual(repeatedTerminal, terminal,
                       "重复 Continue 返回同一终局，不再宣布")

        let finished = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { snapshots in
            finalizeRuns.increment()
            XCTAssertTrue(snapshots.isEmpty)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(finalizeRuns.count, 1)
        XCTAssertFalse(coordinator.hasActiveSession)
    }

    func testCellularDataOnAnnounceDeliveredExactlyOnce() async {
        // 宣布只投一次（注入完成经轮询记账首投）：纸条
        // 序列恒为关数据宣布 → 开数据宣布 → 终局 → 同一
        // 终局，开数据宣布在序列中只出现一次，注入只跑
        // 一次，后续 Continue 不再回宣布阶段。
        let coordinator = makeCoordinator()
        let injectRuns = Counter()
        let begin = coordinator.beginCellular { self.readyBatch() }

        let offStep = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in
            injectRuns.increment()
            return self.successSnapshots(batch)
        }
        let onStep = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in
            injectRuns.increment()
            return self.successSnapshots(batch)
        }
        let terminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        let repeatedTerminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        let secondRepeatedTerminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }

        let states = [offStep, onStep, terminal,
                      repeatedTerminal, secondRepeatedTerminal]
            .map(\.state)
        XCTAssertEqual(states, [
            "dataOffRequested", "dataOnRequested",
            "succeeded", "succeeded", "succeeded",
        ])
        XCTAssertEqual(states.filter { $0 == "dataOnRequested" }.count, 1,
                       "开数据宣布只投一次")
        XCTAssertFalse(onStep.finished, "宣布纸条未结束")
        XCTAssertTrue(onStep.cellularEnabled)
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(repeatedTerminal, terminal)
        XCTAssertEqual(secondRepeatedTerminal, terminal)
        XCTAssertEqual(injectRuns.count, 1, "不得重复注入")
    }

    func testCellularPrepareFailureGoesToFinishWithoutDataOff() async {
        let coordinator = makeCoordinator()
        let begin = coordinator.beginCellular {
            throw AppError.runtime(reason: "database down")
        }
        let step = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in [] }
        XCTAssertTrue(step.cellularEnabled)
        XCTAssertEqual(step.state, "dataOnRequested")
        // Finish 可直接从宣布开数据收尾（工头无条件开
        // 数据后 Finish，97 版口径），不强求先 Continue。
        let finished = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { snapshots in
            XCTAssertTrue(snapshots.isEmpty)
            return RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertTrue(finished)
    }

    func testFinishWrongParameterWhileRunningDoesNotCancel() async {
        let coordinator = makeCoordinator()
        let begin = coordinator.beginCellular { self.readyBatch() }
        _ = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        // 等关数据阶段传错参（误绑已结束布尔）：不取消。
        let wrong = await coordinator.finishCellular(
            continuation: "否"
        ) { _ in RefreshAllResult(results: [], finishedAt: Date()) }
        XCTAssertFalse(wrong)
        XCTAssertTrue(coordinator.hasActiveSession, "不得误取消进行中批次")
        // 推进到终局后传错参容错收尾（通知不被吞）。
        _ = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        _ = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        let finalizeRuns = Counter()
        let tolerated = await coordinator.finishCellular(
            continuation: "否"
        ) { snapshots in
            finalizeRuns.increment()
            return RefreshAllResult(
                results: snapshots.map {
                    $0.refreshResult(method: .intentCellular)
                },
                finishedAt: Date())
        }
        XCTAssertTrue(tolerated)
        XCTAssertEqual(finalizeRuns.count, 1)
    }

    func testLooksLikeFinishedBoolean() {
        XCTAssertTrue(CellularWorkflowCoordinator
            .looksLikeFinishedBoolean("是"))
        XCTAssertTrue(CellularWorkflowCoordinator
            .looksLikeFinishedBoolean("否"))
        XCTAssertTrue(CellularWorkflowCoordinator
            .looksLikeFinishedBoolean("true"))
        XCTAssertFalse(CellularWorkflowCoordinator
            .looksLikeFinishedBoolean(UUID().uuidString))
    }

    // MARK: 孤儿续跑 / 旧存档 / 跨入口

    func testOrphanInjectResumesFromPersistedBatch() async {
        // 关数据后进程被杀：新协调员凭落盘准备批次注入，
        // 不重取文件（数据正关着）。
        let url = temporarySessionURL()
        let first = makeCoordinator(url: url)
        let begin = first.beginCellular { self.readyBatch() }
        let offStep = await first.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertEqual(offStep.state, "dataOffRequested")

        let second = makeCoordinator(url: url)
        let prepareRuns = Counter()
        _ = prepareRuns
        let onStep = await second.continueCellular(
            continuation: begin.continuation
        ) { batch in
            XCTAssertEqual(batch.apps.count, 2, "凭落盘批次注入")
            return self.successSnapshots(batch)
        }
        XCTAssertEqual(onStep.state, "dataOnRequested")
        XCTAssertTrue(onStep.cellularEnabled)
        let terminal = await second.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertTrue(terminal.finished)
        XCTAssertEqual(terminal.state, "succeeded")
    }

    func testLegacyUnifiedArchiveClosedAsInterrupted() async throws {
        // 旧统一续签存档不兼容：未结束旧会话收尾
        // interrupted 并要求开数据，不冒充推进。
        let url = temporarySessionURL()
        let archive: [String: Any] = [
            "continuation": "legacy-1",
            "taskId": "t",
            "stage": "running",
            "desiredCellularEnabled": false,
            "announcedSequence": 1,
            "finished": false,
            "purpose": "segmented",
            "createdAt": "2026-12-10T00:00:00Z",
            "updatedAt": "2026-12-10T00:00:00Z",
        ]
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let coordinator = makeCoordinator(url: url)
        let step = coordinator.step(forContinuation: "legacy-1")
        XCTAssertEqual(step?.finished, true)
        XCTAssertEqual(step?.cellularEnabled, true)
        XCTAssertEqual(step?.state, "interrupted")
        XCTAssertFalse(coordinator.hasActiveSession)
    }

    func testCrossPurposeBeginDoesNotDisturbActiveSession() async {
        let coordinator = makeCoordinator()
        let cellular = coordinator.beginCellular { self.readyBatch() }
        let wifi = await coordinator.beginWiFi {
            RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertTrue(wifi.finished, "蜂窝进行中 Wi-Fi 入口返回失败纸条")
        XCTAssertEqual(wifi.state, "failed")
        XCTAssertTrue(coordinator.hasActiveWorkflowSession,
                      "蜂窝会话不受干扰")
        // 蜂窝照常推进。
        let offStep = await coordinator.continueCellular(
            continuation: cellular.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertEqual(offStep.state, "dataOffRequested")
    }

    func testHungPrepareExpiresToDataOnRequested() async {
        // 取文件段挂住超总时限：Continue 不空转，转宣布
        // 开数据待 Finish 落盘失败记录。
        let coordinator = makeCoordinator(
            pollTimeout: 10, sessionTimeout: 2)
        let begin = coordinator.beginCellular {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return PreparedRefreshBatch(apps: [])
        }
        let started = Date()
        let step = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { _ in [] }
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        XCTAssertFalse(step.finished)
        XCTAssertTrue(step.cellularEnabled, "超时收尾要求开数据")
        XCTAssertEqual(step.state, "dataOnRequested")
        let finished = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { snapshots in
            RefreshAllResult(
                results: snapshots.map {
                    $0.refreshResult(method: .intentCellular)
                },
                finishedAt: Date())
        }
        XCTAssertTrue(finished)
        XCTAssertFalse(coordinator.hasActiveSession)
    }

    func testUnfinalizedCellularSessionBlocksNewBegin() async {
        // 终局未 Finish（历史 / 通知未落盘）时新 Begin
        // 不得覆盖会话丢落盘：返回原终局纸条，Finish
        // 收尾后才可新起。
        let coordinator = makeCoordinator()
        let begin = coordinator.beginCellular { self.readyBatch() }
        _ = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        _ = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        let terminal = await coordinator.continueCellular(
            continuation: begin.continuation
        ) { batch in self.successSnapshots(batch) }
        XCTAssertTrue(terminal.finished)
        let blocked = coordinator.beginCellular { self.readyBatch() }
        XCTAssertEqual(blocked.continuation, begin.continuation,
                       "未 Finish 前不得新起覆盖会话")
        XCTAssertTrue(blocked.finished)
        let wifiBlocked = await coordinator.beginWiFi {
            RefreshAllResult(results: [], finishedAt: Date())
        }
        XCTAssertEqual(wifiBlocked.state, "failed")
        let finished = await coordinator.finishCellular(
            continuation: begin.continuation
        ) { snapshots in
            RefreshAllResult(
                results: snapshots.map {
                    $0.refreshResult(method: .intentCellular)
                },
                finishedAt: Date())
        }
        XCTAssertTrue(finished)
        let next = coordinator.beginCellular { self.readyBatch() }
        XCTAssertNotEqual(next.continuation, begin.continuation)
        XCTAssertFalse(next.finished)
    }

    // MARK: Intent 层

    func testUnwiredIntentsReturnFallbackStepWithoutThrowing() async throws {
        AutomationIntentServices.register(
            refreshService: nil, coordinator: nil,
            installationService: nil, toggler: nil
        )
        let wifiResult = try await BeginWiFiRenewalIntent().perform()
        let wifi = try XCTUnwrap(wifiResult.value)
        XCTAssertTrue(wifi.finished)
        XCTAssertTrue(wifi.cellularEnabled)
        let beginResult = try await BeginCellularRenewalIntent().perform()
        let begin = try XCTUnwrap(beginResult.value)
        XCTAssertTrue(begin.finished)
        var continueIntent = ContinueCellularRenewalIntent()
        continueIntent.continuation = "x"
        let continuedResult = try await continueIntent.perform()
        let continued = try XCTUnwrap(continuedResult.value)
        XCTAssertTrue(continued.finished)
        var finishIntent = FinishCellularRenewalIntent()
        finishIntent.continuation = "x"
        let finished = try await finishIntent.perform()
        XCTAssertEqual(finished.value, false)
    }

    func testStepEntityCarries97Fields() {
        let entity = CellularRenewalStepEntity(step: CellularRenewalStep(
            continuation: "c-1", cellularEnabled: false,
            finished: false, state: "dataOffRequested",
            taskId: "t-1", sequence: 1
        ))
        XCTAssertEqual(entity.id, "c-1")
        XCTAssertEqual(entity.continuation, "c-1")
        XCTAssertFalse(entity.cellularEnabled)
        XCTAssertFalse(entity.finished)
        XCTAssertEqual(entity.state, "dataOffRequested")
        XCTAssertEqual(entity.taskId, "t-1")
        XCTAssertEqual(entity.sequence, 1)
    }
}

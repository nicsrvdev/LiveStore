// LegacyIntentTests.swift — LiveStore Phase 7 Wave 5b（P3）测试
//
// 覆盖 Legacy intent handler 的 confirm/handle 语义：confirm
// 抢跑启动刷新、结果在 confirm/handle 之间结束时排队交付、
// confirm 8 秒 / handle 7 秒超时按回环就绪给暂定结论、部分
// 失败与抛错如实回 failure；以及 ViewApp 参数解析、confirm/
// handle、动态枚举与 handler 分发。刷新服务/回环/调度/挂起
// 均为注入替身，只测编排语义，不冒充真实刷新。

import Foundation
import Intents
import XCTest

@testable import LiveStore

// MARK: - 替身

/// 可控刷新替身：调用后挂起，直到测试放行结果或错误。
private final class RefreshGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation:
        CheckedContinuation<RefreshAllResult, Error>?
    private var _callCount = 0

    var callCount: Int { lock.withLock { _callCount } }
    var isWaiting: Bool { lock.withLock { continuation != nil } }

    func run() async throws -> RefreshAllResult {
        lock.withLock { _callCount += 1 }
        return try await withCheckedThrowingContinuation { cont in
            lock.withLock { continuation = cont }
        }
    }

    func release(_ summary: RefreshAllResult) {
        let cont = lock.withLock { () -> CheckedContinuation<
            RefreshAllResult, Error
        >? in
            defer { continuation = nil }
            return continuation
        }
        cont?.resume(returning: summary)
    }

    func release(error: Error) {
        let cont = lock.withLock { () -> CheckedContinuation<
            RefreshAllResult, Error
        >? in
            defer { continuation = nil }
            return continuation
        }
        cont?.resume(throwing: error)
    }
}

/// 手动触发的调度替身：记录 (延迟, 闭包)，按延迟触发。
private final class FakeScheduler: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(TimeInterval, @Sendable () -> Void)] = []

    var delays: [TimeInterval] { lock.withLock { entries.map(\.0) } }

    func schedule(
        _ delay: TimeInterval,
        _ work: @escaping @Sendable () -> Void
    ) {
        lock.withLock { entries.append((delay, work)) }
    }

    /// 触发第一个指定延迟的计时（触发后移除）。
    func fire(delay: TimeInterval) {
        let work = lock.withLock { () -> (@Sendable () -> Void)? in
            guard let index = entries.firstIndex(
                where: { $0.0 == delay }
            ) else { return nil }
            return entries.remove(at: index).1
        }
        work?()
    }
}

/// 线程安全计数器（挂起请求次数等）。
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.withLock { _value } }
    func increment() { lock.withLock { _value += 1 } }
}

/// RefreshAll 回调记录器。
private final class RefreshResponseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _responses: [RefreshAllIntentResponse] = []
    var responses: [RefreshAllIntentResponse] {
        lock.withLock { _responses }
    }
    var codes: [RefreshAllIntentResponseCode] {
        responses.map(\.code)
    }
    func record(_ response: RefreshAllIntentResponse) {
        lock.withLock { _responses.append(response) }
    }
}

/// ViewApp 回调记录器。
private final class ViewAppResponseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _codes: [ViewAppIntentResponseCode] = []
    var codes: [ViewAppIntentResponseCode] { lock.withLock { _codes } }
    func record(_ response: ViewAppIntentResponse) {
        lock.withLock { _codes.append(response.code) }
    }
}

final class LegacyIntentTests: XCTestCase {

    // MARK: - 工具

    private func waitUntil(
        _ condition: @escaping () -> Bool
    ) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func summary(
        successes: Int = 1,
        failureReason: String? = nil
    ) -> RefreshAllResult {
        var results = (0..<successes).map { index in
            RefreshResult(
                bundleIdentifier: "com.example.ok\(index)",
                isSuccess: true,
                method: .intentWiFi,
                finishedAt: Date()
            )
        }
        if let failureReason {
            results.append(
                RefreshResult(
                    bundleIdentifier: "com.example.bad",
                    isSuccess: false,
                    method: .intentWiFi,
                    finishedAt: Date(),
                    errorDescription: failureReason
                )
            )
        }
        return RefreshAllResult(results: results, finishedAt: Date())
    }

    private func makeRefreshHandler(
        gate: RefreshGate,
        scheduler: FakeScheduler,
        loopbackReady: Bool = true,
        suspendCounter: Counter = Counter()
    ) -> LegacyRefreshAllIntentHandler {
        LegacyRefreshAllIntentHandler(
            refreshAll: { try await gate.run() },
            isLoopbackReady: { loopbackReady },
            schedule: { delay, work in
                scheduler.schedule(delay, work)
            },
            suspendApp: { suspendCounter.increment() }
        )
    }

    // MARK: - RefreshAll confirm/handle

    /// 抢跑：confirm 阶段就启动刷新并回 ready，handle 等到
    /// 真实结果后交付 success。
    /// 生成的 ViewAppIntent 无参数构造器：建空 intent 后设 app 属性。
    private func makeViewAppIntent(
        identifier: String?, display: String = "Example"
    ) -> ViewAppIntent {
        let intent = ViewAppIntent()
        if let identifier {
            intent.app = LiveStoreInstalledApp(
                identifier: identifier, display: display
            )
        }
        return intent
    }

    func testConfirmStartsRefreshEarlyAndHandleDeliversSuccess()
        async
    {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler
        )
        let intent = RefreshAllIntent()
        let confirmRecorder = RefreshResponseRecorder()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) {
            confirmRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        await waitUntil { confirmRecorder.codes == [.ready] }
        // 刷新已在 confirm 阶段启动（抢跑），且尚未结束。
        XCTAssertEqual(gate.callCount, 1)
        XCTAssertEqual(confirmRecorder.codes, [.ready])
        XCTAssertEqual(scheduler.delays, [8.0])

        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        XCTAssertEqual(scheduler.delays, [8.0, 7.0])
        XCTAssertTrue(handleRecorder.codes.isEmpty)

        gate.release(summary())
        await waitUntil { handleRecorder.codes == [.success] }
        XCTAssertEqual(handleRecorder.codes, [.success])
        XCTAssertEqual(confirmRecorder.codes, [.ready])
    }

    /// 刷新在 confirm 与 handle 之间结束：结果排队，handle
    /// 一进来立即交付，并请求挂起。
    func testResultQueuedBetweenConfirmAndHandle() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let suspendCounter = Counter()
        let handler = makeRefreshHandler(
            gate: gate,
            scheduler: scheduler,
            suspendCounter: suspendCounter
        )
        let intent = RefreshAllIntent()
        let confirmRecorder = RefreshResponseRecorder()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) {
            confirmRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        gate.release(summary())
        await waitUntil { suspendCounter.value >= 1 }

        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        XCTAssertEqual(handleRecorder.codes, [.success])
        XCTAssertEqual(confirmRecorder.codes, [.ready])
    }

    /// 部分失败：整体 failure，描述取第一个失败原因。
    func testPartialFailureDeliversFailureWithReason() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        gate.release(
            summary(successes: 2, failureReason: "描述文件获取失败")
        )
        await waitUntil { handleRecorder.codes == [.failure] }
        XCTAssertEqual(handleRecorder.codes, [.failure])
        XCTAssertEqual(
            handleRecorder.responses.first?.localizedDescription,
            "描述文件获取失败"
        )
    }

    /// 刷新抛错（服务未接线/基础设施失败）：failure 带描述，
    /// 不冒充成功。
    func testRefreshThrowDeliversFailure() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        gate.release(
            error: AppError.runtime(reason: "刷新服务尚未接线。")
        )
        await waitUntil { handleRecorder.codes == [.failure] }
        XCTAssertEqual(handleRecorder.codes, [.failure])
        let description =
            handleRecorder.responses.first?.localizedDescription ?? ""
        XCTAssertTrue(description.contains("刷新服务尚未接线"))
    }

    /// 无已安装应用（0/0）：success（base noInstalledApps 分支）。
    func testEmptySummaryIsSuccess() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        gate.release(summary(successes: 0))
        await waitUntil { handleRecorder.codes == [.success] }
        XCTAssertEqual(handleRecorder.codes, [.success])
    }

    // MARK: - RefreshAll 超时暂定结论

    /// confirm 8 秒超时：回环就绪给暂定 success 排队，handle
    /// 立即交付；之后真实结果（失败）不再二次回调，confirm
    /// 回调也只发生一次。
    func testConfirmDeadlineQueuesLoopbackVerdict() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler, loopbackReady: true
        )
        let intent = RefreshAllIntent()
        let confirmRecorder = RefreshResponseRecorder()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) {
            confirmRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        await waitUntil { confirmRecorder.codes == [.ready] }

        scheduler.fire(delay: 8.0)
        // 给暂定结论的异步回环判定留出完成时间。
        try? await Task.sleep(nanoseconds: 100_000_000)

        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { handleRecorder.codes == [.success] }
        XCTAssertEqual(handleRecorder.codes, [.success])
        XCTAssertEqual(confirmRecorder.codes, [.ready])

        // 真实结果随后失败：已交付暂定结论，不再二次回调。
        gate.release(summary(failureReason: "注入失败"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(handleRecorder.codes, [.success])
        XCTAssertEqual(confirmRecorder.codes, [.ready])
    }

    /// confirm 超时且回环未就绪：暂定结论为 failure。
    func testConfirmDeadlineFailureWhenLoopbackNotReady() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler, loopbackReady: false
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        await waitUntil { gate.isWaiting }
        scheduler.fire(delay: 8.0)
        try? await Task.sleep(nanoseconds: 100_000_000)

        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { handleRecorder.codes == [.failure] }
        XCTAssertEqual(handleRecorder.codes, [.failure])

        gate.release(summary())
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(handleRecorder.codes, [.failure])
    }

    /// handle 7 秒超时：刷新仍在跑时按回环就绪交付暂定
    /// success，真实结果不再二次回调。
    func testHandleDeadlineDeliversLoopbackVerdict() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler, loopbackReady: true
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        XCTAssertTrue(handleRecorder.codes.isEmpty)

        scheduler.fire(delay: 7.0)
        await waitUntil { handleRecorder.codes == [.success] }
        XCTAssertEqual(handleRecorder.codes, [.success])

        gate.release(summary(failureReason: "注入失败"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(handleRecorder.codes, [.success])
    }

    /// 超时计时在刷新已结束后触发：不覆盖真实结果、不二次回调。
    func testDeadlineAfterFinishDoesNotOverrideResult() async {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let handler = makeRefreshHandler(
            gate: gate, scheduler: scheduler, loopbackReady: false
        )
        let intent = RefreshAllIntent()
        let handleRecorder = RefreshResponseRecorder()

        handler.confirm(intent: intent) { _ in }
        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { gate.isWaiting }
        gate.release(summary())
        await waitUntil { handleRecorder.codes == [.success] }

        scheduler.fire(delay: 8.0)
        scheduler.fire(delay: 7.0)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(handleRecorder.codes, [.success])
    }

    // MARK: - ViewApp 参数解析

    func testViewAppParameterParsing() {
        XCTAssertNil(
            LegacyViewAppIntentHandler.parseBundleIdentifier(nil)
        )
        XCTAssertNil(
            LegacyViewAppIntentHandler.parseBundleIdentifier("")
        )
        XCTAssertNil(
            LegacyViewAppIntentHandler.parseBundleIdentifier("  \n ")
        )
        XCTAssertEqual(
            LegacyViewAppIntentHandler.parseBundleIdentifier(
                " com.example.app "
            ),
            "com.example.app"
        )

        let noApp = makeViewAppIntent(identifier: nil)
        XCTAssertNil(
            LegacyViewAppIntentHandler.parseBundleIdentifier(
                from: noApp
            )
        )
        let withApp = makeViewAppIntent(
            identifier: "com.example.app", display: "Example"
        )
        XCTAssertEqual(
            LegacyViewAppIntentHandler.parseBundleIdentifier(
                from: withApp
            ),
            "com.example.app"
        )
    }

    // MARK: - ViewApp confirm/handle/枚举

    func testViewAppConfirmAndHandle() async {
        let opened = Counter()
        let handler = LegacyViewAppIntentHandler(
            installedApps: { [] },
            openApp: { bundleID in
                opened.increment()
                return bundleID == "com.example.app"
            }
        )
        let intent = makeViewAppIntent(
            identifier: "com.example.app", display: "Example"
        )
        let confirmRecorder = ViewAppResponseRecorder()
        let handleRecorder = ViewAppResponseRecorder()

        handler.confirm(intent: intent) {
            confirmRecorder.record($0)
        }
        XCTAssertEqual(confirmRecorder.codes, [.ready])

        handler.handle(intent: intent) {
            handleRecorder.record($0)
        }
        await waitUntil { handleRecorder.codes == [.success] }
        XCTAssertEqual(handleRecorder.codes, [.success])
        XCTAssertEqual(opened.value, 1)
    }

    func testViewAppHandleFailurePaths() async {
        let opened = Counter()
        let handler = LegacyViewAppIntentHandler(
            installedApps: { [] },
            openApp: { _ in
                opened.increment()
                return false
            }
        )

        // 打开回调返回 false：failure。
        let intent = makeViewAppIntent(
            identifier: "com.example.missing", display: "Missing"
        )
        let recorder = ViewAppResponseRecorder()
        handler.handle(intent: intent) { recorder.record($0) }
        await waitUntil { recorder.codes == [.failure] }
        XCTAssertEqual(recorder.codes, [.failure])
        XCTAssertEqual(opened.value, 1)

        // 无参数：confirm 与 handle 均 failure，且不调用打开回调。
        let empty = makeViewAppIntent(identifier: nil)
        let confirmRecorder = ViewAppResponseRecorder()
        let handleRecorder = ViewAppResponseRecorder()
        handler.confirm(intent: empty) {
            confirmRecorder.record($0)
        }
        handler.handle(intent: empty) {
            handleRecorder.record($0)
        }
        XCTAssertEqual(confirmRecorder.codes, [.failure])
        XCTAssertEqual(handleRecorder.codes, [.failure])
        XCTAssertEqual(opened.value, 1)
    }

    func testViewAppOptionsCollection() async {
        let handler = LegacyViewAppIntentHandler(
            installedApps: {
                [
                    LegacyIntentAppOption(
                        identifier: "com.example.a",
                        displayName: "Alpha"
                    ),
                    LegacyIntentAppOption(
                        identifier: "com.example.b",
                        displayName: "Beta"
                    ),
                ]
            },
            openApp: { _ in true }
        )
        let result = await withCheckedContinuation {
            (cont: CheckedContinuation<
                (INObjectCollection<LiveStoreInstalledApp>?, Error?),
                Never
            >) in
            handler.provideAppOptionsCollection(
                for: makeViewAppIntent(identifier: nil)
            ) { collection, error in
                cont.resume(returning: (collection, error))
            }
        }
        XCTAssertNil(result.1)
        let items = result.0?.allItems ?? []
        XCTAssertEqual(
            items.compactMap { $0.identifier }, ["com.example.a", "com.example.b"]
        )
        XCTAssertEqual(
            items.map { $0.displayString }, ["Alpha", "Beta"]
        )
    }

    func testViewAppOptionsCollectionError() async {
        let handler = LegacyViewAppIntentHandler(
            installedApps: {
                throw AppError.runtime(reason: "数据库尚未接线。")
            },
            openApp: { _ in true }
        )
        let result = await withCheckedContinuation {
            (cont: CheckedContinuation<
                (INObjectCollection<LiveStoreInstalledApp>?, Error?),
                Never
            >) in
            handler.provideAppOptionsCollection(
                for: makeViewAppIntent(identifier: nil)
            ) { collection, error in
                cont.resume(returning: (collection, error))
            }
        }
        XCTAssertNil(result.0)
        XCTAssertNotNil(result.1)
    }

    // MARK: - 分发

    func testHandlerDispatch() {
        let gate = RefreshGate()
        let scheduler = FakeScheduler()
        let refresh = makeRefreshHandler(
            gate: gate, scheduler: scheduler
        )
        let viewApp = LegacyViewAppIntentHandler(
            installedApps: { [] },
            openApp: { _ in true }
        )
        let handlers = LegacyIntentHandlers(
            refreshAll: refresh, viewApp: viewApp
        )
        XCTAssertTrue(
            (handlers.handler(for: RefreshAllIntent())
                as? LegacyRefreshAllIntentHandler) === refresh
        )
        XCTAssertTrue(
            (handlers.handler(for: makeViewAppIntent(identifier: nil))
                as? LegacyViewAppIntentHandler) === viewApp
        )
        XCTAssertNil(handlers.handler(for: INIntent()))
    }
}

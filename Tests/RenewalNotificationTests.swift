// RenewalNotificationTests.swift — LiveStore Phase 5 Wave 3 测试
//
// 覆盖续签通知决策（开关/方式）与内容拼装。真实投递与点按路由
// 待真机验收（Phase 8）。

import Foundation
import UserNotifications
import XCTest

@testable import LiveStore

final class RenewalNotificationTests: XCTestCase {

    private func summary(success: Int, failure: Int) -> RefreshAllResult {
        var results: [RefreshResult] = []
        for index in 0..<success {
            results.append(RefreshResult(
                bundleIdentifier: "com.example.ok\(index)", isSuccess: true,
                method: .intentCellular, finishedAt: Date()
            ))
        }
        for index in 0..<failure {
            results.append(RefreshResult(
                bundleIdentifier: "com.example.bad\(index)", isSuccess: false,
                method: .intentCellular, finishedAt: Date(),
                errorDescription: "回环端点不可达"
            ))
        }
        return RefreshAllResult(results: results, finishedAt: Date())
    }

    func testShouldNotifyMatrix() {
        XCTAssertTrue(RenewalNotificationService.shouldNotifyCompletion(
            enabled: true, mode: .all, summary: summary(success: 2, failure: 0)))
        XCTAssertTrue(RenewalNotificationService.shouldNotifyCompletion(
            enabled: true, mode: .all, summary: summary(success: 1, failure: 1)))
        XCTAssertFalse(RenewalNotificationService.shouldNotifyCompletion(
            enabled: true, mode: .failuresOnly, summary: summary(success: 2, failure: 0)))
        XCTAssertTrue(RenewalNotificationService.shouldNotifyCompletion(
            enabled: true, mode: .failuresOnly, summary: summary(success: 1, failure: 1)))
        XCTAssertFalse(RenewalNotificationService.shouldNotifyCompletion(
            enabled: false, mode: .all, summary: summary(success: 1, failure: 1)))
        XCTAssertFalse(RenewalNotificationService.shouldNotifyCompletion(
            enabled: true, mode: .all, summary: summary(success: 0, failure: 0)))
    }

    func testCompletionContent() {
        let success = RenewalNotificationService.completionContent(
            summary: summary(success: 3, failure: 0))
        XCTAssertFalse(success.title.isEmpty)
        XCTAssertTrue(success.body.contains("3"))

        let failure = RenewalNotificationService.completionContent(
            summary: summary(success: 1, failure: 2))
        XCTAssertTrue(failure.body.contains("1"))
        XCTAssertTrue(failure.body.contains("2"))
        XCTAssertTrue(failure.body.contains("回环端点不可达"))
    }

    func testTruncatedReason() {
        XCTAssertEqual(RenewalNotificationService.truncatedReason("短"), "短")
        let long = String(repeating: "长", count: 200)
        let truncated = RenewalNotificationService.truncatedReason(long)
        XCTAssertEqual(truncated.count, 121)
        XCTAssertTrue(truncated.hasSuffix("…"))
    }

    func testShouldRequestAuthorizationMatrix() {
        // 仅开关开 + 未决定才请求（系统弹窗一次）。
        XCTAssertTrue(RenewalNotificationService.shouldRequestAuthorization(
            enabled: true, authorizationStatus: .notDetermined))
        // 已拒绝不反复弹窗；已授权无需再请；开关关不请。
        XCTAssertFalse(RenewalNotificationService.shouldRequestAuthorization(
            enabled: true, authorizationStatus: .denied))
        XCTAssertFalse(RenewalNotificationService.shouldRequestAuthorization(
            enabled: true, authorizationStatus: .authorized))
        XCTAssertFalse(RenewalNotificationService.shouldRequestAuthorization(
            enabled: false, authorizationStatus: .notDetermined))
    }

    func testShouldNotifyInstallMatrix() {
        XCTAssertTrue(RenewalNotificationService.shouldNotifyInstall(
            enabled: true, mode: .all, isSuccess: true))
        XCTAssertTrue(RenewalNotificationService.shouldNotifyInstall(
            enabled: true, mode: .all, isSuccess: false))
        XCTAssertFalse(RenewalNotificationService.shouldNotifyInstall(
            enabled: true, mode: .failuresOnly, isSuccess: true))
        // 失败必达：failuresOnly 不吞失败。
        XCTAssertTrue(RenewalNotificationService.shouldNotifyInstall(
            enabled: true, mode: .failuresOnly, isSuccess: false))
        XCTAssertFalse(RenewalNotificationService.shouldNotifyInstall(
            enabled: false, mode: .all, isSuccess: false))
    }

    /// 系统 completion handler 必须在主线程调用（1.0 (18)
    /// 真机 async 代理桥接在协作线程池调用 UIKit completion
    /// 抛 "Call must be made on main thread" 的回归守卫）：
    /// 后台线程调用时切主线程执行。
    func testRunOnMainThreadFromBackground() {
        let done = expectation(description: "work runs on main thread")
        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertFalse(Thread.isMainThread)
            RenewalNotificationService.runOnMainThread {
                XCTAssertTrue(Thread.isMainThread)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5)
    }

    /// 已在主线程时同步执行，不引入异步延迟（willPresent
    /// 展示时序不变）。
    @MainActor
    func testRunOnMainThreadSynchronousOnMain() {
        var ran = false
        RenewalNotificationService.runOnMainThread { ran = true }
        XCTAssertTrue(ran)
    }

    func testInstallContent() {
        let success = RenewalNotificationService.installContent(
            appName: "ExampleApp", errorMessage: nil)
        XCTAssertFalse(success.title.isEmpty)
        XCTAssertTrue(success.body.contains("ExampleApp"))
        let failure = RenewalNotificationService.installContent(
            appName: "ExampleApp", errorMessage: "签名失败")
        XCTAssertTrue(failure.body.contains("ExampleApp"))
        XCTAssertTrue(failure.body.contains("签名失败"))
    }
}

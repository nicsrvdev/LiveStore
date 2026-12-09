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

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

    /// srv 2026-12-10 19:42：正文只有一行概况（网络环境 +
    /// 成功数，有失败才附失败数），不带逐应用详情、Bundle ID、
    /// 失败原因与到期时间；详情点通知进刷新记录页看。
    func testCompletionContent() {
        let success = RenewalNotificationService.completionContent(
            summary: summary(success: 3, failure: 0))
        XCTAssertFalse(success.title.isEmpty)
        // 全成功：标题只报状态，全文不出现失败字样、不写失败 0。
        XCTAssertFalse(success.title.contains("失败"))
        XCTAssertFalse(success.title.lowercased().contains("failed"))
        XCTAssertFalse(success.body.contains("失败"))
        XCTAssertFalse(success.body.lowercased().contains("failed"))
        // 正文单行：网络环境（蜂窝）+ 成功数 3，无逐应用行。
        XCTAssertFalse(success.body.contains("\n"))
        XCTAssertTrue(
            success.body.contains("蜂窝")
                || success.body.contains("Cellular"))
        XCTAssertTrue(
            success.body.contains("成功")
                || success.body.contains("succeeded"))
        XCTAssertTrue(success.body.contains("3"))
        XCTAssertFalse(success.body.contains("com.example"))
        XCTAssertFalse(success.body.contains("✓"))

        let failure = RenewalNotificationService.completionContent(
            summary: summary(success: 1, failure: 2))
        // 部分失败：单行同时报成功数 1 与失败数 2，
        // 不带逐应用失败行与原因。
        XCTAssertFalse(failure.body.contains("\n"))
        XCTAssertTrue(failure.body.contains("1"))
        XCTAssertTrue(failure.body.contains("2"))
        XCTAssertTrue(
            failure.body.contains("成功")
                || failure.body.contains("succeeded"))
        XCTAssertTrue(
            failure.body.contains("失败")
                || failure.body.contains("failed"))
        XCTAssertFalse(failure.body.contains("com.example"))
        XCTAssertFalse(failure.body.contains("回环端点不可达"))
        XCTAssertFalse(failure.body.contains("✗"))
    }

    /// 全失败：标题报失败、正文单行报网络环境 + 成功 0 / 失败 2。
    func testCompletionContentAllFailed() {
        let content = RenewalNotificationService.completionContent(
            summary: summary(success: 0, failure: 2),
            method: .intentWiFi)
        XCTAssertTrue(
            content.title.contains("失败")
                || content.title.lowercased().contains("failed"))
        XCTAssertFalse(content.body.contains("\n"))
        // 正文报 Wi-Fi（zh/en 均含 Wi-Fi 字样）与成功 0 / 失败 2。
        XCTAssertTrue(content.body.contains("Wi-Fi"))
        XCTAssertTrue(content.body.contains("0"))
        XCTAssertTrue(content.body.contains("2"))
        XCTAssertTrue(
            content.body.contains("失败")
                || content.body.contains("failed"))
        XCTAssertFalse(content.body.contains("✓"))
        XCTAssertFalse(content.body.contains("✗"))
    }

    /// 概况行口径（srv 2026-12-10 15:11 首行概况 +
    /// 19:42 只留概况）：方式只出现一次、无失败字样、
    /// 应用再多也仍是单行计数。
    func testCompletionOverviewFirstLine() {
        let content = RenewalNotificationService.completionContent(
            summary: summary(success: 15, failure: 0),
            method: .intentWiFi)
        XCTAssertFalse(content.body.contains("\n"))
        XCTAssertTrue(content.body.contains("Wi-Fi"))
        XCTAssertTrue(content.body.contains("15"))
        XCTAssertFalse(content.body.contains("失败"))
        XCTAssertFalse(content.body.lowercased().contains("failed"))
        XCTAssertEqual(
            content.body.components(separatedBy: "Wi-Fi").count - 1, 1)
    }

    /// 显示名 / 到期时刻 / 失败原因都不进通知（19:42）：
    /// 结果带齐详情字段时正文仍只有计数概况。
    func testCompletionContentOmitsPerAppDetailAndExpiry() {
        let finished = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = finished.addingTimeInterval(7 * 86_400)
        let results: [RefreshResult] = [
            RefreshResult(
                bundleIdentifier: "com.example.a", isSuccess: true,
                method: .intentCellular, finishedAt: finished,
                daysRemaining: 7, displayName: "LiveStore",
                expirationDate: expiry),
            RefreshResult(
                bundleIdentifier: "com.example.c", isSuccess: false,
                method: .intentCellular, finishedAt: finished,
                errorDescription: "签名失败", displayName: "AppC"),
        ]
        let content = RenewalNotificationService.completionContent(
            summary: RefreshAllResult(results: results, finishedAt: finished),
            method: .intentCellular)
        XCTAssertFalse(content.body.contains("\n"))
        XCTAssertFalse(content.body.contains("LiveStore"))
        XCTAssertFalse(content.body.contains("AppC"))
        XCTAssertFalse(content.body.contains("签名失败"))
        XCTAssertFalse(content.body.contains("com.example"))
        XCTAssertTrue(content.body.contains("1"))
    }

    /// 续签完成通知点按直达刷新记录页；安装 / 到期警告
    /// 仍到我的应用页。
    func testNotificationTapDeepLinks() {
        XCTAssertEqual(
            RenewalNotificationService.historyDeepLink,
            "livestore://history")
        XCTAssertEqual(
            RenewalNotificationService.tapDeepLink, "livestore://apps")
    }

    /// 方式映射：每种方式有可读标签（非原始值），
    /// Wi-Fi / 蜂窝 / 应用内 / 自动 / 后台互不相同。
    func testMethodLabelMapping() {
        let labels = RefreshMethod.allCases.map {
            RenewalNotificationService.methodLabel($0)
        }
        for (method, label) in zip(RefreshMethod.allCases, labels) {
            XCTAssertFalse(label.isEmpty)
            XCTAssertNotEqual(label, method.rawValue)
        }
        let wifi = RenewalNotificationService.methodLabel(.intentWiFi)
        let cellular = RenewalNotificationService.methodLabel(.intentCellular)
        XCTAssertTrue(wifi.contains("Wi-Fi"))
        XCTAssertTrue(
            cellular.contains("Cellular") || cellular.contains("蜂窝"))
        let distinct: Set<String> = [
            wifi, cellular,
            RenewalNotificationService.methodLabel(.inAppManual),
            RenewalNotificationService.methodLabel(.autoRefresh),
            RenewalNotificationService.methodLabel(.background),
        ]
        XCTAssertEqual(distinct.count, 5)
    }

    /// 到期警告：标题带剩余小时口径，正文带确切到期时刻。
    func testExpiryContent() {
        let expiry = Date(timeIntervalSince1970: 1_700_000_000)
        let day = RenewalNotificationService.expiryContent(
            nextExpiry: expiry, milestoneHours: 24)
        XCTAssertTrue(day.title.contains("24"))
        XCTAssertTrue(day.body.contains("24"))
        let six = RenewalNotificationService.expiryContent(
            nextExpiry: expiry, milestoneHours: 6)
        XCTAssertTrue(six.title.contains("6"))
        XCTAssertTrue(six.body.contains("6"))
        XCTAssertNotEqual(day.title, six.title)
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
            appName: "ExampleApp", version: "1.2.3 (45)",
            errorMessage: nil)
        // 标题带应用名，正文带版本与完成时间行。
        XCTAssertTrue(success.title.contains("ExampleApp"))
        XCTAssertTrue(success.body.contains("ExampleApp 1.2.3 (45)"))
        XCTAssertEqual(success.body.components(separatedBy: "\n").count, 2)
        let failure = RenewalNotificationService.installContent(
            appName: "ExampleApp", version: "1.2.3",
            errorMessage: "签名失败\n请重试")
        XCTAssertTrue(failure.title.contains("ExampleApp"))
        XCTAssertTrue(failure.body.contains("ExampleApp 1.2.3"))
        // 原因可读化折叠为一行。
        XCTAssertTrue(failure.body.contains("签名失败 请重试"))
        XCTAssertEqual(failure.body.components(separatedBy: "\n").count, 3)
        // 版本未知只报应用名，不编造版本号。
        let noVersion = RenewalNotificationService.installContent(
            appName: "ExampleApp", errorMessage: nil)
        XCTAssertTrue(noVersion.body.contains("ExampleApp"))
        XCTAssertFalse(noVersion.body.contains("1.2.3"))
    }

    /// D8：到期警告按描述文件过期日调度（约 7 天），
    /// 不是证书到期日（约 1 年）：取最早未过期 profile，
    /// 排过期前 24 h / 6 h 两档。
    func testExpiryWarningPlanUsesProfileExpiration() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let soon = ProfileExpiryWarningTarget(
            bundleIdentifier: "com.example.soon",
            profileExpirationDate: now.addingTimeInterval(3 * day))
        let later = ProfileExpiryWarningTarget(
            bundleIdentifier: "com.example.later",
            profileExpirationDate: now.addingTimeInterval(day * 6))
        let expired = ProfileExpiryWarningTarget(
            bundleIdentifier: "com.example.expired",
            profileExpirationDate: now.addingTimeInterval(-day))
        let plan = RenewalNotificationService.expiryWarningPlan(
            targets: [later, expired, soon], now: now)
        XCTAssertEqual(plan.map(\.milestoneHours), [24, 6])
        XCTAssertEqual(
            plan.map(\.target.bundleIdentifier),
            ["com.example.soon", "com.example.soon"])
        XCTAssertEqual(
            plan[0].fireDate,
            soon.profileExpirationDate.addingTimeInterval(-86_400))
        XCTAssertEqual(
            plan[1].fireDate,
            soon.profileExpirationDate.addingTimeInterval(-21_600))
    }

    /// D8：无未过期 profile 目标时计划为空（诚实降级，
    /// 不拿证书日期顶替）；已过触发时刻的档位不补排。
    func testExpiryWarningPlanEmptyAndPastMilestones() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        XCTAssertTrue(RenewalNotificationService.expiryWarningPlan(
            targets: [], now: now).isEmpty)
        XCTAssertTrue(RenewalNotificationService.expiryWarningPlan(
            targets: [ProfileExpiryWarningTarget(
                bundleIdentifier: "com.example.expired",
                profileExpirationDate: now.addingTimeInterval(-day))],
            now: now).isEmpty)
        // 12 h 后过期：24 h 档已过触发时刻，只排 6 h 档。
        let plan = RenewalNotificationService.expiryWarningPlan(
            targets: [ProfileExpiryWarningTarget(
                bundleIdentifier: "com.example.soon",
                profileExpirationDate: now.addingTimeInterval(43_200))],
            now: now)
        XCTAssertEqual(plan.map(\.milestoneHours), [6])
    }

    /// D8：通知被开关 / 方式抑制时有明确原因可记日志；
    /// 应发送时原因为 nil，与 shouldNotify 判定一致。
    func testSuppressionReasons() {
        XCTAssertNotNil(
            RenewalNotificationService.completionSuppressionReason(
                enabled: false, mode: .all,
                summary: summary(success: 1, failure: 1)))
        XCTAssertNotNil(
            RenewalNotificationService.completionSuppressionReason(
                enabled: true, mode: .failuresOnly,
                summary: summary(success: 2, failure: 0)))
        XCTAssertNil(
            RenewalNotificationService.completionSuppressionReason(
                enabled: true, mode: .failuresOnly,
                summary: summary(success: 1, failure: 1)))
        XCTAssertNil(
            RenewalNotificationService.completionSuppressionReason(
                enabled: true, mode: .all,
                summary: summary(success: 2, failure: 0)))

        XCTAssertNotNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: false, mode: .all, isSuccess: false))
        XCTAssertNotNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: true, mode: .failuresOnly, isSuccess: true))
        XCTAssertNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: true, mode: .failuresOnly, isSuccess: false))
        XCTAssertNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: true, mode: .all, isSuccess: true))
        // P8-047：安装成功通知开关只管成功——关了成功被抑制，
        // 失败不受影响；总开关关了仍优先抑制。
        XCTAssertNotNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: true, mode: .all, isSuccess: true,
                installSuccessEnabled: false))
        XCTAssertNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: true, mode: .all, isSuccess: false,
                installSuccessEnabled: false))
        XCTAssertNotNil(
            RenewalNotificationService.installSuppressionReason(
                enabled: false, mode: .all, isSuccess: true,
                installSuccessEnabled: false))
    }

    func testBatchNotificationClaimedOnlyOncePerBatch() {
        // 终局通知只发一次：同一批次（完成时刻 + 计数 +
        // 应用集）第二次认领失败；不同批次不受影响。
        let service = RenewalNotificationService(
            configuration: Configuration())
        let batch = summary(success: 2, failure: 0)
        XCTAssertTrue(service.claimBatchNotification(summary: batch))
        XCTAssertFalse(service.claimBatchNotification(summary: batch),
                       "同一批次终局重复回调不得双响")
        let other = RefreshAllResult(
            results: batch.results,
            finishedAt: batch.finishedAt.addingTimeInterval(60))
        XCTAssertTrue(service.claimBatchNotification(summary: other),
                      "不同批次照常发")
    }
}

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
        // 全成功：标题只报状态，全文不出现失败字样、不写失败 0。
        XCTAssertFalse(success.title.contains("失败"))
        XCTAssertFalse(success.title.lowercased().contains("failed"))
        XCTAssertFalse(success.body.contains("失败"))
        XCTAssertFalse(success.body.lowercased().contains("failed"))
        // 正文首行即概况：网络环境（蜂窝）+ 成功数 3；
        // 逐应用详情排在其后（无显示名退化 Bundle ID）。
        let successLines = success.body.components(separatedBy: "\n")
        XCTAssertTrue(
            successLines[0].contains("蜂窝")
                || successLines[0].contains("Cellular"))
        XCTAssertTrue(
            successLines[0].contains("成功")
                || successLines[0].contains("succeeded"))
        XCTAssertTrue(successLines[0].contains("3"))
        XCTAssertEqual(successLines[1], "✓ com.example.ok0")
        XCTAssertTrue(success.body.contains("✓ com.example.ok2"))
        XCTAssertGreaterThanOrEqual(successLines.count, 5)

        let failure = RenewalNotificationService.completionContent(
            summary: summary(success: 1, failure: 2))
        // 部分失败：首行概况同时报成功数 1 与失败数 2。
        let failureFirstLine = failure.body
            .components(separatedBy: "\n")[0]
        XCTAssertTrue(failureFirstLine.contains("1"))
        XCTAssertTrue(failureFirstLine.contains("2"))
        XCTAssertTrue(
            failureFirstLine.contains("成功")
                || failureFirstLine.contains("succeeded"))
        XCTAssertTrue(
            failureFirstLine.contains("失败")
                || failureFirstLine.contains("failed"))
        XCTAssertTrue(failure.body.contains("✓ com.example.ok0"))
        // 每个失败应用各一行带原因，不再只报首个失败。
        XCTAssertTrue(failure.body.contains("✗ com.example.bad0"))
        XCTAssertTrue(failure.body.contains("✗ com.example.bad1"))
        XCTAssertEqual(
            failure.body.components(separatedBy: "回环端点不可达").count - 1, 2)
    }

    /// 全失败：标题报失败、首行概况报网络环境 + 成功 0 /
    /// 失败 2、逐行失败原因。
    func testCompletionContentAllFailed() {
        let content = RenewalNotificationService.completionContent(
            summary: summary(success: 0, failure: 2),
            method: .intentWiFi)
        XCTAssertTrue(
            content.title.contains("失败")
                || content.title.lowercased().contains("failed"))
        let firstLine = content.body.components(separatedBy: "\n")[0]
        // 首行报 Wi-Fi（zh/en 均含 Wi-Fi 字样）与成功 0 / 失败 2。
        XCTAssertTrue(firstLine.contains("Wi-Fi"))
        XCTAssertTrue(firstLine.contains("0"))
        XCTAssertTrue(firstLine.contains("2"))
        XCTAssertTrue(
            firstLine.contains("失败")
                || firstLine.contains("failed"))
        XCTAssertFalse(content.body.contains("✓"))
        XCTAssertTrue(content.body.contains("✗ com.example.bad0"))
        XCTAssertTrue(content.body.contains("✗ com.example.bad1"))
    }

    /// 折叠态排版（srv 2026-12-10 15:11）：概况在正文首行
    /// （网络环境 + 计数），逐应用详情在其后供长按展开；
    /// 方式不在末尾重复出现。
    func testCompletionOverviewFirstLine() {
        let content = RenewalNotificationService.completionContent(
            summary: summary(success: 2, failure: 0),
            method: .intentWiFi)
        let lines = content.body.components(separatedBy: "\n")
        // 首行：Wi-Fi + 成功 2，无失败字样。
        XCTAssertTrue(lines[0].contains("Wi-Fi"))
        XCTAssertTrue(lines[0].contains("2"))
        XCTAssertFalse(lines[0].contains("失败"))
        XCTAssertFalse(lines[0].lowercased().contains("failed"))
        // 详情行紧随概况行；末行是完成时间，方式只出现一次。
        XCTAssertEqual(lines[1], "✓ com.example.ok0")
        XCTAssertEqual(lines[2], "✓ com.example.ok1")
        XCTAssertEqual(
            content.body.components(separatedBy: "Wi-Fi").count - 1, 1)
        XCTAssertEqual(lines.count, 4)
    }

    /// 显示名优先于 Bundle ID；成功行带剩余几天几小时与
    /// 到期时刻；只有剩余天数时退化报天数。
    func testCompletionContentDisplayNameAndRemaining() {
        let finished = Date(timeIntervalSince1970: 1_700_000_000)
        let sixDays: TimeInterval = 518_400
        let twentyThreeHours: TimeInterval = 82_800
        let thirtyMinutes: TimeInterval = 1_800
        let expiry = finished.addingTimeInterval(
            sixDays + twentyThreeHours + thirtyMinutes)
        let resultA = RefreshResult(
            bundleIdentifier: "com.example.a", isSuccess: true,
            method: .intentCellular, finishedAt: finished,
            daysRemaining: 7, displayName: "LiveStore",
            expirationDate: expiry)
        let resultB = RefreshResult(
            bundleIdentifier: "com.example.b", isSuccess: true,
            method: .intentCellular, finishedAt: finished,
            daysRemaining: 5, displayName: "AppB")
        let resultC = RefreshResult(
            bundleIdentifier: "com.example.c", isSuccess: false,
            method: .intentCellular, finishedAt: finished,
            errorDescription: "签名失败", displayName: "AppC")
        let results: [RefreshResult] = [resultA, resultB, resultC]
        let summary = RefreshAllResult(
            results: results, finishedAt: finished)
        let content = RenewalNotificationService.completionContent(
            summary: summary, method: .intentCellular)
        XCTAssertTrue(content.body.contains("✓ LiveStore"))
        XCTAssertTrue(content.body.contains("6"))
        XCTAssertTrue(content.body.contains("23"))
        XCTAssertTrue(content.body.contains("✓ AppB"))
        XCTAssertTrue(content.body.contains("5"))
        XCTAssertTrue(content.body.contains("✗ AppC"))
        XCTAssertTrue(content.body.contains("签名失败"))
        XCTAssertFalse(content.body.contains("com.example.a"))
    }

    /// 长失败原因可读化（折叠换行）后合理截断，不撑爆正文。
    func testCompletionContentLongReasonTruncated() {
        let longReason = "第一行错误\n\n" + String(repeating: "长", count: 300)
        let summary = RefreshAllResult(results: [
            RefreshResult(
                bundleIdentifier: "com.example.bad", isSuccess: false,
                method: .inAppManual, finishedAt: Date(),
                errorDescription: longReason, displayName: "BadApp"),
        ], finishedAt: Date())
        let content = RenewalNotificationService.completionContent(
            summary: summary)
        XCTAssertTrue(content.body.contains("✗ BadApp"))
        XCTAssertTrue(content.body.contains("第一行错误 长"))
        XCTAssertTrue(content.body.contains("…"))
        XCTAssertFalse(content.body.contains(String(repeating: "长", count: 200)))
        // 原因折叠为一行：正文行数 = 概况 + 详情 + 时间。
        XCTAssertEqual(content.body.components(separatedBy: "\n").count, 3)
    }

    /// 应用过多时详情行封顶并报余数，概况 / 时间行不被挤掉。
    func testCompletionContentCapsDetailLines() {
        let content = RenewalNotificationService.completionContent(
            summary: summary(success: 15, failure: 0))
        let lines = content.body.components(separatedBy: "\n")
        XCTAssertEqual(
            lines.count,
            RenewalNotificationService.maxDetailLines + 3)
        XCTAssertTrue(content.body.contains("5"))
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

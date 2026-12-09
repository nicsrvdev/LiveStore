// RemainingCountdownTests.swift — ID 签列表逐秒倒计时测试
//
// 覆盖 srv 2026-12-10 更正：剩余时间不取整天数，按实际
// 剩余时长拆「天 / 小时 / 分 / 秒」向下截断显示；颜色
// 阈值按实际时长（> 3 天绿 / ≤ 3 天橙 / ≤ 1 天或过期红）；
// 到期时刻正好等于现在即已过期。

import Foundation
import XCTest

@testable import LiveStore

final class RemainingCountdownTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func countdown(_ offset: TimeInterval) -> RemainingCountdown {
        RemainingCountdown(
            expirationDate: now.addingTimeInterval(offset), now: now
        )
    }

    private func assertComponents(
        _ offset: TimeInterval,
        _ days: Int, _ hours: Int, _ minutes: Int, _ seconds: Int,
        urgency: RemainingUrgency,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let value = countdown(offset)
        XCTAssertEqual(value.days, days, file: file, line: line)
        XCTAssertEqual(value.hours, hours, file: file, line: line)
        XCTAssertEqual(value.minutes, minutes, file: file, line: line)
        XCTAssertEqual(value.seconds, seconds, file: file, line: line)
        XCTAssertFalse(value.isExpired, file: file, line: line)
        XCTAssertEqual(value.urgency, urgency, file: file, line: line)
    }

    /// 不取整：刚刷新剩余 6.9 天显示 6 天 21 小时 36 分，
    /// 不再向上取整成 7 天；正好 7 天显示 7 天整。
    func testDecompositionDoesNotRoundUp() {
        assertComponents(6.9 * day, 6, 21, 36, 0, urgency: .normal)
        assertComponents(7 * day, 7, 0, 0, 0, urgency: .normal)
        assertComponents(
            6 * day + 23 * 3600 + 59 * 60 + 59,
            6, 23, 59, 59, urgency: .normal
        )
        // 大余量（证书口径误存值量级）拆分不溢出、不截断天数。
        assertComponents(364.5 * day, 364, 12, 0, 0, urgency: .normal)
        // 不足一天：天数为 0，其余单位照常拆。
        assertComponents(0.1 * day, 0, 2, 24, 0, urgency: .critical)
        assertComponents(61, 0, 0, 1, 1, urgency: .critical)
        assertComponents(1, 0, 0, 0, 1, urgency: .critical)
    }

    /// 颜色阈值按实际剩余时长，边界含等号：
    /// > 3 天绿、正好 3 天橙、> 1 天橙、正好 1 天红。
    func testUrgencyThresholdsByActualDuration() {
        XCTAssertEqual(countdown(3 * day + 1).urgency, .normal)
        XCTAssertEqual(countdown(3 * day).urgency, .warning)
        XCTAssertEqual(countdown(3 * day - 1).urgency, .warning)
        XCTAssertEqual(countdown(day + 1).urgency, .warning)
        XCTAssertEqual(countdown(day).urgency, .critical)
        XCTAssertEqual(countdown(day - 1).urgency, .critical)
        // 2.9 天（旧天数口径显示 3 天）实际时长 ≤ 3 天：橙，
        // 与证书横幅同刻变橙，不等取整天数掉到 2。
        XCTAssertEqual(countdown(2.9 * day).urgency, .warning)
        assertComponents(
            3 * day - 1, 2, 23, 59, 59, urgency: .warning
        )
        assertComponents(day - 1, 0, 23, 59, 59, urgency: .critical)
    }

    /// 过期边界：正好到期、刚过期、久过期均为已过期（红）；
    /// 不足 1 秒未过期，显示 0 秒不向上凑整。
    func testExpiryBoundaries() {
        for offset in [0.0, -1, -3600, -7 * day] {
            let value = countdown(offset)
            XCTAssertTrue(value.isExpired, "offset \(offset)")
            XCTAssertEqual(value.urgency, .critical, "offset \(offset)")
            XCTAssertEqual(value.days, 0, "offset \(offset)")
            XCTAssertEqual(value.seconds, 0, "offset \(offset)")
        }
        assertComponents(0.5, 0, 0, 0, 0, urgency: .critical)
    }

    /// 文案格式化：四单位位置参数顺序固定；已过期走
    /// expiredText，不拼 0 天 0 小时。
    func testTextFormatting() {
        let template = "%1$lld days %2$lld hours "
            + "%3$lld minutes %4$lld seconds left"
        XCTAssertEqual(
            countdown(6.9 * day).text(
                template: template, expiredText: "Expired"
            ),
            "6 days 21 hours 36 minutes 0 seconds left"
        )
        XCTAssertEqual(
            countdown(day + 3600 + 60 + 1).text(
                template: template, expiredText: "Expired"
            ),
            "1 days 1 hours 1 minutes 1 seconds left"
        )
        XCTAssertEqual(
            countdown(0).text(template: template, expiredText: "Expired"),
            "Expired"
        )
        XCTAssertEqual(
            countdown(-60).text(
                template: template, expiredText: "Expired"
            ),
            "Expired"
        )
    }

    /// 逐秒推进：now 前进 1 秒，秒数减 1 并正确借位；
    /// 跨过到期时刻翻已过期（TimelineView 每秒重算本逻辑）。
    func testTickingAcrossBoundaries() {
        let expiry = now.addingTimeInterval(3600)
        let before = RemainingCountdown(
            expirationDate: expiry, now: now
        )
        XCTAssertEqual(before.hours, 1)
        XCTAssertEqual(before.minutes, 0)
        XCTAssertEqual(before.seconds, 0)
        let afterOneSecond = RemainingCountdown(
            expirationDate: expiry, now: now.addingTimeInterval(1)
        )
        XCTAssertEqual(afterOneSecond.hours, 0)
        XCTAssertEqual(afterOneSecond.minutes, 59)
        XCTAssertEqual(afterOneSecond.seconds, 59)
        let atExpiry = RemainingCountdown(
            expirationDate: expiry, now: expiry
        )
        XCTAssertTrue(atExpiry.isExpired)
    }
}

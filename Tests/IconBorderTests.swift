// IconBorderTests.swift — 桌面图标加边框（P8-063）
//
// 覆盖（srv 2026-12-12）：外观设置开关
// `lcFrameShortcutIcons` 开时首页图标描边，关时
// 无边框。边框样式为纯逻辑（AppCard.IconBorder），
// 单测钉死开关开 / 关、圆角与图标圆角一致、线宽；
// 默认接线（AppCard 默认读 Configuration 开关）
// 用标准 suite 写后读回验证。

import Foundation
import XCTest

@testable import LiveStore

final class IconBorderTests: XCTestCase {

    // MARK: - 边框显隐与圆角（纯逻辑）

    func testBorderOffHasNoCornerRadius() {
        typealias Border = AppCard.IconBorder
        // 开关关：三种档位 × 固定 / 图标网格均无边框。
        for tier in AppCard.IconSize.allCases {
            XCTAssertNil(Border.cornerRadius(
                framed: false, flexible: false, iconSize: tier
            ))
            XCTAssertNil(Border.cornerRadius(
                framed: false, flexible: true, iconSize: tier
            ))
        }
    }

    func testBorderOnMatchesIconCornerRadius() {
        typealias Border = AppCard.IconBorder
        // 开关开：描边圆角与图标圆角一致——固定图标
        // （列表 / 卡片网格）与图标网格各取自档位。
        for tier in AppCard.IconSize.allCases {
            XCTAssertEqual(
                Border.cornerRadius(
                    framed: true, flexible: false, iconSize: tier
                ),
                tier.fixedIconCornerRadius
            )
            XCTAssertEqual(
                Border.cornerRadius(
                    framed: true, flexible: true, iconSize: tier
                ),
                tier.flexibleIconCornerRadius
            )
        }
        // 三档单调缩放：大档圆角不小于小档。
        XCTAssertLessThan(
            AppCard.IconSize.small.fixedIconCornerRadius,
            AppCard.IconSize.large.fixedIconCornerRadius
        )
        XCTAssertLessThan(
            AppCard.IconSize.small.flexibleIconCornerRadius,
            AppCard.IconSize.large.flexibleIconCornerRadius
        )
    }

    func testBorderLineWidthIsOnePoint() {
        // 1pt 细描边：与 AppDashedAddButton、续签提醒
        // 药丸的 1pt 描边同口径。
        XCTAssertEqual(AppCard.IconBorder.lineWidth, 1)
    }

    // MARK: - 开关接线

    func testAppCardStoresExplicitBorderFlag() {
        // 显式注入：开 / 关如实落到卡片属性上。
        let framed = AppCard(
            name: "Guest", subtitle: "sub", daysRemaining: nil,
            showIconBorder: true
        )
        XCTAssertTrue(framed.showIconBorder)
        let plain = AppCard(
            name: "Guest", subtitle: "sub", daysRemaining: nil,
            showIconBorder: false
        )
        XCTAssertFalse(plain.showIconBorder)
    }

    func testAppCardDefaultFollowsConfigurationSwitch() {
        // 默认接线：不传即读 Configuration
        // lcFrameShortcutIcons（标准 suite 同键）。
        let key = Configuration.Keys.lcFrameShortcutIcons
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        Configuration().lcFrameShortcutIcons = true
        XCTAssertTrue(AppCard(
            name: "Guest", subtitle: "sub", daysRemaining: nil
        ).showIconBorder)

        Configuration().lcFrameShortcutIcons = false
        XCTAssertFalse(AppCard(
            name: "Guest", subtitle: "sub", daysRemaining: nil
        ).showIconBorder)
    }
}

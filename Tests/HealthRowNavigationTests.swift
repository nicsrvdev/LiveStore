// HealthRowNavigationTests.swift — 健康状态行跳转映射
//
// srv 2026-12-10：健康 / 配对状态页回环、JIT、配对文件
// 三项整行可点跳对应设置页。纯映射单测：三项各有目标、
// 其余项（网络 / VPN / IPSec / DDI）无目标不可点，且
// 可跳转项恰好三项，不多不少。

import XCTest

@testable import LiveStore

final class HealthRowNavigationTests: XCTestCase {

    func testLoopbackRowMapsToAdvancedConnectionConfig() {
        // Ping 行探的是回环端点，目标是高级 → 连接配置，
        // 不是签名设置子菜单的回环连接入口。
        XCTAssertEqual(
            HealthRowDestination.destination(for: .ping),
            .loopbackConnection
        )
    }

    func testJITRowMapsToJITSettings() {
        XCTAssertEqual(
            HealthRowDestination.destination(for: .jit),
            .jitSettings
        )
    }

    func testPairingRowMapsToPairingFileManagement() {
        XCTAssertEqual(
            HealthRowDestination.destination(for: .pairing),
            .pairingFile
        )
    }

    func testRowsWithoutSettingsPageDoNotNavigate() {
        for item in [HealthCheckItem.net, .vpn, .ipsec, .ddi] {
            XCTAssertNil(
                HealthRowDestination.destination(for: item),
                "\(item) 不应有跳转目标"
            )
        }
    }

    func testExactlyThreeRowsNavigate() {
        let navigable = HealthCheckItem.allCases.filter {
            HealthRowDestination.destination(for: $0) != nil
        }
        XCTAssertEqual(navigable, [.ping, .pairing, .jit])
    }
}

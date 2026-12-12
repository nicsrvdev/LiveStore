// LoopbackControlShortcutTests.swift — 单指令回环控制纯函数层测试
//
// 覆盖五动作文本参数精确值、shortcuts:// URL 构造
// （name / input=text / text 三参数、编码、空名 nil），
// 以及接口快照纯判定（10.7 地址 / 仅 utun / 皆无）。

import Foundation
import XCTest

@testable import LiveStore

final class LoopbackControlShortcutTests: XCTestCase {

    // MARK: - 文本参数精确值

    func testActionTextParametersAreExact() {
        XCTAssertEqual(
            LoopbackControlAction.openLoopback.textParameter, "开回环"
        )
        XCTAssertEqual(
            LoopbackControlAction.closeLoopback.textParameter, "关回环"
        )
        XCTAssertEqual(
            LoopbackControlAction.closeLoopbackAndOpenProxy
                .textParameter,
            "关回环开代理"
        )
        XCTAssertEqual(
            LoopbackControlAction.turnOffCellular.textParameter, "关蜂窝"
        )
        XCTAssertEqual(
            LoopbackControlAction.turnOnCellular.textParameter, "开蜂窝"
        )
        XCTAssertEqual(LoopbackControlAction.allCases.count, 5)
        XCTAssertEqual(
            LoopbackControlShortcut.defaultShortcutName, "蜂窝回环控制"
        )
    }

    // MARK: - 收尾选择

    func testFinishActionParseAndControlAction() {
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: "closeLoopback"),
            .closeLoopback
        )
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(
                rawValue: "closeLoopbackAndOpenProxy"
            ),
            .closeLoopbackAndOpenProxy
        )
        // 未知 / 空回落默认关闭回环。
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: ""), .closeLoopback
        )
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: "bogus"),
            .closeLoopback
        )
        XCTAssertEqual(
            AutoLoopbackFinishAction.closeLoopback.controlAction,
            .closeLoopback
        )
        XCTAssertEqual(
            AutoLoopbackFinishAction.closeLoopbackAndOpenProxy
                .controlAction,
            .closeLoopbackAndOpenProxy
        )
    }

    func testFinishActionConfigurationPersistence() {
        let suiteName = "livestore-finish-action-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            suite.removePersistentDomain(forName: suiteName)
        }
        let configuration = Configuration(standard: suite, appGroup: nil)
        // 默认关闭回环。
        XCTAssertEqual(
            configuration.autoLoopbackFinishAction, "closeLoopback"
        )
        configuration.autoLoopbackFinishAction =
            AutoLoopbackFinishAction.closeLoopbackAndOpenProxy.rawValue
        XCTAssertEqual(
            Configuration(standard: suite, appGroup: nil)
                .autoLoopbackFinishAction,
            "closeLoopbackAndOpenProxy"
        )
    }

    // MARK: - URL 构造

    func testURLCarriesNameInputAndTextParameter() throws {
        for action in LoopbackControlAction.allCases {
            let url = try XCTUnwrap(LoopbackControlShortcut.url(
                shortcutName: "蜂窝回环控制", action: action
            ))
            XCTAssertEqual(url.scheme, "shortcuts")
            XCTAssertEqual(url.host, "run-shortcut")
            let components = try XCTUnwrap(
                URLComponents(url: url, resolvingAgainstBaseURL: false)
            )
            let items = Dictionary(
                uniqueKeysWithValues: (components.queryItems ?? [])
                    .map { ($0.name, $0.value) }
            )
            XCTAssertEqual(items["name"], "蜂窝回环控制")
            XCTAssertEqual(items["input"], "text")
            XCTAssertEqual(items["text"], action.textParameter)
        }
    }

    func testURLEncodesShortcutNameWithSpaces() throws {
        let url = try XCTUnwrap(LoopbackControlShortcut.url(
            shortcutName: "My Shortcut", action: .openLoopback
        ))
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )
        XCTAssertEqual(
            components.queryItems?.first { $0.name == "name" }?.value,
            "My Shortcut"
        )
        // 原始串里空格必须已编码，不裸奔进 URL。
        XCTAssertFalse(url.absoluteString.contains("My Shortcut"))
    }

    func testEmptyOrBlankShortcutNameYieldsNoURL() {
        for name in ["", "   ", "\n", " \r\n "] {
            XCTAssertNil(
                LoopbackControlShortcut.url(
                    shortcutName: name, action: .openLoopback
                ),
                "name=\(name.debugDescription)"
            )
            XCTAssertNil(LoopbackControlShortcut.sanitizedName(name))
        }
        XCTAssertEqual(
            LoopbackControlShortcut.sanitizedName(" 蜂窝回环控制\n"),
            "蜂窝回环控制"
        )
    }

    // MARK: - 接口快照纯判定

    private func snapshot(
        _ interfaces: [(String, String?)]
    ) -> LoopbackInterfaceSnapshot {
        LoopbackInterfaceSnapshot(interfaces: interfaces.map {
            .init(name: $0.0, ipv4Address: $0.1)
        })
    }

    func testClassifyLoopbackAddressWins() {
        // 10.7.* 地址在任意接口上都算回环已开（手动开的也算）。
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("en0", "192.168.1.20"),
                ("utun3", "10.7.0.1"),
            ])),
            .loopbackAddress
        )
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("utun0", "10.7.0.2"),
            ])),
            .loopbackAddress
        )
    }

    func testClassifyTunnelOnlyNeedsRealProbe() {
        // 有 utun 但无 10.7 地址（无 IPv4 或地址不在 10.7 段）。
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("en0", "192.168.1.20"),
                ("utun3", nil),
            ])),
            .tunnelOnly
        )
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("utun3", "10.8.0.2"),
            ])),
            .tunnelOnly
        )
    }

    func testClassifyNoneWithoutLoopbackOrTunnel() {
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([])),
            .none
        )
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("lo0", "127.0.0.1"),
                ("en0", "192.168.1.20"),
                ("pdp_ip0", "10.0.0.2"),
            ])),
            .none
        )
        // 10.70.* 不是 10.7.*，不得误判回环已开。
        XCTAssertEqual(
            LoopbackInterfaceProbe.classify(snapshot([
                ("en0", "10.70.0.1"),
            ])),
            .none
        )
    }
}

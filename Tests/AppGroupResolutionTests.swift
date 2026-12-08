// AppGroupResolutionTests.swift — LiveStore Phase 8 阻断修复
//
// App Group 动态解析测试：SideStore 以个人 ID 重签会给 App Group
// 加 team 后缀（group.com.nicsrvdev.livestore.<TEAMID>），Swift 侧
// 写死裸值时 containerURL 为 nil、数据库不可用。覆盖候选顺序、
// 裸值优先、后缀回退、都不可用回落裸值、裸值可用时不查 team ID，
// 以及 Configuration 与 WidgetDataStore 两处副本行为一致。

import Foundation
import XCTest

@testable import LiveStore

final class AppGroupResolutionTests: XCTestCase {

    private let base = "group.com.nicsrvdev.livestore"
    private let team = "ABCDE12345"
    private var suffixed: String { base + "." + team }

    // MARK: - 裸值字面量两处一致

    func testBaseIdentifiersMatch() {
        XCTAssertEqual(Configuration.baseAppGroupIdentifier, base)
        XCTAssertEqual(WidgetDataStore.baseAppGroupIdentifier, base)
    }

    /// 解析值只可能是裸值或裸值 + team 后缀，绝不凭空造别的 group。
    func testResolvedIdentifiersAreBaseOrSuffixed() {
        for resolved in [Configuration.appGroupIdentifier,
                         WidgetDataStore.appGroupIdentifier] {
            XCTAssertTrue(
                resolved == base || resolved.hasPrefix(base + "."),
                "解析值 \(resolved) 不是裸值或其 team 后缀形"
            )
        }
    }

    // MARK: - 候选生成（顺序：裸值在前，后缀在后）

    func testCandidatesWithTeam() {
        XCTAssertEqual(
            Configuration.appGroupCandidates(baseIdentifier: base, teamIdentifier: team),
            [base, suffixed]
        )
        XCTAssertEqual(
            WidgetDataStore.appGroupCandidates(baseIdentifier: base, teamIdentifier: team),
            [base, suffixed]
        )
    }

    func testCandidatesWithoutTeam() {
        XCTAssertEqual(
            Configuration.appGroupCandidates(baseIdentifier: base, teamIdentifier: nil),
            [base]
        )
        XCTAssertEqual(
            Configuration.appGroupCandidates(baseIdentifier: base, teamIdentifier: ""),
            [base]
        )
        XCTAssertEqual(
            WidgetDataStore.appGroupCandidates(baseIdentifier: base, teamIdentifier: nil),
            [base]
        )
        XCTAssertEqual(
            WidgetDataStore.appGroupCandidates(baseIdentifier: base, teamIdentifier: ""),
            [base]
        )
    }

    // MARK: - 选择（裸值优先 / 后缀回退 / 回落裸值）

    /// 两处副本跑同一组场景，断言结果逐一相同。
    private func assertResolution(
        available: Set<String>,
        teamIdentifier: String?,
        expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let configurationResult = Configuration.resolveAppGroupIdentifier(
            baseIdentifier: base,
            teamIdentifierProvider: { teamIdentifier },
            isContainerAvailable: { available.contains($0) }
        )
        let widgetResult = WidgetDataStore.resolveAppGroupIdentifier(
            baseIdentifier: base,
            teamIdentifierProvider: { teamIdentifier },
            isContainerAvailable: { available.contains($0) }
        )
        XCTAssertEqual(configurationResult, expected, file: file, line: line)
        XCTAssertEqual(widgetResult, expected, file: file, line: line)
    }

    func testBareWinsWhenBothAvailable() {
        assertResolution(available: [base, suffixed], teamIdentifier: team, expected: base)
    }

    func testSuffixedWinsWhenBareUnavailable() {
        // SideStore 重签场景：只有带 team 后缀的 group 有容器。
        assertResolution(available: [suffixed], teamIdentifier: team, expected: suffixed)
    }

    func testFallsBackToBareWhenNoneAvailable() {
        // 未签名 CI / 模拟器无 entitlement：回落裸值，行为不变。
        assertResolution(available: [], teamIdentifier: team, expected: base)
        assertResolution(available: [], teamIdentifier: nil, expected: base)
        assertResolution(available: [], teamIdentifier: "", expected: base)
    }

    func testNoTeamMeansNoSuffixedCandidate() {
        // 无 team ID 时即使某个后缀形「可用」也不许选中它。
        assertResolution(available: [suffixed], teamIdentifier: nil, expected: base)
        assertResolution(available: [suffixed], teamIdentifier: "", expected: base)
    }

    /// 裸值可用时不查 team ID（不为用不上的值碰 Keychain）。
    func testTeamProviderNotCalledWhenBareAvailable() {
        var configurationCalls = 0
        let configurationResult = Configuration.resolveAppGroupIdentifier(
            baseIdentifier: base,
            teamIdentifierProvider: { configurationCalls += 1; return team },
            isContainerAvailable: { _ in true }
        )
        XCTAssertEqual(configurationResult, base)
        XCTAssertEqual(configurationCalls, 0)

        var widgetCalls = 0
        let widgetResult = WidgetDataStore.resolveAppGroupIdentifier(
            baseIdentifier: base,
            teamIdentifierProvider: { widgetCalls += 1; return team },
            isContainerAvailable: { _ in true }
        )
        XCTAssertEqual(widgetResult, base)
        XCTAssertEqual(widgetCalls, 0)
    }

    // MARK: - access group 取 team ID

    func testTeamIdentifierFromAccessGroup() {
        XCTAssertEqual(
            Configuration.teamIdentifier(fromAccessGroup: "ABCDE12345.com.livestore.app"),
            team
        )
        XCTAssertEqual(
            WidgetDataStore.teamIdentifier(fromAccessGroup: "ABCDE12345.com.livestore.app"),
            team
        )
        XCTAssertEqual(Configuration.teamIdentifier(fromAccessGroup: team), team)
        XCTAssertNil(Configuration.teamIdentifier(fromAccessGroup: nil))
        XCTAssertNil(Configuration.teamIdentifier(fromAccessGroup: ""))
        XCTAssertNil(Configuration.teamIdentifier(fromAccessGroup: ".com.livestore.app"))
        XCTAssertNil(WidgetDataStore.teamIdentifier(fromAccessGroup: nil))
        XCTAssertNil(WidgetDataStore.teamIdentifier(fromAccessGroup: ""))
        XCTAssertNil(WidgetDataStore.teamIdentifier(fromAccessGroup: ".com.livestore.app"))
    }
}

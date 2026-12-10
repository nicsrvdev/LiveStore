// AppGroupResolutionTests.swift — LiveStore Phase 8 阻断修复
//
// App Group 动态解析测试：SideStore 以个人 ID 重签会给 App Group
// 加 team 后缀（group.com.nicsrvdev.livestore.<TEAMID>），Swift 侧
// 写死裸值时容器不可用、数据库不可用。P8-001 第二轮：优先读实际
// entitlements 的 application-groups，探活为容器可写验证，旧链
// （裸值 → team 后缀）只作 entitlements 读不到时的回落。覆盖
// entitlements 优先 / 不可用仍报授权值 / 无关 group 忽略、候选
// 顺序、裸值优先、后缀回退、都不可用回落裸值、不该查 team ID
// 时不查、可写探活，以及 Configuration 与 WidgetDataStore 两处
// 副本行为一致。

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
        entitled: [String] = [],
        available: Set<String>,
        teamIdentifier: String?,
        expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let configurationResult = Configuration.resolveAppGroupIdentifier(
            baseIdentifier: base,
            entitledIdentifiers: entitled,
            teamIdentifierProvider: { teamIdentifier },
            isContainerUsable: { available.contains($0) }
        )
        let widgetResult = WidgetDataStore.resolveAppGroupIdentifier(
            baseIdentifier: base,
            entitledIdentifiers: entitled,
            teamIdentifierProvider: { teamIdentifier },
            isContainerUsable: { available.contains($0) }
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
            entitledIdentifiers: [],
            teamIdentifierProvider: { configurationCalls += 1; return team },
            isContainerUsable: { _ in true }
        )
        XCTAssertEqual(configurationResult, base)
        XCTAssertEqual(configurationCalls, 0)

        var widgetCalls = 0
        let widgetResult = WidgetDataStore.resolveAppGroupIdentifier(
            baseIdentifier: base,
            entitledIdentifiers: [],
            teamIdentifierProvider: { widgetCalls += 1; return team },
            isContainerUsable: { _ in true }
        )
        XCTAssertEqual(widgetResult, base)
        XCTAssertEqual(widgetCalls, 0)
    }

    // MARK: - entitlements 优先（P8-001 第二轮）

    /// 重签真机：entitlements 只有后缀形，即使裸值「可用」
    /// （误报路径）也必须选授权的后缀形——上一轮裸值优先正是
    /// 可疑失效点。
    func testEntitledSuffixedWinsOverUsableBare() {
        assertResolution(
            entitled: [suffixed],
            available: [base, suffixed],
            teamIdentifier: team,
            expected: suffixed
        )
    }

    /// 开发签名：entitlements 是裸值，选裸值。
    func testEntitledBareWins() {
        assertResolution(
            entitled: [base],
            available: [base, suffixed],
            teamIdentifier: team,
            expected: base
        )
    }

    /// entitlements 多个本 App group：按顺序选第一个可用的。
    func testEntitledOrderFirstUsableWins() {
        assertResolution(
            entitled: [base, suffixed],
            available: [suffixed],
            teamIdentifier: team,
            expected: suffixed
        )
        assertResolution(
            entitled: [suffixed, base],
            available: [base, suffixed],
            teamIdentifier: team,
            expected: suffixed
        )
    }

    /// 授权 group 容器不可用：仍返回授权值（诊断报真实值），
    /// 不改猜非授权标识。
    func testEntitledUnusableStillReturnsEntitled() {
        assertResolution(
            entitled: [suffixed],
            available: [base],
            teamIdentifier: team,
            expected: suffixed
        )
        assertResolution(
            entitled: [suffixed],
            available: [],
            teamIdentifier: nil,
            expected: suffixed
        )
    }

    /// entitlements 里只有无关 group（别的 App 的）：忽略，
    /// 回落旧链。
    func testUnrelatedEntitledGroupsIgnored() {
        assertResolution(
            entitled: ["group.com.example.other", "group.com.nicsrvdev.livestore2"],
            available: [suffixed],
            teamIdentifier: team,
            expected: suffixed
        )
    }

    /// entitlements 有本 App group 时不查 team ID（不碰 Keychain）。
    func testTeamProviderNotCalledWhenEntitled() {
        var calls = 0
        let result = Configuration.resolveAppGroupIdentifier(
            baseIdentifier: base,
            entitledIdentifiers: [suffixed],
            teamIdentifierProvider: { calls += 1; return team },
            isContainerUsable: { _ in false }
        )
        XCTAssertEqual(result, suffixed)
        XCTAssertEqual(calls, 0)
    }

    // MARK: - 可写探活

    func testWritableProbe() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(Configuration.isWritableContainer(at: directory))
        XCTAssertTrue(WidgetDataStore.isWritableContainer(at: directory))
        // 探针文件写后即删，不留垃圾。
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            []
        )
        // 不存在的目录（未授权 group 误报路径的形态）不可写。
        let missing = directory.appendingPathComponent("missing", isDirectory: true)
        XCTAssertFalse(Configuration.isWritableContainer(at: missing))
        XCTAssertFalse(WidgetDataStore.isWritableContainer(at: missing))
    }

    // MARK: - 错误描述（域 / 码 / underlying）

    func testDatabaseErrorDescribe() {
        let underlying = NSError(
            domain: NSPOSIXErrorDomain, code: 13,
            userInfo: [NSLocalizedDescriptionKey: "Permission denied"]
        )
        let error = NSError(
            domain: NSCocoaErrorDomain, code: 513,
            userInfo: [
                NSLocalizedDescriptionKey: "denied",
                NSUnderlyingErrorKey: underlying,
            ]
        )
        let text = DatabaseStack.describe(error)
        XCTAssertTrue(text.contains(NSCocoaErrorDomain))
        XCTAssertTrue(text.contains("513"))
        XCTAssertTrue(text.contains(NSPOSIXErrorDomain))
        XCTAssertTrue(text.contains("13"))
    }

    /// 诊断串含解析到的 group 与 entitled 标记，横幅可定案。
    func testAppGroupDiagnosticShape() {
        let diagnostic = Configuration.appGroupDiagnostic
        XCTAssertTrue(diagnostic.contains("group=\(Configuration.appGroupIdentifier)"))
        XCTAssertTrue(diagnostic.contains("entitled=["))
        XCTAssertTrue(diagnostic.contains("container="))
        XCTAssertTrue(diagnostic.contains("writable="))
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

    // MARK: - ObjC 侧 appGroupID 选择（多任务客人启动）

    /// LiveProcess appex 被授权裸值 group、其容器为空，宿主
    /// 客人实际装在 team 后缀 group 的 LiveStore/Applications
    /// 下：持有客人根的容器胜出，不得选空容器（否则多任务
    /// 启动重组共享路径指向空容器，报 bundle not found，
    /// 单任务在宿主进程却正常）。
    func testObjCSelectPrefersContainerHoldingGuestRoot() {
        let selected = LCSharedUtils.selectAppGroupID(
            withBase: base,
            entitled: [base],
            candidatePaths: [
                base: "/private/var/mobile/Containers/Shared/AppGroup/BARE",
                suffixed: "/private/var/mobile/Containers/Shared/AppGroup/SUFFIXED",
            ],
            markerGroupIDs: [suffixed]
        )
        XCTAssertEqual(selected, suffixed)
    }

    /// 无客人根标记时以本进程 entitlements 为准（与 Swift
    /// 侧 resolveAppGroupIdentifier 同口径），无关 group 忽略。
    func testObjCSelectFallsBackToEntitled() {
        let selected = LCSharedUtils.selectAppGroupID(
            withBase: base,
            entitled: ["group.com.example.other", suffixed],
            candidatePaths: [
                base: "/tmp/bare",
                suffixed: "/tmp/suffixed",
            ],
            markerGroupIDs: []
        )
        XCTAssertEqual(selected, suffixed)
    }

    /// entitlements 读不到且无标记：第一个有容器的候选
    /// （裸值排序在前）；全无容器回落裸值，不造新标识。
    func testObjCSelectNoEntitlementNoMarker() {
        XCTAssertEqual(
            LCSharedUtils.selectAppGroupID(
                withBase: base, entitled: [],
                candidatePaths: [suffixed: "/tmp/suffixed"],
                markerGroupIDs: []
            ),
            suffixed
        )
        XCTAssertEqual(
            LCSharedUtils.selectAppGroupID(
                withBase: base, entitled: [],
                candidatePaths: [:], markerGroupIDs: []
            ),
            base
        )
    }
}

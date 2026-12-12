// AutoLoopbackDecisionTests.swift — 自动开启回环判定层测试
//
// 覆盖 `AutoLoopbackDecision` 纯函数矩阵（开关关旧判定、
// 开 + 全绿绿色线优先、开 + 配对已加载 + 网络可达黄色、
// 配对未加载 / 网络不可达不放宽、蜂窝导入源不放宽、
// Wi-Fi 放宽）、`AutoLoopbackFinishAction` 容错解析与
// 原始值持久化往返，以及侧载门控放宽时跳过健康红锁、
// 保留 3 上限锁。
//
// 只测本层纯函数与解析，不依赖 Configuration 的自动
// 回环新字段（持久化往返以 UserDefaults 存原始值模拟）。

import Foundation
import XCTest

@testable import LiveStore

final class AutoLoopbackDecisionTests: XCTestCase {

    private func inputs(
        verdict: HealthVerdict,
        pairingLoaded: Bool = true,
        networkReachable: Bool = true,
        networkKind: NetworkEnvironmentKind = .wifi
    ) -> AutoLoopbackInputs {
        AutoLoopbackInputs(
            verdict: verdict,
            pairingFileLoaded: pairingLoaded,
            networkReachable: networkReachable,
            networkKind: networkKind
        )
    }

    // MARK: - 开关关：旧判定不变

    func testDisabledKeepsOriginalVerdictAndNeverRelaxes() {
        for verdict in [HealthVerdict.unknown, .healthy, .degraded, .unhealthy] {
            for kind in NetworkEnvironmentKind.allCases {
                let input = inputs(verdict: verdict, networkKind: kind)
                XCTAssertEqual(
                    AutoLoopbackDecision.displayVerdict(enabled: false, inputs: input),
                    verdict,
                    "verdict=\(verdict) kind=\(kind)"
                )
                XCTAssertFalse(
                    AutoLoopbackDecision.needsLoopbackJump(enabled: false, inputs: input),
                    "verdict=\(verdict) kind=\(kind)"
                )
                XCTAssertFalse(
                    AutoLoopbackDecision.importSourceRelaxed(enabled: false, inputs: input),
                    "verdict=\(verdict) kind=\(kind)"
                )
            }
        }
    }

    // MARK: - 开关开 + 全绿：绿色线优先

    func testEnabledHealthyStaysGreenWithoutJump() {
        for kind in NetworkEnvironmentKind.allCases {
            let input = inputs(verdict: .healthy, networkKind: kind)
            XCTAssertEqual(
                AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
                .healthy
            )
            XCTAssertFalse(
                AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input)
            )
            XCTAssertFalse(
                AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: input)
            )
        }
    }

    // MARK: - 开关开 + 不绿 + 配对已加载 + 网络可达：黄色

    func testEnabledUnhealthyWithPairingAndNetworkIsDegraded() {
        for verdict in [HealthVerdict.unhealthy, .degraded] {
            let input = inputs(verdict: verdict)
            XCTAssertEqual(
                AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
                .degraded,
                "verdict=\(verdict)"
            )
            XCTAssertTrue(
                AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input),
                "verdict=\(verdict)"
            )
        }
    }

    /// 未评估（.unknown）不放宽：没测过不假定可转跳。
    func testEnabledUnknownIsNotRelaxed() {
        let input = inputs(verdict: .unknown)
        XCTAssertEqual(
            AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
            .unknown
        )
        XCTAssertFalse(
            AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input)
        )
        XCTAssertFalse(
            AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: input)
        )
    }

    // MARK: - 前提不满足不放宽

    func testPairingNotLoadedIsNotRelaxed() {
        let input = inputs(verdict: .unhealthy, pairingLoaded: false)
        XCTAssertEqual(
            AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
            .unhealthy
        )
        XCTAssertFalse(
            AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input)
        )
        XCTAssertFalse(
            AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: input)
        )
    }

    func testNetworkUnreachableIsNotRelaxed() {
        let input = inputs(verdict: .unhealthy, networkReachable: false)
        XCTAssertEqual(
            AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
            .unhealthy
        )
        XCTAssertFalse(
            AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input)
        )
        XCTAssertFalse(
            AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: input)
        )
    }

    // MARK: - 导入 / 源按钮：Wi-Fi 放宽，蜂窝仍灰

    func testImportSourceRelaxedOnlyOnWiFi() {
        let wifi = inputs(verdict: .unhealthy, networkKind: .wifi)
        XCTAssertTrue(
            AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: wifi)
        )

        for kind in [NetworkEnvironmentKind.cellular, .unknown] {
            let input = inputs(verdict: .unhealthy, networkKind: kind)
            // 黄色呈现与转跳需求不分网络种类；只有导入 /
            // 源按钮的放宽限 Wi-Fi。
            XCTAssertEqual(
                AutoLoopbackDecision.displayVerdict(enabled: true, inputs: input),
                .degraded,
                "kind=\(kind)"
            )
            XCTAssertTrue(
                AutoLoopbackDecision.needsLoopbackJump(enabled: true, inputs: input),
                "kind=\(kind)"
            )
            XCTAssertFalse(
                AutoLoopbackDecision.importSourceRelaxed(enabled: true, inputs: input),
                "kind=\(kind)"
            )
        }
    }

    // MARK: - 结束动作解析与持久化往返

    func testFinishActionParsingFallsBackToCloseLoopback() {
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: "closeLoopback"),
            .closeLoopback
        )
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: "openProxy"),
            .openProxy
        )
        for raw in [nil, "", "unknown", "OpenProxy", "close"] {
            XCTAssertEqual(
                AutoLoopbackFinishAction.parse(rawValue: raw),
                .closeLoopback,
                "raw=\(String(describing: raw))"
            )
            XCTAssertEqual(
                AutoLoopbackFinishAction(persistedRawValue: raw),
                .closeLoopback,
                "raw=\(String(describing: raw))"
            )
        }
    }

    func testFinishActionRawValuePersistenceRoundTrip() throws {
        let suiteName = "livestore-auto-loopback-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "autoLoopbackFinishAction"

        // 未写入（首次 / 旧版本无此键）→ 默认关闭回环。
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: defaults.string(forKey: key)),
            .closeLoopback
        )
        for action in AutoLoopbackFinishAction.allCases {
            defaults.set(action.rawValue, forKey: key)
            XCTAssertEqual(
                AutoLoopbackFinishAction.parse(
                    rawValue: defaults.string(forKey: key)
                ),
                action
            )
        }
        // 损坏值 → 回落默认，不误开代理。
        defaults.set("garbage", forKey: key)
        XCTAssertEqual(
            AutoLoopbackFinishAction.parse(rawValue: defaults.string(forKey: key)),
            .closeLoopback
        )
    }

    // MARK: - 侧载门控放宽

    /// 放宽时跳过健康红锁；3 上限锁保留；不放宽时旧判定。
    func testSideloadGateRelaxedSkipsHealthRedButKeepsLimit() async throws {
        let suiteName = "livestore-auto-loopback-\(UUID().uuidString)"
        defer {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(
                forName: suiteName
            )
        }
        let configuration = Configuration(
            standard: UserDefaults(suiteName: suiteName)!,
            appGroup: nil
        )
        configuration.accountTeamIsFree = true

        // 无数据库（计数未知）：放宽后健康红放行，
        // 不放宽仍健康红锁。
        let noDatabaseResolver = InstallTargetResolver(
            configuration: configuration, database: nil
        )
        var gate = await noDatabaseResolver.sideloadGate(
            healthVerdict: .unhealthy, autoLoopbackRelaxed: true
        )
        XCTAssertEqual(gate, SideloadGate(allowed: true))
        gate = await noDatabaseResolver.sideloadGate(
            healthVerdict: .unhealthy, autoLoopbackRelaxed: false
        )
        XCTAssertEqual(
            gate, SideloadGate(allowed: false, reason: .healthRed)
        )
        // 默认参数（旧调用）判定不变。
        gate = await noDatabaseResolver.sideloadGate(healthVerdict: .unhealthy)
        XCTAssertEqual(
            gate, SideloadGate(allowed: false, reason: .healthRed)
        )

        // 免费帐户已满 3 个：放宽只跳健康红，上限锁保留。
        let database = try DatabaseStack(inMemory: true)
        for index in 0..<SideloadLimit.maxActiveSideloadedApps {
            try await database.recordInstallation(InstallationRecord(
                taskIdentifier: UUID().uuidString,
                bundleIdentifier: "com.example.autoloopback\(index)",
                target: .sideloaded,
                installedAt: Date()
            ))
        }
        let resolver = InstallTargetResolver(
            configuration: configuration, database: database
        )
        gate = await resolver.sideloadGate(
            healthVerdict: .unhealthy, autoLoopbackRelaxed: true
        )
        XCTAssertEqual(
            gate, SideloadGate(allowed: false, reason: .limitReached)
        )
    }
}

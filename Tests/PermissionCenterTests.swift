// PermissionCenterTests.swift — LiveStore 权限方案（srv 2026-12-10）
//
// 覆盖：四项权限状态映射（通知系统状态 / Face ID 探测+记录 / 定位 rawValue /
// 本地网络触发+发现）、点按动作映射、首启引导判定与完成
// 标记、触发记录落盘。真实系统弹窗 / 浏览 / 验证待真机复验。

import Foundation
import UserNotifications
import XCTest

@testable import LiveStore

final class PermissionCenterTests: XCTestCase {

    // MARK: - 通知状态映射

    func testNotificationStatusMapping() {
        XCTAssertEqual(
            PermissionCenter.status(for: .authorized), .authorized)
        XCTAssertEqual(
            PermissionCenter.status(for: .provisional), .authorized)
        XCTAssertEqual(
            PermissionCenter.status(for: .ephemeral), .authorized)
        XCTAssertEqual(PermissionCenter.status(for: .denied), .denied)
        XCTAssertEqual(
            PermissionCenter.status(for: .notDetermined), .notDetermined)
    }

    // MARK: - Face ID 状态映射

    func testFaceIDStatusMapping() {
        // 不可用：无硬件 / 未录入 / 未设密码（记录不掩盖）。
        for availability in [
            PermissionDecision.FaceIDAvailability.noBiometry,
            .notEnrolled,
            .passcodeNotSet,
        ] {
            XCTAssertEqual(
                PermissionDecision.faceIDStatus(
                    availability: availability,
                    hasRequested: true,
                    hasSucceeded: true
                ),
                .unavailable
            )
        }
        XCTAssertEqual(
            PermissionDecision.faceIDStatus(
                availability: .lockout,
                hasRequested: true,
                hasSucceeded: true
            ),
            .restricted
        )
        // 本 App Face ID 开关被关：旧成功记录不掩盖已拒绝。
        XCTAssertEqual(
            PermissionDecision.faceIDStatus(
                availability: .appDenied,
                hasRequested: true,
                hasSucceeded: true
            ),
            .denied
        )
        // 可用 + 从未触发 = 未请求。
        XCTAssertEqual(
            PermissionDecision.faceIDStatus(
                availability: .available,
                hasRequested: false,
                hasSucceeded: false
            ),
            .notDetermined
        )
        // 可用 + 生物识别成功过 = 已授权。
        XCTAssertEqual(
            PermissionDecision.faceIDStatus(
                availability: .available,
                hasRequested: true,
                hasSucceeded: true
            ),
            .authorized
        )
        // 可用 + 触发过无成功（取消 / 密码回退）= 无法确认，
        // 不误报已拒绝或已授权。
        XCTAssertEqual(
            PermissionDecision.faceIDStatus(
                availability: .available,
                hasRequested: true,
                hasSucceeded: false
            ),
            .unknown
        )
    }

    // MARK: - 本地网络状态映射

    func testLocalNetworkStatusMapping() {
        XCTAssertEqual(
            PermissionDecision.localNetworkStatus(
                hasTriggered: false, lastDiscoveredCount: nil
            ),
            .notDetermined
        )
        // 发现到服务即已授权证据。
        XCTAssertEqual(
            PermissionDecision.localNetworkStatus(
                hasTriggered: true, lastDiscoveredCount: 2
            ),
            .authorized
        )
        // 触发后未发现：无法确认，不伪造已拒绝 / 已授权。
        XCTAssertEqual(
            PermissionDecision.localNetworkStatus(
                hasTriggered: true, lastDiscoveredCount: 0
            ),
            .unknown
        )
        XCTAssertEqual(
            PermissionDecision.localNetworkStatus(
                hasTriggered: true, lastDiscoveredCount: nil
            ),
            .unknown
        )
    }

    // MARK: - 定位状态映射（CLAuthorizationStatus rawValue）

    func testLocationStatusMapping() {
        // 0 未决定 / 2 已拒绝 / 1 受限 / 3 始终允许。
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 0),
            .notDetermined
        )
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 2),
            .denied
        )
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 1),
            .restricted
        )
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 3),
            .authorized
        )
        // 4 使用期间：保活需始终，映射无法确认，点按请求升级。
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 4),
            .unknown
        )
        XCTAssertEqual(
            PermissionDecision.tapAction(
                for: PermissionDecision.locationStatus(
                    authorizationRawValue: 4
                )
            ),
            .request
        )
        // 未知 rawValue 按未决定，不假装已授权 / 已拒绝。
        XCTAssertEqual(
            PermissionDecision.locationStatus(authorizationRawValue: 99),
            .notDetermined
        )
    }

    // MARK: - 点按动作映射

    func testTapActionMapping() {
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .notDetermined), .request)
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .unknown), .request)
        // 已拒绝 / 受限系统不再弹窗，只能去系统设置开启。
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .denied), .openSettings)
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .restricted), .openSettings)
        // 已授权去系统设置管理。
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .authorized), .openSettings)
        XCTAssertEqual(
            PermissionDecision.tapAction(for: .unavailable), .none)
    }

    // MARK: - 首启引导判定

    func testOnboardingDecision() {
        // 真首次启动：未完成 + 通知未决定 → 呈现。
        XCTAssertTrue(PermissionDecision.shouldShowOnboarding(
            completed: false, notificationStatus: .notDetermined))
        // 已完成 / 跳过后不再呈现（拒绝也不每次弹）。
        XCTAssertFalse(PermissionDecision.shouldShowOnboarding(
            completed: true, notificationStatus: .notDetermined))
        // 存量用户升级：通知已决定不补弹引导。
        XCTAssertFalse(PermissionDecision.shouldShowOnboarding(
            completed: false, notificationStatus: .authorized))
        XCTAssertFalse(PermissionDecision.shouldShowOnboarding(
            completed: false, notificationStatus: .denied))
    }

    // MARK: - 记录落盘（隔离 suite）

    func testRecordStorePersistence() throws {
        let suiteName = "permission-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PermissionRecordStore(defaults: defaults)

        XCTAssertFalse(store.onboardingCompleted)
        store.onboardingCompleted = true
        XCTAssertTrue(
            PermissionRecordStore(defaults: defaults).onboardingCompleted)

        XCTAssertFalse(store.faceIDHasRequested)
        store.recordFaceIDAttempt(succeeded: false)
        XCTAssertTrue(store.faceIDHasRequested)
        XCTAssertFalse(store.faceIDHasSucceeded)
        store.recordFaceIDAttempt(succeeded: true)
        XCTAssertTrue(store.faceIDHasSucceeded)

        XCTAssertFalse(store.localNetworkHasTriggered)
        XCTAssertNil(store.localNetworkLastDiscoveredCount)
        // 无结论触发只记触发，不写发现数。
        store.recordLocalNetworkTrigger(discoveredCount: nil)
        XCTAssertTrue(store.localNetworkHasTriggered)
        XCTAssertNil(store.localNetworkLastDiscoveredCount)
        store.recordLocalNetworkTrigger(discoveredCount: 3)
        XCTAssertEqual(store.localNetworkLastDiscoveredCount, 3)
        // 后续无结论触发不覆盖发现证据。
        store.recordLocalNetworkTrigger(discoveredCount: nil)
        XCTAssertEqual(store.localNetworkLastDiscoveredCount, 3)
    }
}

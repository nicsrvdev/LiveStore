// ExtensionProfileModeTests.swift — 扩展描述文件模式识别测试
//
// 覆盖侧载两种模式在刷新管线层的统一决策：
// - 证据识别（ExtensionProfileMode.resolve）：扩展内嵌
//   profile 与主相同 = 共用主 profile（Keep App
//   Extensions）；与扩展自身相同 = 单独注册；缺失 /
//   通配 / 对不上 = unknown。
// - 取 profile 规划（ProfileFetchPlanner）：共用 → 跳过
//   不注册不占额度；单独 → 注册 / 复用逐个下载；未知 →
//   门户已注册才复用，未注册保守跳过绝不新建。宿主与
//   普通侧载共用同一规划（目标组装见 HostSelfEntryTests）。

import Foundation
import XCTest

@testable import LiveStore

final class ExtensionProfileModeTests: XCTestCase {

    // MARK: 证据识别

    func testResolveSharedWhenExtensionProfileMatchesMain() {
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app.TEAMID1234",
                mainProfileBundleIdentifier: "com.example.app.TEAMID1234",
                extensionBundleIdentifier: "com.example.app.TEAMID1234.widget",
                extensionProfileBundleIdentifier: "com.example.app.TEAMID1234"
            ),
            .sharedMainProfile
        )
        // 主 profile ID 读不到时与主 Bundle ID 相同也算共用。
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app",
                mainProfileBundleIdentifier: nil,
                extensionBundleIdentifier: "com.example.app.widget",
                extensionProfileBundleIdentifier: "COM.EXAMPLE.APP"
            ),
            .sharedMainProfile
        )
    }

    func testResolveSeparateWhenExtensionProfileMatchesExtension() {
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app.TEAMID1234",
                mainProfileBundleIdentifier: "com.example.app.TEAMID1234",
                extensionBundleIdentifier: "com.example.app.TEAMID1234.widget",
                extensionProfileBundleIdentifier: "com.example.app.TEAMID1234.widget"
            ),
            .separate
        )
    }

    func testResolveUnknownWithoutReliableEvidence() {
        // 扩展无内嵌 profile。
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app",
                mainProfileBundleIdentifier: "com.example.app",
                extensionBundleIdentifier: "com.example.app.widget",
                extensionProfileBundleIdentifier: nil
            ),
            .unknown
        )
        // 通配 profile 不能判定模式。
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app",
                mainProfileBundleIdentifier: "com.example.app",
                extensionBundleIdentifier: "com.example.app.widget",
                extensionProfileBundleIdentifier: "*"
            ),
            .unknown
        )
        // profile 对不上主与扩展任何一方（他人 / 旧包残留）。
        XCTAssertEqual(
            ExtensionProfileMode.resolve(
                mainBundleIdentifier: "com.example.app",
                mainProfileBundleIdentifier: "com.example.app",
                extensionBundleIdentifier: "com.example.app.widget",
                extensionProfileBundleIdentifier: "com.other.app.widget"
            ),
            .unknown
        )
    }

    // MARK: 取 profile 规划

    private func action(
        _ target: ProvisioningProfileFetchTarget,
        registered: [String] = []
    ) -> ProfileFetchPlanner.Action {
        ProfileFetchPlanner.action(
            for: target,
            mainBundleIdentifier: "com.example.app",
            registeredBundleIdentifiers: registered,
            teamIdentifier: "TEAMID1234"
        )
    }

    func testPlannerMainAndSeparateRegisterOrReuse() {
        // 主应用：未注册也新建（刷新本体）。
        XCTAssertEqual(
            action(.mainApp("com.example.app")), .registerOrReuse
        )
        // 单独注册扩展：未注册也逐个新建自己的 App ID。
        XCTAssertEqual(
            action(.appExtension("com.example.app.widget", mode: .separate)),
            .registerOrReuse
        )
        XCTAssertEqual(
            action(
                .appExtension("com.example.app.widget", mode: .separate),
                registered: ["com.example.app.TEAMID1234.widget"]
            ),
            .registerOrReuse
        )
    }

    func testPlannerSharedSkipsEvenWhenRegistered() {
        // 共用主 profile：不取、不注册；门户上恰有同名
        // App ID（历史单独注册残留）也不取，避免注入
        // 与扩展 entitlements 不匹配的 profile。
        XCTAssertEqual(
            action(.appExtension(
                "com.example.app.widget", mode: .sharedMainProfile
            )),
            .skipSharedMainProfile
        )
        XCTAssertEqual(
            action(
                .appExtension(
                    "com.example.app.widget", mode: .sharedMainProfile
                ),
                registered: ["com.example.app.TEAMID1234.widget"]
            ),
            .skipSharedMainProfile
        )
    }

    func testPlannerUnknownReusesOnlyWhenAlreadyRegistered() {
        // 未知 + 门户已有重签形态 App ID（安装时单独
        // 注册过）：复用下载，不占新额度。
        XCTAssertEqual(
            action(
                .appExtension("com.example.app.widget", mode: .unknown),
                registered: ["com.example.app.TEAMID1234.widget"]
            ),
            .reuseRegisteredOnly
        )
        // 未知 + 门户已有原始形态 App ID：同样复用。
        XCTAssertEqual(
            action(
                .appExtension("com.example.app.widget", mode: .unknown),
                registered: ["com.example.app.widget"]
            ),
            .reuseRegisteredOnly
        )
        // 未知 + 未注册：保守按共用跳过，绝不新建占额度。
        XCTAssertEqual(
            action(.appExtension("com.example.app.widget", mode: .unknown)),
            .skipUnregisteredUnknown
        )
        XCTAssertEqual(
            action(
                .appExtension("com.example.app.widget", mode: .unknown),
                registered: ["com.example.app.TEAMID1234"]
            ),
            .skipUnregisteredUnknown
        )
    }
}

// AppGroupProvisioningTests.swift — App Group 分配规划测试
//
// 覆盖 AppGroupProvisioningPlanner 纯逻辑：declared +
// teamID → adjusted（补后缀 / 已带不重复 / 去重 / 空跳过 /
// 占位符跳过并标记）、宿主判定（原始 / 重签形态，扩展不
// 误判）与宿主恒确保裸 group 在列、entitlements 声明读取
// 与 profile application-groups 缺失判别、门户 name 清洗；
// 以及 AppFeatureProvisioningPlanner：声明映射 / allowed
// 过滤（免费 vs 付费）/ mandatory / dropped 与 unmapped /
// needsUpdate / 刷新合并当前值 / 未知团队保守回落。
// 门户调用接线（fetch 缓存 / add / assign / updateAppID /
// 失败抛错）在 SideSignAdapterImpl，无门户替身不在此测。

import Foundation
import XCTest

@testable import LiveStore

final class AppGroupProvisioningTests: XCTestCase {

    private let team = "ABCDE12345"
    private let base = "group.com.nicsrvdev.livestore"
    private var adjustedBase: String { base + "." + team }

    // MARK: - 常量同源

    func testHostConstants() {
        XCTAssertEqual(
            AppGroupProvisioningPlanner.hostBundleIdentifier,
            "com.livestore.app"
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.hostBaseAppGroupIdentifier,
            base
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.hostBaseAppGroupIdentifier,
            Configuration.baseAppGroupIdentifier
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner
                .applicationGroupsEntitlementKey,
            "com.apple.security.application-groups"
        )
    }

    // MARK: - 宿主判定

    func testIsHostOriginalAndResigned() {
        XCTAssertTrue(AppGroupProvisioningPlanner
            .isHostBundleIdentifier(
                "com.livestore.app", teamIdentifier: team
            ))
        XCTAssertTrue(AppGroupProvisioningPlanner
            .isHostBundleIdentifier(
                "com.livestore.app." + team, teamIdentifier: team
            ))
        // 大小写不敏感、首尾空白容忍。
        XCTAssertTrue(AppGroupProvisioningPlanner
            .isHostBundleIdentifier(
                " COM.LiveStore.App." + team.lowercased() + " ",
                teamIdentifier: team
            ))
        // 团队为空只认原始 ID。
        XCTAssertTrue(AppGroupProvisioningPlanner
            .isHostBundleIdentifier(
                "com.livestore.app", teamIdentifier: ""
            ))
    }

    func testIsHostRejectsExtensionsAndOthers() {
        for bundleID in [
            "com.livestore.app.widget",
            "com.livestore.app." + team + ".widget",
            "com.livestore.app.LiveProcess",
            // 别的团队后缀不是本团队重签形态。
            "com.livestore.app.ZZZZZ99999",
            "com.example.app",
            "com.example.app." + team,
            "",
            "com.livestore.appextra",
        ] {
            XCTAssertFalse(
                AppGroupProvisioningPlanner.isHostBundleIdentifier(
                    bundleID, teamIdentifier: team
                ),
                "\(bundleID) 不应判为宿主"
            )
        }
        // 团队为空时重签形态不猜。
        XCTAssertFalse(AppGroupProvisioningPlanner
            .isHostBundleIdentifier(
                "com.livestore.app." + team, teamIdentifier: ""
            ))
    }

    // MARK: - adjusted 单值

    func testAdjustedAppendsTeamSuffix() {
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                "group.com.example.app", teamIdentifier: team
            ),
            "group.com.example.app." + team
        )
        // 首尾空白先去。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                "  group.com.example.app \n", teamIdentifier: team
            ),
            "group.com.example.app." + team
        )
    }

    func testAdjustedKeepsExistingTeamSuffix() {
        let already = "group.com.example.app." + team
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                already, teamIdentifier: team
            ),
            already
        )
        // 后缀大小写不同也算已带，原样保留不双重追加。
        let lowerSuffix = "group.com.example.app." + team.lowercased()
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                lowerSuffix, teamIdentifier: team
            ),
            lowerSuffix
        )
        // 别的团队后缀不是本团队后缀，照常追加。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                "group.com.example.app.ZZZZZ99999",
                teamIdentifier: team
            ),
            "group.com.example.app.ZZZZZ99999." + team
        )
    }

    func testAdjustedRejectsEmptyAndPlaceholder() {
        XCTAssertNil(AppGroupProvisioningPlanner
            .adjustedGroupIdentifier("", teamIdentifier: team))
        XCTAssertNil(AppGroupProvisioningPlanner
            .adjustedGroupIdentifier("   ", teamIdentifier: team))
        XCTAssertNil(AppGroupProvisioningPlanner
            .adjustedGroupIdentifier(
                "$(APP_GROUP_LIVESTORE)", teamIdentifier: team
            ))
        XCTAssertNil(AppGroupProvisioningPlanner
            .adjustedGroupIdentifier(
                "group.$(TEAM).app", teamIdentifier: team
            ))
    }

    func testAdjustedEmptyTeamKeepsDeclared() {
        XCTAssertEqual(
            AppGroupProvisioningPlanner.adjustedGroupIdentifier(
                "group.com.example.app", teamIdentifier: ""
            ),
            "group.com.example.app"
        )
    }

    func testContainsPlaceholder() {
        XCTAssertTrue(AppGroupProvisioningPlanner
            .containsPlaceholder("$(APP_GROUP_IDENTIFIER)"))
        XCTAssertFalse(AppGroupProvisioningPlanner
            .containsPlaceholder("group.com.example.app"))
        XCTAssertFalse(AppGroupProvisioningPlanner
            .containsPlaceholder("group.com.example.$app"))
    }

    // MARK: - plan：非宿主

    func testPlanNonHostAdjustsDeclaredInOrder() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.example.app",
            declaredGroups: [
                "group.com.example.app",
                "group.com.example.shared." + team,
            ],
            teamIdentifier: team
        )
        XCTAssertFalse(plan.isHost)
        XCTAssertNil(plan.expectedHostGroup)
        XCTAssertEqual(plan.adjustedGroups, [
            "group.com.example.app." + team,
            "group.com.example.shared." + team,
        ])
        XCTAssertTrue(plan.skippedPlaceholders.isEmpty)
        XCTAssertEqual(plan.bundleIdentifier, "com.example.app")
        XCTAssertEqual(plan.declaredGroups.count, 2)
    }

    func testPlanNonHostNoDeclaredIsEmpty() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.example.app",
            declaredGroups: [],
            teamIdentifier: team
        )
        XCTAssertTrue(plan.adjustedGroups.isEmpty)
        XCTAssertTrue(plan.skippedPlaceholders.isEmpty)
    }

    func testPlanDedupesCaseInsensitivelyKeepingFirst() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.example.app",
            declaredGroups: [
                "group.com.example.app",
                // 调整后与首项相同（已带后缀形）。
                "group.com.example.app." + team,
                // 大小写不同仍去重。
                "GROUP.COM.EXAMPLE.APP",
                "group.com.example.other",
                "group.com.example.other." + team.lowercased(),
            ],
            teamIdentifier: team
        )
        XCTAssertEqual(plan.adjustedGroups, [
            "group.com.example.app." + team,
            "group.com.example.other." + team,
        ])
    }

    func testPlanSkipsEmptyAndMarksPlaceholders() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.example.app",
            declaredGroups: [
                "",
                "   ",
                "$(APP_GROUP_IDENTIFIER)",
                "group.com.example.app",
                // 占位符去重（大小写不敏感）。
                "$(app_group_identifier)",
                "group.$(TEAM).x",
            ],
            teamIdentifier: team
        )
        XCTAssertEqual(plan.adjustedGroups, [
            "group.com.example.app." + team,
        ])
        XCTAssertEqual(plan.skippedPlaceholders, [
            "$(APP_GROUP_IDENTIFIER)",
            "group.$(TEAM).x",
        ])
    }

    func testPlanPlaceholderOnlyNonHostIsEmptyButMarked() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.example.app",
            declaredGroups: ["$(APP_GROUP)"],
            teamIdentifier: team
        )
        XCTAssertTrue(plan.adjustedGroups.isEmpty)
        XCTAssertEqual(plan.skippedPlaceholders, ["$(APP_GROUP)"])
    }

    // MARK: - plan：宿主恒确保裸 group

    func testPlanHostDeclaredBaseAdjusts() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app",
            declaredGroups: [base],
            teamIdentifier: team
        )
        XCTAssertTrue(plan.isHost)
        XCTAssertEqual(plan.adjustedGroups, [adjustedBase])
        XCTAssertEqual(plan.expectedHostGroup, adjustedBase)
    }

    func testPlanHostResignedIDDeclaredSuffixedNotDoubled() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app." + team,
            declaredGroups: [adjustedBase],
            teamIdentifier: team
        )
        XCTAssertTrue(plan.isHost)
        XCTAssertEqual(plan.adjustedGroups, [adjustedBase])
        XCTAssertEqual(plan.expectedHostGroup, adjustedBase)
    }

    func testPlanHostNoDeclaredStillEnsuresBase() {
        // 刷新路径 / 包内 entitlements 读不到 group 时
        // 宿主仍必须分配裸 group 的调整形。
        for bundleID in [
            "com.livestore.app",
            "com.livestore.app." + team,
        ] {
            let plan = AppGroupProvisioningPlanner.plan(
                bundleIdentifier: bundleID,
                declaredGroups: [],
                teamIdentifier: team
            )
            XCTAssertTrue(plan.isHost)
            XCTAssertEqual(plan.adjustedGroups, [adjustedBase])
            XCTAssertEqual(plan.expectedHostGroup, adjustedBase)
        }
    }

    func testPlanHostPlaceholderOnlyStillEnsuresBase() {
        // entitlements 未展开时声明是占位符：跳过并标记，
        // 但宿主裸 group 仍补上，不放弃分配。
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app",
            declaredGroups: ["$(APP_GROUP_LIVESTORE)"],
            teamIdentifier: team
        )
        XCTAssertEqual(plan.adjustedGroups, [adjustedBase])
        XCTAssertEqual(
            plan.skippedPlaceholders, ["$(APP_GROUP_LIVESTORE)"]
        )
    }

    func testPlanHostKeepsOtherDeclaredGroups() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app",
            declaredGroups: ["group.com.example.extra", base],
            teamIdentifier: team
        )
        XCTAssertEqual(plan.adjustedGroups, [
            "group.com.example.extra." + team,
            adjustedBase,
        ])
    }

    func testPlanHostExtensionDoesNotEnsureBase() {
        // 宿主扩展不是宿主：无声明不凭空分配裸 group
        // （共用主 profile 时主 profile 带 group）。
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app." + team + ".widget",
            declaredGroups: [],
            teamIdentifier: team
        )
        XCTAssertFalse(plan.isHost)
        XCTAssertTrue(plan.adjustedGroups.isEmpty)
        XCTAssertNil(plan.expectedHostGroup)
    }

    func testPlanHostEmptyTeamEnsuresBareBase() {
        let plan = AppGroupProvisioningPlanner.plan(
            bundleIdentifier: "com.livestore.app",
            declaredGroups: [],
            teamIdentifier: ""
        )
        XCTAssertEqual(plan.adjustedGroups, [base])
        XCTAssertEqual(plan.expectedHostGroup, base)
    }

    // MARK: - entitlements 读取

    func testDeclaredGroupsFromEntitlements() {
        let key = AppGroupProvisioningPlanner
            .applicationGroupsEntitlementKey
        XCTAssertEqual(
            AppGroupProvisioningPlanner.declaredGroups(
                entitlements: [key: [base, "group.com.example.app"]]
            ),
            [base, "group.com.example.app"]
        )
        // 键缺失 / 空字典：无声明。
        XCTAssertTrue(AppGroupProvisioningPlanner
            .declaredGroups(entitlements: [:]).isEmpty)
        XCTAssertTrue(AppGroupProvisioningPlanner
            .declaredGroups(
                entitlements: ["application-identifier": "x"]
            ).isEmpty)
        // 单个字符串按单元素。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.declaredGroups(
                entitlements: [key: base]
            ),
            [base]
        )
        // 混入非字符串只取字符串，不整组丢弃。
        let mixed: [any Sendable] = [base, 42, "group.com.example.app"]
        XCTAssertEqual(
            AppGroupProvisioningPlanner.declaredGroups(
                entitlements: [key: mixed]
            ),
            [base, "group.com.example.app"]
        )
        // 类型不对：无声明，不猜。
        XCTAssertTrue(AppGroupProvisioningPlanner
            .declaredGroups(entitlements: [key: 42]).isEmpty)
    }

    func testProfileApplicationGroupsDistinguishesMissing() {
        let key = AppGroupProvisioningPlanner
            .applicationGroupsEntitlementKey
        // 键缺失 → nil（profile 没带 group）。
        XCTAssertNil(AppGroupProvisioningPlanner
            .profileApplicationGroups(entitlements: [:]))
        // 键在有值 → 值。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.profileApplicationGroups(
                entitlements: [key: [adjustedBase]]
            ),
            [adjustedBase]
        )
        // 键在但为空 / 类型不对 → 空数组（与缺失区分）。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.profileApplicationGroups(
                entitlements: [key: [String]()]
            ),
            []
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.profileApplicationGroups(
                entitlements: [key: 42]
            ),
            []
        )
    }

    func testStringListEntitlementKeychain() {
        XCTAssertNil(AppGroupProvisioningPlanner
            .stringListEntitlement(
                "keychain-access-groups", entitlements: [:]
            ))
        XCTAssertEqual(
            AppGroupProvisioningPlanner.stringListEntitlement(
                "keychain-access-groups",
                entitlements: [
                    "keychain-access-groups": ["ABCDE12345.*"]
                ]
            ),
            ["ABCDE12345.*"]
        )
    }

    // MARK: - 门户 name 清洗

    func testPortalGroupNameSanitized() {
        let name = AppGroupProvisioningPlanner.portalGroupName(
            forAdjustedGroupIdentifier: adjustedBase
        )
        XCTAssertEqual(
            name,
            "LiveStore group com nicsrvdev livestore " + team
        )
        // 只许字母 / 数字 / 空格。
        XCTAssertTrue(name.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39)
                || ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || $0 == " "
        })
    }

    func testPortalGroupNameFoldsHyphensAndTruncates() {
        let name = AppGroupProvisioningPlanner.portalGroupName(
            forAdjustedGroupIdentifier:
                "group.com.example.my-app." + team
        )
        XCTAssertEqual(
            name,
            "LiveStore group com example my app " + team
        )
        let long = AppGroupProvisioningPlanner.portalGroupName(
            forAdjustedGroupIdentifier:
                "group." + String(repeating: "a", count: 80)
        )
        XCTAssertFalse(long.isEmpty)
        XCTAssertLessThanOrEqual(
            long.count, AppIDNameSanitizer.maximumLength
        )
    }
}

final class AppFeatureProvisioningTests: XCTestCase {

    private let team = "ABCDE12345"
    private let base = "group.com.nicsrvdev.livestore"
    private var adjustedBase: String { base + "." + team }

    /// 宿主 entitlements 声明形态（Resources/
    /// LiveStore.entitlements 展开后）。
    private var hostEntitlements: [String: any Sendable] {
        [
            "application-identifier":
                "ABCDE12345.com.livestore.app",
            "com.apple.developer.healthkit": true,
            "com.apple.developer.healthkit.access": [
                "health-records"
            ],
            "com.apple.developer.healthkit.background-delivery": true,
            "com.apple.developer.kernel.increased-memory-limit": true,
            "com.apple.developer.team-identifier": "ABCDE12345",
            "com.apple.security.application-groups": [
                "group.com.nicsrvdev.livestore"
            ],
            "get-task-allow": true,
            "keychain-access-groups": [
                "ABCDE12345.com.nicsrvdev.livestore.shared"
            ],
        ]
    }

    // MARK: - 宿主声明：免费 vs 付费

    func testHostFreeTeamOnlyAppGroupsEnabled() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: hostEntitlements,
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        // 免费 allowed 只有 appGroups / interAppAudio；
        // 宿主只声明前者。
        XCTAssertEqual(plan.targetFeatures, [.appGroups: "true"])
        // increased-memory-limit feature 免费不允许，
        // 丢弃不硬开。
        XCTAssertEqual(plan.droppedFeatures, [.increasedMemoryLimit])
        // healthkit 系列 / keychain / get-task-allow 等
        // 无 feature 映射，updateAppID 无从开启。
        XCTAssertEqual(plan.unmappedEntitlementKeys, [
            "application-identifier",
            "com.apple.developer.healthkit",
            "com.apple.developer.healthkit.access",
            "com.apple.developer.healthkit.background-delivery",
            "com.apple.developer.team-identifier",
            "get-task-allow",
            "keychain-access-groups",
        ])
        XCTAssertTrue(plan.needsUpdate)
        XCTAssertFalse(plan.usedFreeFallbackForUnknownTeam)
    }

    func testHostPaidTeamEnablesIncreasedMemoryLimit() {
        for teamType in [SideSign.TeamType.individual, .organization] {
            let plan = AppFeatureProvisioningPlanner.plan(
                entitlements: hostEntitlements,
                teamType: teamType,
                currentFeatures: [:],
                mergeCurrentFeatures: false
            )
            XCTAssertEqual(plan.targetFeatures, [
                .appGroups: "true",
                .increasedMemoryLimit: "true",
            ])
            XCTAssertTrue(plan.droppedFeatures.isEmpty)
        }
    }

    func testHostFeatureEntitlementsMatchHostDeclaration() {
        // 刷新路径宿主已知声明与真实声明规划结果一致
        // （unmapped 除外：刷新表只含可映射键）。
        for teamType in [
            SideSign.TeamType.free, .individual, .unknown,
        ] {
            let fromTable = AppFeatureProvisioningPlanner.plan(
                entitlements: AppFeatureProvisioningPlanner
                    .hostFeatureEntitlements,
                teamType: teamType,
                currentFeatures: [:],
                mergeCurrentFeatures: true
            )
            let fromDeclared = AppFeatureProvisioningPlanner.plan(
                entitlements: hostEntitlements,
                teamType: teamType,
                currentFeatures: [:],
                mergeCurrentFeatures: true
            )
            XCTAssertEqual(
                fromTable.targetFeatures, fromDeclared.targetFeatures
            )
            XCTAssertEqual(
                fromTable.droppedFeatures, fromDeclared.droppedFeatures
            )
            XCTAssertTrue(fromTable.unmappedEntitlementKeys.isEmpty)
        }
    }

    // MARK: - mandatory 与声明映射

    func testMandatoryAppGroupsEvenWithoutDeclaration() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: [:],
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertEqual(plan.targetFeatures, [.appGroups: "true"])
        XCTAssertTrue(plan.needsUpdate)
    }

    func testInterAppAudioFreeAllowed() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: ["inter-app-audio": true],
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertEqual(plan.targetFeatures, [
            .appGroups: "true",
            .interAppAudio: "true",
        ])
        XCTAssertTrue(plan.droppedFeatures.isEmpty)
    }

    func testPaidOnlyFeaturesDroppedOnFreeEnabledOnPaid() {
        let entitlements: [String: any Sendable] = [
            "aps-environment": "development",
            "com.apple.developer.associated-domains": [
                "applinks:example.com"
            ],
            "com.apple.developer.networking.networkextension": [
                "packet-tunnel-provider"
            ],
        ]
        let free = AppFeatureProvisioningPlanner.plan(
            entitlements: entitlements,
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertEqual(free.targetFeatures, [.appGroups: "true"])
        XCTAssertEqual(free.droppedFeatures, [
            .associatedDomains, .networkExtensions,
            .pushNotifications,
        ].sorted { $0.rawValue < $1.rawValue })

        let paid = AppFeatureProvisioningPlanner.plan(
            entitlements: entitlements,
            teamType: .individual,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertEqual(paid.targetFeatures, [
            .appGroups: "true",
            .pushNotifications: "true",
            .associatedDomains: "true",
            .networkExtensions: "true",
        ])
        XCTAssertTrue(paid.droppedFeatures.isEmpty)
    }

    func testDeclaredOffAndEmptyArrayAreFalse() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: [
                "inter-app-audio": false,
                "com.apple.security.application-groups": [String](),
            ],
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        // interAppAudio 声明关 → false；appGroups 声明
        // 空数组本为关，但 mandatory 恒开覆盖。
        XCTAssertEqual(plan.targetFeatures, [
            .appGroups: "true",
            .interAppAudio: "false",
        ])
    }

    func testDeclaredOffPaidOnlyNotDroppedOnFree() {
        // 声明为关且不允许：没开成不算损失，不记 dropped。
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: [
                "com.apple.developer.kernel.increased-memory-limit":
                    false
            ],
            teamType: .free,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertTrue(plan.droppedFeatures.isEmpty)
        XCTAssertEqual(plan.targetFeatures, [.appGroups: "true"])
    }

    // MARK: - needsUpdate 与合并

    func testNeedsUpdateFalseWhenCurrentSatisfies() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: hostEntitlements,
            teamType: .free,
            currentFeatures: [.appGroups: "true"],
            mergeCurrentFeatures: false
        )
        XCTAssertFalse(plan.needsUpdate)
    }

    func testNeedsUpdateWhenCurrentMissingOrOff() {
        for current in [
            [SideSign.Feature: String](),
            [.appGroups: "false"],
        ] {
            let plan = AppFeatureProvisioningPlanner.plan(
                entitlements: [:],
                teamType: .free,
                currentFeatures: current,
                mergeCurrentFeatures: true
            )
            XCTAssertTrue(plan.needsUpdate)
        }
    }

    func testMergeCurrentPreservesExistingFeatures() {
        // 刷新路径声明未知：合并当前值只补 mandatory，
        // 已开的 interAppAudio / push 不被写掉。
        let current: [SideSign.Feature: String] = [
            .interAppAudio: "true",
            .pushNotifications: "true",
        ]
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: [:],
            teamType: .free,
            currentFeatures: current,
            mergeCurrentFeatures: true
        )
        XCTAssertEqual(plan.targetFeatures, [
            .appGroups: "true",
            .interAppAudio: "true",
            .pushNotifications: "true",
        ])
        XCTAssertTrue(plan.needsUpdate)
    }

    func testMergeCurrentNoUpdateWhenMandatoryAlreadyOn() {
        let current: [SideSign.Feature: String] = [
            .appGroups: "true",
            .interAppAudio: "true",
        ]
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: [:],
            teamType: .free,
            currentFeatures: current,
            mergeCurrentFeatures: true
        )
        XCTAssertEqual(plan.targetFeatures, current)
        XCTAssertFalse(plan.needsUpdate)
    }

    func testNoMergeInstallReplacesWithDeclared() {
        // 安装路径声明完整：target 只含声明映射 +
        // mandatory，当前多余 feature 不保留（原版口径）。
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: ["inter-app-audio": true],
            teamType: .free,
            currentFeatures: [.pushNotifications: "true"],
            mergeCurrentFeatures: false
        )
        XCTAssertEqual(plan.targetFeatures, [
            .appGroups: "true",
            .interAppAudio: "true",
        ])
        XCTAssertNil(plan.targetFeatures[.pushNotifications])
    }

    // MARK: - 未知团队保守回落

    func testUnknownTeamUsesFreeAllowedSet() {
        let plan = AppFeatureProvisioningPlanner.plan(
            entitlements: hostEntitlements.merging(
                ["inter-app-audio": true]
            ) { _, new in new },
            teamType: .unknown,
            currentFeatures: [:],
            mergeCurrentFeatures: false
        )
        XCTAssertTrue(plan.usedFreeFallbackForUnknownTeam)
        // 免费付费都允许的才开，付费专属不硬开。
        XCTAssertEqual(plan.targetFeatures, [
            .appGroups: "true",
            .interAppAudio: "true",
        ])
        XCTAssertEqual(plan.droppedFeatures, [.increasedMemoryLimit])
    }

    // MARK: - profile 覆盖判别（内嵌捷径自愈）

    func testMissingAdjustedGroupsWhenProfileHasNone() {
        // profile 无 application-groups 键（nil）与为空
        // 同等：adjusted 全算未覆盖——修复分配前签出的
        // 宿主内嵌 profile 正是此形态。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [adjustedBase],
                profileGroups: nil
            ),
            [adjustedBase]
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [adjustedBase],
                profileGroups: []
            ),
            [adjustedBase]
        )
    }

    func testMissingAdjustedGroupsCoveredCaseInsensitively() {
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [adjustedBase],
                profileGroups: [adjustedBase.lowercased()]
            ),
            []
        )
        // 裸值不算覆盖 adjusted 形：重签授权的是带
        // 团队后缀的 group，裸值在 profile 里也救不了。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [adjustedBase],
                profileGroups: [base]
            ),
            [adjustedBase]
        )
    }

    func testMissingAdjustedGroupsPartialKeepsPlanOrder() {
        let other = "group.com.example.other." + team
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [adjustedBase, other],
                profileGroups: [other]
            ),
            [adjustedBase]
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.missingAdjustedGroups(
                adjustedGroups: [],
                profileGroups: nil
            ),
            []
        )
    }

    // MARK: - 签后 entitled 判别

    func testSignedEntitlementVerdict() {
        XCTAssertEqual(
            AppGroupProvisioningPlanner.signedEntitlementVerdict(
                expectedGroup: adjustedBase,
                signedGroups: [adjustedBase]
            ),
            .entitled
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.signedEntitlementVerdict(
                expectedGroup: adjustedBase,
                signedGroups: [adjustedBase.lowercased()]
            ),
            .entitled
        )
        // 可读但键缺失（空）/ 只有裸值：missing。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.signedEntitlementVerdict(
                expectedGroup: adjustedBase,
                signedGroups: []
            ),
            .missing
        )
        XCTAssertEqual(
            AppGroupProvisioningPlanner.signedEntitlementVerdict(
                expectedGroup: adjustedBase,
                signedGroups: [base]
            ),
            .missing
        )
        // 读不到不冒充 missing。
        XCTAssertEqual(
            AppGroupProvisioningPlanner.signedEntitlementVerdict(
                expectedGroup: adjustedBase,
                signedGroups: nil
            ),
            .unreadable
        )
    }

    // MARK: - 签名 entitlements 过滤（profile 授权保留）

    /// 门户 profile 授权的典型形态：application-groups
    /// 已是 adjusted 形、keychain 组已带团队前缀。
    private var profileEntitlements: [String: any Sendable] {
        [
            "application-identifier":
                "\(team).com.livestore.app.\(team)",
            "com.apple.developer.team-identifier": team,
            "get-task-allow": true,
            AppGroupProvisioningPlanner
                .applicationGroupsEntitlementKey: [adjustedBase],
            "keychain-access-groups": [
                "\(team).com.nicsrvdev.livestore.shared"
            ],
            "com.apple.developer.kernel.increased-memory-limit":
                true,
            "com.apple.developer.healthkit": true,
        ]
    }

    func testEntitlementFilterKeepsProfileGrantWhenDeclaredUnreadable()
        throws
    {
        // 声明读不到（空）时 profile 授权全保留：此前只
        // 豁免 application-groups，keychain / increased-
        // memory-limit / healthkit 被静默剥掉，客人
        // keychain 隔离与宿主权限随之缺失。
        let filtered = try SideSign.ProfileEntitlementFilter
            .filtered(
                profileEntitlements: profileEntitlements,
                declaredEntitlements: [:],
                teamIdentifier: team
            )
        XCTAssertEqual(
            Set(filtered.keys), Set(profileEntitlements.keys)
        )
        XCTAssertEqual(
            filtered["keychain-access-groups"] as? [String],
            ["\(team).com.nicsrvdev.livestore.shared"]
        )
        XCTAssertEqual(
            filtered[
                AppGroupProvisioningPlanner
                    .applicationGroupsEntitlementKey
            ] as? [String],
            [adjustedBase]
        )
    }

    func testEntitlementFilterDeclaredOnlyWhenDeclaredReadable()
        throws
    {
        // 声明可读时维持原版过滤：未声明的 profile 键
        // 丢弃，身份键与 application-groups 豁免保留，
        // keychain 组按 profile 团队重前缀。
        let declared: [String: any Sendable] = [
            AppGroupProvisioningPlanner
                .applicationGroupsEntitlementKey: [base],
            "keychain-access-groups": [
                "AAAAA11111.com.nicsrvdev.livestore.shared"
            ],
        ]
        let filtered = try SideSign.ProfileEntitlementFilter
            .filtered(
                profileEntitlements: profileEntitlements,
                declaredEntitlements: declared,
                teamIdentifier: team
            )
        XCTAssertEqual(Set(filtered.keys), [
            "application-identifier",
            "com.apple.developer.team-identifier",
            "get-task-allow",
            AppGroupProvisioningPlanner
                .applicationGroupsEntitlementKey,
            "keychain-access-groups",
        ])
        XCTAssertEqual(
            filtered["keychain-access-groups"] as? [String],
            ["\(team).com.nicsrvdev.livestore.shared"]
        )
        // application-groups 取 profile 的 adjusted 形，
        // 不回退声明的裸值。
        XCTAssertEqual(
            filtered[
                AppGroupProvisioningPlanner
                    .applicationGroupsEntitlementKey
            ] as? [String],
            [adjustedBase]
        )
    }

    func testEntitlementFilterRejectsKeychainGroupWithoutPrefix()
    {
        let declared: [String: any Sendable] = [
            "keychain-access-groups": ["nodotgroup"]
        ]
        XCTAssertThrowsError(
            try SideSign.ProfileEntitlementFilter.filtered(
                profileEntitlements: profileEntitlements,
                declaredEntitlements: declared,
                teamIdentifier: team
            )
        )
    }
}

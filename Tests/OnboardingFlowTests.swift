// OnboardingFlowTests.swift — 首次安装引导纯逻辑单测
// （srv 2026-12-12）：步骤流转、免责滚动+手输门禁、
// 定位状态/点按映射、完成标记语义。真实系统弹窗与
// 滚动手势待真机复验。

import Foundation
import XCTest

@testable import LiveStore

final class OnboardingFlowTests: XCTestCase {

    // MARK: - 步骤流转

    func testStepOrderAndNavigation() {
        XCTAssertEqual(
            OnboardingStep.allCases,
            [.disclaimer, .location, .notifications, .faceID,
             .localNetwork, .account, .summary]
        )
        XCTAssertNil(OnboardingStep.disclaimer.previous)
        XCTAssertEqual(OnboardingStep.disclaimer.next, .location)
        XCTAssertEqual(OnboardingStep.account.next, .summary)
        XCTAssertNil(OnboardingStep.summary.next)
        XCTAssertEqual(OnboardingStep.summary.previous, .account)
        XCTAssertEqual(OnboardingStep.progressCount, 7)
        XCTAssertEqual(OnboardingStep.disclaimer.progressIndex, 0)
        XCTAssertEqual(OnboardingStep.summary.progressIndex, 6)
    }

    // MARK: - 免责门禁

    func testDisclaimerGateRequiresScrollAndPhrase() {
        let phrase = "我已知晓并同意"
        // 两者齐备才放行。
        XCTAssertTrue(OnboardingDisclaimerGate.canContinue(
            scrolledToBottom: true, input: phrase, phrase: phrase))
        // 未滚动到底：手输正确也不放行。
        XCTAssertFalse(OnboardingDisclaimerGate.canContinue(
            scrolledToBottom: false, input: phrase, phrase: phrase))
        // 未手输 / 手输不全：滚动到底也不放行。
        XCTAssertFalse(OnboardingDisclaimerGate.canContinue(
            scrolledToBottom: true, input: "", phrase: phrase))
        XCTAssertFalse(OnboardingDisclaimerGate.canContinue(
            scrolledToBottom: true, input: "我已知晓", phrase: phrase))
        XCTAssertFalse(OnboardingDisclaimerGate.canContinue(
            scrolledToBottom: true, input: "我已知晓并同意。", phrase: phrase))
    }

    func testDisclaimerPhraseMatching() {
        // 首尾空白容忍。
        XCTAssertTrue(OnboardingDisclaimerGate.phraseMatches(
            input: "  我已知晓并同意 \n", phrase: "我已知晓并同意"))
        // 英文同意语不区分大小写。
        XCTAssertTrue(OnboardingDisclaimerGate.phraseMatches(
            input: "i have read and agree",
            phrase: "I have read and agree"))
        // 中间多字 / 少字不匹配；空目标文案永不匹配（防误放行）。
        XCTAssertFalse(OnboardingDisclaimerGate.phraseMatches(
            input: "我已知晓并同意了", phrase: "我已知晓并同意"))
        XCTAssertFalse(OnboardingDisclaimerGate.phraseMatches(
            input: "", phrase: ""))
    }

    // MARK: - 定位映射

    func testLocationStatusMapping() {
        // CLAuthorizationStatus 原始值：0 未决定 / 1 受限 /
        // 2 已拒绝 / 3 始终允许 / 4 使用期间。
        XCTAssertEqual(
            OnboardingLocationDecision.status(authorizationRawValue: 0),
            .notDetermined)
        XCTAssertEqual(
            OnboardingLocationDecision.status(authorizationRawValue: 1),
            .restricted)
        XCTAssertEqual(
            OnboardingLocationDecision.status(authorizationRawValue: 2),
            .denied)
        XCTAssertEqual(
            OnboardingLocationDecision.status(authorizationRawValue: 3),
            .authorized)
        // 使用期间不算保活已授权（需始终），不伪造。
        XCTAssertEqual(
            OnboardingLocationDecision.status(authorizationRawValue: 4),
            .unknown)
    }

    func testLocationTapActionMapping() {
        XCTAssertEqual(
            OnboardingLocationDecision.tapAction(authorizationRawValue: 0),
            .request)
        // 使用期间再次请求触发系统升级为始终的提示。
        XCTAssertEqual(
            OnboardingLocationDecision.tapAction(authorizationRawValue: 4),
            .request)
        XCTAssertEqual(
            OnboardingLocationDecision.tapAction(authorizationRawValue: 2),
            .openSettings)
        XCTAssertEqual(
            OnboardingLocationDecision.tapAction(authorizationRawValue: 1),
            .openSettings)
        XCTAssertEqual(
            OnboardingLocationDecision.tapAction(authorizationRawValue: 3),
            .openSettings)
    }

    // MARK: - 设置重看入口（搜「首次」命中）

    func testSettingsSearchFindsOnboardingReview() {
        XCTAssertTrue(SettingsSearchCatalog.entries.contains {
            $0.destination == .onboarding
                && $0.titleKey == "onboarding.title"
        })
        let results = SettingsSearchCatalog.filter(
            query: "首次", diagnosticsUnlocked: false
        )
        XCTAssertTrue(results.contains { $0.destination == .onboarding })
    }

    // MARK: - 完成标记（重看不重置语义）

    func testOnboardingCompletedFlagRoundTrip() {
        let suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let store = PermissionRecordStore(defaults: defaults)
        XCTAssertFalse(store.onboardingCompleted)
        store.onboardingCompleted = true
        XCTAssertTrue(
            PermissionRecordStore(defaults: defaults).onboardingCompleted)
    }
}

// DockSupportTests.swift — LiveStore Phase 3 Wave L (L3 blocks (c)+(d))
//
// Tests for the dock/fan shared helpers (`Runtime/MultitaskSupport/
// DockSupport.swift`): the App Group UserDefaults singleton and the
// Liquid Glass probe. No device calls; the suite write goes to the
// real App Group suite (a scratch key, removed afterwards).

import Foundation
import XCTest
@testable import LiveStore

final class DockSupportTests: XCTestCase {

    func testSharedDefaultsIsAStableSingleton() {
        // `@AppStorage(store:)` observation needs one stable instance,
        // not a fresh `UserDefaults(suiteName:)` per access.
        XCTAssertTrue(LiveStoreSharedDefaults.shared === LiveStoreSharedDefaults.shared)
    }

    func testSharedDefaultsIsTheAppGroupSuite() {
        // The singleton must be the same suite base opens as
        // `lcSharedDefaults` (`LCUtils.appGroupUserDefault`), so a value
        // written through it is visible through a fresh suite instance.
        let key = "LiveStoreDockSupportTests.sentinel"
        let probe = UserDefaults(suiteName: LCSharedUtils.appGroupID())!
        defer {
            LiveStoreSharedDefaults.shared.removeObject(forKey: key)
            probe.removeObject(forKey: key)
        }
        LiveStoreSharedDefaults.shared.set("dock-support-test", forKey: key)
        XCTAssertEqual(probe.string(forKey: key), "dock-support-test")
    }

    func testLiquidGlassProbeIsDeterministic() {
        // The probe resolves a private symbol once (static let); two
        // reads must agree, on any OS version.
        XCTAssertEqual(LiveStoreLiquidGlass.isEnabled, LiveStoreLiquidGlass.isEnabled)
    }
}

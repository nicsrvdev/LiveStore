// AnisetteClientConfigurationTests.swift — LiveStore Phase 8 P8-009
//
// Anisette 客户端配置覆盖：服务器 headers 别名映射、默认值回落、
// Configuration 往返与恢复默认。纯逻辑，不联网。

import Foundation
import XCTest

@testable import LiveStore

final class AnisetteClientConfigurationTests: XCTestCase {

    private var suiteName: String!
    private var configuration: Configuration!

    override func setUp() {
        super.setUp()
        suiteName = "com.livestore.app.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        configuration = Configuration(standard: suite, appGroup: suite)
    }

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultsWhenNoOverrides() {
        let config = AnisetteClientConfiguration(configuration: configuration)
        XCTAssertFalse(config.hasOverrides)
        XCTAssertEqual(config.resolvedXcodeVersion, "26.0 (26A242)")
        let headers = config.makeRequestHeaders()
        XCTAssertEqual(headers.clientInfo, SideSign.Constants.Anisette.defaultClientInfo)
        XCTAssertEqual(headers.userAgent, SideSign.Constants.Anisette.defaultUserAgent)
    }

    func testServerHeadersAliasMapping() {
        let merged = AnisetteClientConfiguration().merging(serverHeaders: [
            "X-Mme-Client-Info": "client-x",
            "User-Agent": "agent-x",
            "deviceUniqueIdentifier": "device-x",
            "X-Apple-I-MD-LU": "lu-x",
            "locale": "zh_CN",
            "custom_time_zone": "Asia/Shanghai",
            "serialNumber": "serial-x",
            "X-Apple-I-MD-RINFO": "routing-x",
            "X-Xcode-Version": "26.1 (26B1)",
            "unrelated": "ignored",
        ])
        XCTAssertEqual(merged.clientInfo, "client-x")
        XCTAssertEqual(merged.userAgent, "agent-x")
        XCTAssertEqual(merged.deviceID, "device-x")
        XCTAssertEqual(merged.localUserID, "lu-x")
        XCTAssertEqual(merged.locale, "zh_CN")
        XCTAssertEqual(merged.timeZone, "Asia/Shanghai")
        XCTAssertEqual(merged.serialNumber, "serial-x")
        XCTAssertEqual(merged.routingInfo, "routing-x")
        XCTAssertEqual(merged.resolvedXcodeVersion, "26.1 (26B1)")
        XCTAssertTrue(merged.hasOverrides)

        let headers = merged.makeRequestHeaders()
        XCTAssertEqual(headers.clientInfo, "client-x")
        XCTAssertEqual(headers.userAgent, "agent-x")
        XCTAssertEqual(headers.deviceID, "device-x")
        XCTAssertEqual(headers.localUserID, "lu-x")
        XCTAssertEqual(headers.locale, "zh_CN")
        XCTAssertEqual(headers.timeZone, "Asia/Shanghai")
        XCTAssertEqual(headers.serialNumber, "serial-x")
        XCTAssertEqual(headers.routingInfo, "routing-x")
    }

    func testMergingKeepsExistingWhenFieldMissing() {
        let existing = AnisetteClientConfiguration(clientInfo: "keep-me")
        let merged = existing.merging(serverHeaders: ["user_agent": "agent-y"])
        XCTAssertEqual(merged.clientInfo, "keep-me")
        XCTAssertEqual(merged.userAgent, "agent-y")
    }

    func testApplyRoundTripAndReset() {
        AnisetteClientConfiguration(
            clientInfo: "client-x",
            xcodeVersion: "26.1 (26B1)"
        ).apply(to: configuration)
        var loaded = AnisetteClientConfiguration(configuration: configuration)
        XCTAssertEqual(loaded.clientInfo, "client-x")
        XCTAssertEqual(loaded.resolvedXcodeVersion, "26.1 (26B1)")

        AnisetteClientConfiguration().apply(to: configuration)
        loaded = AnisetteClientConfiguration(configuration: configuration)
        XCTAssertFalse(loaded.hasOverrides)
        XCTAssertNil(configuration.anisetteClientInfoOverride)
        XCTAssertEqual(loaded.resolvedXcodeVersion, "26.0 (26A242)")
    }
}

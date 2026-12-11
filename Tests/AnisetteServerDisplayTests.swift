// AnisetteServerDisplayTests.swift — LiveStore P8-062
//
// 覆盖 AnisetteServerDisplay.resolve 的名称解析与延迟透传。
// resolve 是纯函数，不发真实网络请求。

import Foundation
import XCTest

@testable import LiveStore

final class AnisetteServerDisplayTests: XCTestCase {

    private let defaultRemoteURL = URL(string: "https://ani.sidestore.io")!

    private func server(name: String, address: String) -> AnisetteServerItem {
        AnisetteServerItem(name: name, address: address)
    }

    // MARK: - custom

    func testCustomHitReturnsServerName() {
        let url = URL(string: "https://example.com/<token>")!
        let state = AnisetteServerDisplay.resolve(
            mode: .custom(url),
            servers: [server(name: "My Server", address: "https://example.com/<token>")],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.mode, .custom(url))
        XCTAssertEqual(state.name, "My Server")
        XCTAssertNil(state.latency)
    }

    func testCustomHitWithEmptyNameFallsBackToHost() {
        let url = URL(string: "https://example.com/<token>")!
        let state = AnisetteServerDisplay.resolve(
            mode: .custom(url),
            servers: [server(name: "", address: "https://example.com/<token>")],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.name, "example.com")
    }

    func testCustomMissFallsBackToHostNeverFullURL() {
        let url = URL(string: "https://example.com/<secret-token>")!
        let state = AnisetteServerDisplay.resolve(
            mode: .custom(url),
            servers: [server(name: "Other", address: "https://other.example/")],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.name, "example.com")
        XCTAssertFalse(state.name?.contains("<secret-token>") ?? false)
    }

    func testCustomMissWithoutHostFallsBackToAbsoluteString() {
        let url = URL(string: "custom-scheme:/only-path")!
        XCTAssertNil(url.host)
        let state = AnisetteServerDisplay.resolve(
            mode: .custom(url),
            servers: [],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.name, url.absoluteString)
    }

    // MARK: - defaultRemote

    func testDefaultRemoteHitReturnsServerName() {
        let state = AnisetteServerDisplay.resolve(
            mode: .defaultRemote,
            servers: [server(name: "SideStore", address: "https://ani.sidestore.io")],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.mode, .defaultRemote)
        XCTAssertEqual(state.name, "SideStore")
    }

    func testDefaultRemoteMissFallsBackToHost() {
        let state = AnisetteServerDisplay.resolve(
            mode: .defaultRemote,
            servers: [server(name: "Other", address: "https://other.example/")],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.name, "ani.sidestore.io")
    }

    // MARK: - onDevice / offline

    func testOnDeviceHasNoNameOrLatency() {
        let state = AnisetteServerDisplay.resolve(
            mode: .onDevice,
            servers: [server(name: "SideStore", address: "https://ani.sidestore.io")],
            latencies: ["https://ani.sidestore.io": .milliseconds(42)],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.mode, .onDevice)
        XCTAssertNil(state.name)
        XCTAssertNil(state.latency)
    }

    func testOfflineHasNoNameOrLatency() {
        let state = AnisetteServerDisplay.resolve(
            mode: .offline,
            servers: [server(name: "SideStore", address: "https://ani.sidestore.io")],
            latencies: ["https://ani.sidestore.io": .milliseconds(42)],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.mode, .offline)
        XCTAssertNil(state.name)
        XCTAssertNil(state.latency)
    }

    // MARK: - 延迟透传

    func testLatencyPassthroughForCustom() {
        let url = URL(string: "https://example.com/")!
        let cases: [AnisetteServerLatency] = [
            .milliseconds(123), .timeout, .unreachable, .measuring,
        ]
        for latency in cases {
            let state = AnisetteServerDisplay.resolve(
                mode: .custom(url),
                servers: [],
                latencies: [url.absoluteString: latency],
                defaultRemoteURL: defaultRemoteURL
            )
            XCTAssertEqual(state.latency, latency)
        }
    }

    func testLatencyPassthroughForDefaultRemote() {
        let state = AnisetteServerDisplay.resolve(
            mode: .defaultRemote,
            servers: [],
            latencies: [defaultRemoteURL.absoluteString: .milliseconds(87)],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertEqual(state.latency, .milliseconds(87))
    }

    func testLatencyNilWhenNotYetMeasured() {
        let url = URL(string: "https://example.com/")!
        let state = AnisetteServerDisplay.resolve(
            mode: .custom(url),
            servers: [],
            latencies: [:],
            defaultRemoteURL: defaultRemoteURL
        )
        XCTAssertNil(state.latency)
    }
}

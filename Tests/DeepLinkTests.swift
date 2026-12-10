// DeepLinkTests.swift — LiveStore Phase 7 Wave 1a
//
// 深链路由测试：`livestore-launch` host 转调客人启动钩子（注入记录
// 闭包，不真触发经典重启动）、多宿主 scheme（livestore2/3）同等
// 处理、未知 scheme/host 返回 false 且不调用钩子。

import Foundation
import XCTest

@testable import LiveStore

/// 记录启动钩子调用的替身（线程安全）。
private final class GuestLaunchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []
    var result = true

    var urls: [URL] {
        lock.withLock { _urls }
    }

    func handle(_ url: URL) -> Bool {
        lock.withLock { _urls.append(url) }
        return result
    }
}

/// 假设备主人认证器（深链启动验证门；不触真 LAContext）。
private final class FakeDeepLinkAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [DeviceOwnerAuthResult]
    private(set) var callCount = 0

    init(_ results: [DeviceOwnerAuthResult]) {
        self.results = results
    }

    func authenticate(reason: String) async -> DeviceOwnerAuthResult {
        lock.withLock {
            callCount += 1
            return results.isEmpty ? .cancelled : results.removeFirst()
        }
    }
}

/// 记录深链分发的自动化服务替身（测 AppRouter scheme 门）。
private final class RecordingAutomationService: AutomationService, @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []

    var urls: [URL] {
        lock.withLock { _urls }
    }

    func handleDeepLink(_ url: URL) async -> Bool {
        lock.withLock { _urls.append(url) }
        return true
    }

    func performShortcutAction(_ action: ShortcutAction, bundleID: String?) async throws {}

    func registerSchemeHandler(_ handler: any URLSchemeHandler) {}
}

/// 记录导航目的地的替身（线程安全）。
private final class DestinationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _destinations: [AutomationDestination] = []

    var destinations: [AutomationDestination] {
        lock.withLock { _destinations }
    }

    func record(_ destination: AutomationDestination) {
        lock.withLock { _destinations.append(destination) }
    }
}

final class DeepLinkLaunchTests: XCTestCase {

    private func makeService(
        recorder: GuestLaunchRecorder
    ) -> LiveStoreAutomationService {
        LiveStoreAutomationService(guestLaunchHandler: { url in
            recorder.handle(url)
        })
    }

    func testLaunchHostRoutesToGuestLaunchHandler() async {
        let recorder = GuestLaunchRecorder()
        let service = makeService(recorder: recorder)
        let url = URL(string: "livestore://livestore-launch?bundle-name=Foo.app&container-folder-name=ABC")!

        let handled = await service.handleDeepLink(url)

        XCTAssertTrue(handled)
        XCTAssertEqual(recorder.urls, [url])
    }

    func testLaunchHostReturnsHandlerFailure() async {
        let recorder = GuestLaunchRecorder()
        recorder.result = false
        let service = makeService(recorder: recorder)
        let url = URL(string: "livestore://livestore-launch?bundle-name=Missing.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertFalse(handled)
        XCTAssertEqual(recorder.urls, [url])
    }

    func testMultiHostSchemesRouteLaunchEqually() async {
        for scheme in ["livestore", "livestore2", "livestore3"] {
            let recorder = GuestLaunchRecorder()
            let service = makeService(recorder: recorder)
            let url = URL(string: "\(scheme)://livestore-launch?bundle-name=Foo.app")!

            let handled = await service.handleDeepLink(url)

            XCTAssertTrue(handled, scheme)
            XCTAssertEqual(recorder.urls, [url], scheme)
        }
    }

    func testUnknownSchemeDoesNotReachLaunchHandler() async {
        let recorder = GuestLaunchRecorder()
        let service = makeService(recorder: recorder)
        let url = URL(string: "otherapp://livestore-launch?bundle-name=Foo.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertFalse(handled)
        XCTAssertTrue(recorder.urls.isEmpty)
    }

    /// 续签完成通知点按深链 `livestore://history` 直达
    /// 刷新记录页（AutomationDestination.history，路由层
    /// 映射 Route.history → HistoryView）。
    func testHistoryHostRoutesToHistoryDestination() async {
        let service = LiveStoreAutomationService()
        let recorder = DestinationRecorder()
        service.setNavigator { recorder.record($0) }
        let url = URL(string: RenewalNotificationService.historyDeepLink)!
        let handled = await service.handleDeepLink(url)
        XCTAssertTrue(handled)
        XCTAssertEqual(recorder.destinations, [.history])
    }

    func testUnknownHostReturnsFalse() async {
        let recorder = GuestLaunchRecorder()
        let service = makeService(recorder: recorder)
        let url = URL(string: "livestore://no-such-host")!

        let handled = await service.handleDeepLink(url)

        XCTAssertFalse(handled)
        XCTAssertTrue(recorder.urls.isEmpty)
    }

    // MARK: - 受保护应用深链启动验证门（P8-018 缺口）

    private func makeProtectedService(
        recorder: GuestLaunchRecorder,
        authenticator: FakeDeepLinkAuthenticator,
        appState: AppState,
        isProtected: Bool
    ) -> LiveStoreAutomationService {
        LiveStoreAutomationService(
            appState: appState,
            guestLaunchHandler: { url in recorder.handle(url) },
            authenticator: authenticator,
            guestProtectionLookup: { _ in isProtected }
        )
    }

    func testProtectedLaunchAfterSuccessfulAuthentication() async {
        let recorder = GuestLaunchRecorder()
        let authenticator = FakeDeepLinkAuthenticator([.authenticated])
        let appState = await MainActor.run { AppState() }
        let service = makeProtectedService(
            recorder: recorder, authenticator: authenticator,
            appState: appState, isProtected: true
        )
        let url = URL(string: "livestore://livestore-launch?bundle-name=Hidden.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertTrue(handled)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertEqual(recorder.urls, [url])
    }

    func testProtectedLaunchCancelledDoesNotLaunchAndReports() async {
        let recorder = GuestLaunchRecorder()
        let authenticator = FakeDeepLinkAuthenticator([.cancelled])
        let appState = await MainActor.run { AppState() }
        let service = makeProtectedService(
            recorder: recorder, authenticator: authenticator,
            appState: appState, isProtected: true
        )
        let url = URL(string: "livestore://livestore-launch?bundle-name=Hidden.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertFalse(handled)
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertTrue(recorder.urls.isEmpty)
        let launchError = await MainActor.run { appState.lastLaunchError }
        XCTAssertNotNil(launchError)
    }

    func testProtectedLaunchFailedDoesNotLaunchAndReports() async {
        let recorder = GuestLaunchRecorder()
        let authenticator = FakeDeepLinkAuthenticator([.failed("no match")])
        let appState = await MainActor.run { AppState() }
        let service = makeProtectedService(
            recorder: recorder, authenticator: authenticator,
            appState: appState, isProtected: true
        )
        let url = URL(string: "livestore://livestore-launch?bundle-name=Locked.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertFalse(handled)
        XCTAssertTrue(recorder.urls.isEmpty)
        let launchError = await MainActor.run { appState.lastLaunchError }
        XCTAssertNotNil(launchError)
    }

    func testUnprotectedLaunchSkipsAuthentication() async {
        let recorder = GuestLaunchRecorder()
        let authenticator = FakeDeepLinkAuthenticator([])
        let appState = await MainActor.run { AppState() }
        let service = makeProtectedService(
            recorder: recorder, authenticator: authenticator,
            appState: appState, isProtected: false
        )
        let url = URL(string: "livestore://livestore-launch?bundle-name=Foo.app")!

        let handled = await service.handleDeepLink(url)

        XCTAssertTrue(handled)
        XCTAssertEqual(authenticator.callCount, 0)
        XCTAssertEqual(recorder.urls, [url])
    }

    @MainActor
    func testRouterAcceptsMultiHostSchemesAndRejectsUnknown() async {
        let automation = RecordingAutomationService()
        let router = AppRouter(automationService: automation)

        for scheme in ["livestore", "livestore2", "livestore3"] {
            let url = URL(string: "\(scheme)://livestore-launch?bundle-name=Foo.app")!
            let handled = await router.handleURL(url)
            XCTAssertTrue(handled, scheme)
        }
        XCTAssertEqual(automation.urls.count, 3)

        let rejected = await router.handleURL(
            URL(string: "otherapp://livestore-launch?bundle-name=Foo.app")!
        )
        XCTAssertFalse(rejected)
        XCTAssertEqual(automation.urls.count, 3)
    }
}

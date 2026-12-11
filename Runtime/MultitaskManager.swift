// MultitaskManager.swift — LiveStore Phase 3 Wave 3
//
// Vendored from base
// `LiveContainerSwiftUI/MultitaskSupport/MultitaskManager.swift`
// (HEAD bba2709), adapted at the app boundary only:
//
// - The base `MultitaskMode` enum is dropped: the new app's
//   `MultitaskWindowMode` (`Runtime/MultitaskService.swift`) is the single
//   type. Raw values match (0 = virtual, 1 = native) and the
//   `LCMultitaskMode` key keeps the base spelling.
// - The base's main-queue GCD notification post becomes a
//   `Task { @MainActor in ... }` (the codebase forbids main-queue GCD;
//   see `scripts/validate.py`).
// - Registry access is lock-protected; the base's static array was a data
//   race under concurrent register/unregister.
// - `terminateApp(container:)` really closes the guest, exactly as
//   base: virtual mode finds the dock window and calls
//   `DecoratedAppSceneViewController.closeWindow()` (SIGTERM, then
//   SIGKILL after 3 s in `AppSceneViewController.terminate`); native
//   mode posts `MultitaskCloseWindowRequested` to the hosting SwiftUI
//   window. It does NOT unregister by itself — the guest's exit
//   cleanup (`appTerminationCleanUp`) unregisters, and the dock /
//   fan / home badge all follow from that. The interim Track A
//   version only unregistered, which made every close a fake close:
//   the badge vanished while the guest kept running in the dock and
//   fan (device report 2026-12-11). A registered container with no
//   host window anywhere returns false and stays registered, so
//   callers report the failure instead of hiding the badge.
// - `postRunningAppsChangedNotification` routes the keep-alive refresh
//   through `KeepAliveModeSwitch` (Wave 6 restores the call, split by
//   `backgroundServiceMode` between the audio and location keepers).
// - Notification names come from base `Shared.swift:315-316`.

import Foundation
import UIKit

public extension NSNotification {
    /// Posted when the set of multitask containers changes.
    static let MultitaskRunningAppsChanged = Notification.Name("MultitaskRunningAppsChanged")
    /// Posted to ask the SwiftUI window hosting a container to close.
    static let MultitaskCloseWindowRequested = Notification.Name("MultitaskCloseWindowRequested")
}

/// Registry of containers currently running in a multitask stage.
///
/// The registry is the source of truth for `isMultitasking()` and
/// for the home running badge; `registerMultitaskContainer` is
/// called by the stage launch path (`AppSceneViewController` once
/// the LiveProcess request starts), not by the UI, and the guest's
/// exit cleanup unregisters.
@objc public final class MultitaskManager: NSObject {

    private static let lock = NSLock()
    private static var usingMultitaskContainers: [String] = []

    @objc public class func registerMultitaskContainer(container: String) {
        lock.lock()
        defer { lock.unlock() }
        usingMultitaskContainers.append(container)
        postRunningAppsChangedNotification()
    }

    @objc public class func unregisterMultitaskContainer(container: String) {
        lock.lock()
        defer { lock.unlock() }
        usingMultitaskContainers.removeAll(where: { $0 == container })
        postRunningAppsChangedNotification()
    }

    private class func postRunningAppsChangedNotification() {
        // Main-thread delivery via Swift concurrency (the codebase forbids
        // main-queue GCD dispatch; see scripts/validate.py).
        Task { @MainActor in
            NotificationCenter.default.post(name: NSNotification.MultitaskRunningAppsChanged, object: nil)
            // 保活：运行中应用集合变了，按当前后台服务模式重算
            //（Wave 6 恢复；经模式开关分流到音频 / 位置保活器）。
            KeepAliveModeSwitch.shared.refresh()
        }
    }

    /// Test hooks: when set, replace the real host lookup + close
    /// dispatch for that mode (return true when a host was found
    /// and the close dispatched; a test simulating the guest's
    /// exit cleanup also unregisters). Production never sets them.
    static var virtualWindowCloserOverride: ((String) -> Bool)?
    static var nativeWindowCloserOverride: ((String) -> Bool)?

    /// Terminate the multitask session using the given container:
    /// really close its window (base `terminateApp`). Virtual
    /// mode calls `closeWindow()` on the dock window, which kills
    /// the guest process; native mode posts the close request the
    /// hosting window listens for. The registry entry is removed
    /// by the guest's exit cleanup, not here, so the dock, fan
    /// and home badge clear only once the guest is actually gone.
    /// Returns false when the container is not running, or is
    /// registered with no host window to close (stale registry —
    /// the entry stays, so the failure stays visible and
    /// retryable instead of becoming a fake close).
    /// Must be called on the main thread (it touches UIKit);
    /// async callers go through `terminateApps`.
    @objc public class func terminateApp(container: String) -> Bool {
        guard isUsing(container: container) else {
            return false
        }
        if let virtualWindowCloserOverride {
            if virtualWindowCloserOverride(container) {
                return true
            }
        } else if let app = MultitaskDockManager.shared.apps
            .first(where: { $0.appUUID == container }) {
            // A dock entry means a virtual-window guest: only
            // its DecoratedAppSceneViewController can really
            // close it. Resolve it along the view chain (the
            // dock model retains the view, not the VC, so
            // _viewDelegate on the view itself can be nil
            // after the window leaves the hierarchy while a
            // superview still carries the delegate). When no
            // host VC is reachable, fail honestly — falling
            // through to the native close notification below
            // posted to nobody yet returned true, which was
            // the fake close: haptic/badge feedback fired
            // while the guest kept running in the dock/fan.
            var view: UIView? = app.view
            while let current = view {
                if let decoratedVC = current._viewDelegate()
                    as? DecoratedAppSceneViewController {
                    decoratedVC.closeWindow()
                    return true
                }
                view = current.superview
            }
            return false
        }
        if let nativeWindowCloserOverride {
            return nativeWindowCloserOverride(container)
        }
        if MultitaskWindowManager.appInfo(dataUUID: container) != nil {
            NotificationCenter.default.post(
                name: NSNotification.MultitaskCloseWindowRequested,
                object: nil,
                userInfo: ["dataUUID": container]
            )
            return true
        }
        return false
    }

    /// Stop every listed container that is running on stage
    /// (home close badge, guest uninstall: stop first, then
    /// delete). Dispatches the real close per container, then
    /// waits — bounded — for the guests' exit cleanup to
    /// unregister them (`AppSceneViewController.terminate`
    /// SIGKILLs after 3 s, so 5 s covers a guest that ignores
    /// SIGTERM). Returns only the containers that actually
    /// stopped: a container with no host window, or one still
    /// registered after the bound, is not reported stopped, so
    /// callers keep its badge and report the failure.
    public class func terminateApps(
        containers: [String],
        timeoutSeconds: Double = 5
    ) async -> [String] {
        var dispatched: [String] = []
        for container in containers where isUsing(container: container) {
            let sent = await MainActor.run {
                terminateApp(container: container)
            }
            if sent {
                dispatched.append(container)
            }
        }
        guard !dispatched.isEmpty else { return [] }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while dispatched.contains(where: { isUsing(container: $0) }),
              Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return dispatched.filter { !isUsing(container: $0) }
    }

    @objc public class func isUsing(container: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return usingMultitaskContainers.contains(container)
    }

    @objc public class func isMultitasking() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !usingMultitaskContainers.isEmpty
    }

    /// Test/support hook: the registered containers, in order.
    public class func registeredContainers() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return usingMultitaskContainers
    }

    /// Test/support hook: clear the registry and closer overrides.
    public class func resetForTests() {
        lock.lock()
        defer { lock.unlock() }
        usingMultitaskContainers.removeAll()
        virtualWindowCloserOverride = nil
        nativeWindowCloserOverride = nil
    }
}

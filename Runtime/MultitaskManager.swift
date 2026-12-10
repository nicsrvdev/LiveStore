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
// - `terminateApp(container:)` unregisters the container and returns true.
//   Actually closing the window needs the Wave L dock/window hosting
//   (`MultitaskDockManager` / `MultitaskWindowManager`), so in Track A the
//   registry is the source of truth for `isMultitasking()`.
// - `postRunningAppsChangedNotification` does NOT call
//   `CZFHostKeepAlive.shared.refresh()` yet — the keeper lands in Wave 6,
//   which restores that line.
// - Notification names come from base `Shared.swift:315-316`.

import Foundation

public extension NSNotification {
    /// Posted when the set of multitask containers changes.
    static let MultitaskRunningAppsChanged = Notification.Name("MultitaskRunningAppsChanged")
    /// Posted to ask the SwiftUI window hosting a container to close.
    static let MultitaskCloseWindowRequested = Notification.Name("MultitaskCloseWindowRequested")
}

/// Registry of containers currently running in a multitask stage.
///
/// The registry is the source of truth for `isMultitasking()` until Wave L
/// wires the real dock/window hosting; `registerMultitaskContainer` is
/// called by the stage launch path (Wave L), not by the UI.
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
            // 保活：运行中应用集合变了，重算该不该播（Wave 6 恢复）。
            CZFHostKeepAlive.shared.refresh()
        }
    }

    /// Terminate the multitask session using the given container.
    /// Returns false when the container is not running in this instance.
    /// In Track A this unregisters the container; closing the window
    /// itself is Wave L (dock/window hosting).
    @objc public class func terminateApp(container: String) -> Bool {
        guard isUsing(container: container) else {
            return false
        }
        unregisterMultitaskContainer(container: container)
        return true
    }

    /// Stop every listed container that is running on stage
    /// (guest uninstall: stop first, then delete the bundle /
    /// data). Native windows get the close request so the
    /// guest scene really terminates (base red-X path, same
    /// as `MultitaskServiceImpl.closeAppOnStage`); the
    /// virtual host's close signal is the unregister itself.
    /// Returns the containers that were actually running.
    public class func terminateApps(
        containers: [String]
    ) async -> [String] {
        var stopped: [String] = []
        for container in containers where isUsing(container: container) {
            await MultitaskWindowManager.requestClose(
                dataUUID: container
            )
            if terminateApp(container: container) {
                stopped.append(container)
            }
        }
        return stopped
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

    /// Test/support hook: clear the registry.
    public class func resetForTests() {
        lock.lock()
        defer { lock.unlock() }
        usingMultitaskContainers.removeAll()
    }
}

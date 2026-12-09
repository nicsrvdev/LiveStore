// GuestLaunchEntry.swift — LiveStore Phase 3 Wave 2
//
// The cold-start guest-launch handoff. Mirrors the base's launch keys
// (`LCAppModel.runApp` writes them, `LiveStoreRunGuestIfSelected` reads
// them — `Runtime/LaunchCore/LCBootstrap.m`):
//
// - `selected` — relative bundle path under `Applications/`
//   (e.g. `Guest.app`), standard UserDefaults suite.
// - `selectedContainer` — container folder name.
// - `launchAppUrlScheme` — URL the guest should open, when launched via URL.
// - `error` — launch failure recorded by the C entry point (Wave L, L1);
//   read and cleared by `RuntimeManagerStoreImpl.handleLaunchEntry`.
//
// The actual guest entry (`invokeAppMain`) is the vendored Wave L core
// (`Runtime/LaunchCore/LCBootstrap.m`). This type
// only reads/writes the handoff keys and resolves the pending bundle, so
// the app entry (Wave 8) can surface a clear error instead of silently
// showing the UI when a launch was requested.

import Foundation

/// A pending guest launch, as recorded by the `selected` keys.
public struct PendingGuestLaunch: Sendable, Equatable {
    /// Relative bundle path (e.g. `Guest.app`).
    public var relativeBundlePath: String
    /// Container folder name, if one was selected.
    public var containerFolderName: String?
    /// URL the guest should open, if launched via URL.
    public var launchURLScheme: String?
    /// The bundle lives under the App Group (shared) root.
    public var isShared: Bool

    public init(
        relativeBundlePath: String,
        containerFolderName: String? = nil,
        launchURLScheme: String? = nil,
        isShared: Bool = false
    ) {
        self.relativeBundlePath = relativeBundlePath
        self.containerFolderName = containerFolderName
        self.launchURLScheme = launchURLScheme
        self.isShared = isShared
    }
}

/// Read/write the guest-launch handoff keys.
public struct GuestLaunchEntry: Sendable {

    /// UserDefaults keys, frozen to the base's spelling.
    public enum Keys {
        public static let selected = "selected"
        public static let selectedContainer = "selectedContainer"
        public static let launchAppUrlScheme = "launchAppUrlScheme"
        /// Launch failure recorded by the C entry point
        /// (`LiveStoreRunGuestIfSelected`, base `LCBootstrap` behavior).
        public static let launchError = "error"
        /// One-shot maximized override for the next multitask
        /// window (fork `LCNextLaunchMaximizedOverride`, standard
        /// suite = `lcUserDefaults`): written by a small-window
        /// launch, consumed and cleared by
        /// `DecoratedAppSceneViewController` when the window is
        /// created, ignored after 30 seconds.
        public static let nextLaunchMaximizedOverride = "LCNextLaunchMaximizedOverride"
        /// Write timestamp (`timeIntervalSinceReferenceDate`) of
        /// `nextLaunchMaximizedOverride`, for its 30 s expiry.
        public static let nextLaunchMaximizedOverrideStamp = "LCNextLaunchMaximizedOverrideStamp"
    }

    private let defaults: UserDefaults
    private let paths: RuntimePaths

    public init(defaults: UserDefaults = .standard, paths: RuntimePaths = .standard) {
        self.defaults = defaults
        self.paths = paths
    }

    /// Record a launch request (what `LCAppModel.runApp` does before the
    /// actual launch). Overwrites any previous selection.
    public func write(
        relativeBundlePath: String,
        containerFolderName: String?,
        launchURLScheme: String? = nil
    ) {
        defaults.set(relativeBundlePath, forKey: Keys.selected)
        if let containerFolderName {
            defaults.set(containerFolderName, forKey: Keys.selectedContainer)
        } else {
            defaults.removeObject(forKey: Keys.selectedContainer)
        }
        if let launchURLScheme {
            defaults.set(launchURLScheme, forKey: Keys.launchAppUrlScheme)
        } else {
            defaults.removeObject(forKey: Keys.launchAppUrlScheme)
        }
    }

    /// Read the pending launch, if the `selected` key is set. Resolves the
    /// bundle in both roots (private first, then shared — same order as
    /// `LCBootstrap.invokeAppMain`). Returns nil when nothing is selected
    /// or the bundle cannot be found.
    public func read() -> PendingGuestLaunch? {
        guard let selected = defaults.string(forKey: Keys.selected), !selected.isEmpty else {
            return nil
        }
        let containerFolderName = defaults.string(forKey: Keys.selectedContainer)
        let launchURLScheme = defaults.string(forKey: Keys.launchAppUrlScheme)
        for (root, isShared) in [(paths.bundlePath, false), (paths.lcGroupBundlePath, true)] {
            let bundlePath = root.appendingPathComponent(selected, isDirectory: true)
            if FileManager.default.fileExists(atPath: bundlePath.appendingPathComponent("LCAppInfo.plist").path) {
                return PendingGuestLaunch(
                    relativeBundlePath: selected,
                    containerFolderName: containerFolderName,
                    launchURLScheme: launchURLScheme,
                    isShared: isShared
                )
            }
        }
        return nil
    }

    /// The raw `selected` value (relative bundle path), even when the bundle
    /// is gone. `read()` returns nil for a stale selection; this accessor
    /// lets the launch-entry branch tell "nothing was selected" apart from
    /// "the recorded app no longer exists" so it can surface the stale
    /// case instead of silently ignoring it.
    public var selectedRelativePath: String? {
        guard let selected = defaults.string(forKey: Keys.selected), !selected.isEmpty else {
            return nil
        }
        return selected
    }

    /// Clear the handoff keys (after a launch attempt finished or the
    /// selection went stale).
    public func clear() {
        defaults.removeObject(forKey: Keys.selected)
        defaults.removeObject(forKey: Keys.selectedContainer)
        defaults.removeObject(forKey: Keys.launchAppUrlScheme)
    }

    /// Read a launch failure recorded by the C entry point before the UI
    /// started (nil when the last cold start did not fail a launch).
    public func readLaunchError() -> String? {
        defaults.string(forKey: Keys.launchError)
    }

    /// Clear a recorded launch failure after surfacing it.
    public func clearLaunchError() {
        defaults.removeObject(forKey: Keys.launchError)
    }
}

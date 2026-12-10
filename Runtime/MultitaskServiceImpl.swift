// MultitaskServiceImpl.swift — LiveStore Phase 3 Wave 3, Wave L (L3 block (e))
//
// Multitask stage bookkeeping on top of the vendored `MultitaskManager`
// registry. Window-mode persistence uses the frozen `LCMultitaskMode` key
// (App Group suite; 0 = virtual, 1 = native — base `MultitaskMode` raw
// values). The launch-mode decision mirrors base
// `LCAppModel.shouldLaunchInMultitaskMode`: a per-app `MultitaskSpecified`
// override wins, otherwise the global `LCLaunchInMultitaskMode` switch.
//
// Wave L (L3 block (e)): `openAppOnStage` is real now — it records the
// `selected` handoff (base `LCAppModel.runApp` order) and calls the
// launch decision function (`LCMultitaskLauncher`, base
// `LCUtils.launchMultitaskGuestApp`), which opens the virtual window
// host (`DecoratedAppSceneViewController`) with the dock (blocks
// (c)+(d)) or, in native mode, the SwiftUI appView window
// (`MultitaskWindowManager`, Phase 7 Wave 5a).
//
// Wave 5a: opening an already-running guest in native mode brings
// its existing native window to the front instead of relaunching
// (base `openExistingAppWindow`). `closeAppOnStage` goes through
// `MultitaskManager.terminateApps`, which really closes the
// window in either mode (virtual `closeWindow()` / native close
// request) and only reports success once the guest's exit cleanup
// unregistered it — never by unregistering alone.

import Foundation

/// Multitask stage service.
public final class MultitaskServiceImpl: MultitaskService, @unchecked Sendable {

    /// Stage launch: open the guest recorded in the `selected`
    /// handoff on the multitask stage, resolving with its pid (base
    /// `LCUtils.launchMultitaskGuestApp`). Injectable for tests
    /// (records the call instead of opening a window).
    public typealias StageLauncher = @Sendable (_ displayName: String) async throws -> Int32

    private let configuration: Configuration
    private let paths: RuntimePaths
    private let launchEntry: GuestLaunchEntry
    private let stageLauncher: StageLauncher

    public init(
        configuration: Configuration = Configuration(),
        paths: RuntimePaths = .standard,
        launchEntry: GuestLaunchEntry? = nil,
        stageLauncher: StageLauncher? = nil
    ) {
        self.configuration = configuration
        self.paths = paths
        self.launchEntry = launchEntry ?? GuestLaunchEntry(paths: paths)
        self.stageLauncher = stageLauncher ?? Self.launchOnStage
    }

    /// Default stage launcher: the vendored decision function. The
    /// pid callback fires once the LiveProcess scene is up; an error
    /// (missing extension, scene failure) throws.
    private static func launchOnStage(displayName: String) async throws -> Int32 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
            LCMultitaskLauncher.launchMultitaskGuestApp(displayName) { pid, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let pid {
                    continuation.resume(returning: pid.int32Value)
                } else {
                    continuation.resume(throwing: AppError.runtime(reason: LocalizedText.string("multitask.error.guestPIDUnavailable")))
                }
            }
        }
    }

    // MARK: - MultitaskService

    public var windowMode: MultitaskWindowMode {
        get async {
            switch configuration.lcMultitaskMode {
            case 1: return .native
            default: return .virtual
            }
        }
    }

    public func setWindowMode(_ mode: MultitaskWindowMode) async throws {
        configuration.lcMultitaskMode = mode == .native ? 1 : 0
    }

    public func isMultitasking() async -> Bool {
        MultitaskManager.isMultitasking()
    }

    public func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool {
        let preference = GuestAppRecord.scanAll(paths: paths)
            .first(where: { $0.id == bundleID })?.multitaskSpecified ?? .default
        switch preference {
        case .yes: return true
        case .no: return false
        case .default: return configuration.lcLaunchInMultitaskMode
        }
    }

    public func openAppOnStage(bundleID: String) async throws {
        try await openAppOnStage(bundleID: bundleID, launchURLScheme: nil)
    }

    /// Open a guest on the stage delivering a URL for it to open on
    /// launch (the `launchAppUrlScheme` handoff key; base
    /// `LCAppModel.runApp(urlStr:)`). Used by the JIT LC flow (L3
    /// block (f)): the StikDebug / StosDebug tool guest runs in this
    /// app's own LiveProcess and opens the enable-jit URL itself —
    /// there is no second LiveContainer instance to relay through.
    public func openAppOnStage(bundleID: String, launchURLScheme: String?) async throws {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }),
              let container = record.containers.first else {
            throw AppError.validation(reason: LocalizedText.string("multitask.error.appNotFoundOrNoContainer", bundleID))
        }
        // Already running in a native window: bring that window to
        // the front instead of relaunching the guest (base
        // `openExistingAppWindow`). Only in native mode — the
        // virtual stage switches through the dock, and a stale
        // native registry entry must not swallow a virtual launch.
        if launchURLScheme == nil,
           configuration.lcMultitaskMode == 1,
           MultitaskManager.isUsing(container: container.folderName),
           MultitaskWindowManager.openExistingAppWindow(dataUUID: container.folderName) {
            return
        }
        // Record the selection first (base `LCAppModel.runApp` order):
        // the decision function reads and clears these keys.
        launchEntry.write(
            relativeBundlePath: record.relativeBundlePath,
            containerFolderName: container.folderName,
            launchURLScheme: launchURLScheme
        )
        _ = try await stageLauncher(record.displayName ?? bundleID)
    }

    public func closeAppOnStage(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }),
              !record.containers.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("multitask.error.appNotFoundOrNoContainer", bundleID))
        }
        // Every registered container of this guest, not just the
        // first: the running one is not necessarily containers[0].
        let registered = record.containers.map(\.folderName)
            .filter { MultitaskManager.isUsing(container: $0) }
        guard !registered.isEmpty else {
            throw AppError.runtime(reason: LocalizedText.string("multitask.error.appNotOnStage", bundleID))
        }
        // Really close (virtual closeWindow / native close
        // request) and wait for the exit cleanup to unregister.
        // Anything still registered afterwards did not close —
        // report it instead of pretending.
        let stopped = await MultitaskManager.terminateApps(
            containers: registered
        )
        guard stopped.count == registered.count else {
            throw AppError.runtime(reason: LocalizedText.string("multitask.error.appNotOnStage", bundleID))
        }
    }
}

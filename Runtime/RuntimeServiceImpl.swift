// RuntimeServiceImpl.swift — LiveStore Phase 3 Wave 2, Wave L (L1)
//
// Guest launch / terminate / state, orchestrating the Phase 2 signing
// engine and the Wave 3/4 services. Order mirrors base `LCAppModel.runApp`
// (`LiveContainerSwiftUI/Models/LCAppModel.swift:236-403`):
// resolve guest → certificate gate (unless `dontSign`) → record the
// `selected` handoff → JIT → multitask/classic launch.
//
// Wave L (L1): the classic path is real now — after the selection is
// written, `LCSharedUtils.launchToGuestAppWithClassicMode` re-opens this
// app's bundle ID, and the next process start runs the guest via the
// vendored C entry (`LiveStoreRunGuestIfSelected`, called from
// `App/main.swift` before SwiftUI starts). The multitask path still
// throws until L2 (LiveProcess appex).
//
// In-memory state only: without a process registry to query,
// `guestState` returns `.notRunning` for anything this service did not
// just start, and `terminateGuest` fails for guests it cannot see.
// `isSigned` in `listGuests` reports the presence of a `_CodeSignature`
// folder — a proxy until Wave L can check validity (`LCMachOUtils`).

import Foundation

/// Guest launch orchestration.
public final class RuntimeServiceImpl: RuntimeService, @unchecked Sendable {

    /// Classic guest relaunch: re-open this app's bundle ID so the next
    /// process start runs the guest (base
    /// `LCSharedUtils.launchToGuestAppWithClassicMode`). Injectable for
    /// tests (records the call instead of relaunching the process).
    public typealias ClassicRelauncher = @Sendable (UInt) -> Void

    private let paths: RuntimePaths
    private let signingEngine: any SigningEngine
    private let multitaskService: (any MultitaskService)?
    private let jitService: (any JITService)?
    private let launchEntry: GuestLaunchEntry
    private let classicRelauncher: ClassicRelauncher
    private let lock = NSLock()
    private var states: [String: ContainerState] = [:]

    /// - Parameters:
    ///   - paths: Runtime filesystem paths.
    ///   - signingEngine: Phase 2 signing engine (certificate gate only;
    ///     the in-place launch sign is Wave L).
    ///   - multitaskService: Wave 3 service; nil until wired.
    ///   - jitService: Wave 4 service; nil until wired.
    ///   - launchEntry: `selected` handoff keys (injectable for tests).
    ///   - classicRelauncher: classic relaunch hook (default: the
    ///     vendored `LCSharedUtils` core).
    public init(
        paths: RuntimePaths = .standard,
        signingEngine: any SigningEngine,
        multitaskService: (any MultitaskService)? = nil,
        jitService: (any JITService)? = nil,
        launchEntry: GuestLaunchEntry? = nil,
        classicRelauncher: ClassicRelauncher? = nil
    ) {
        self.paths = paths
        self.signingEngine = signingEngine
        self.multitaskService = multitaskService
        self.jitService = jitService
        self.launchEntry = launchEntry ?? GuestLaunchEntry(paths: paths)
        self.classicRelauncher = classicRelauncher ?? { classicMode in
            _ = LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)
        }
    }

    // MARK: - RuntimeService

    public func launchGuest(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: "应用未找到：\(bundleID)")
        }
        lock.lock()
        let current = states[bundleID] ?? .notRunning
        lock.unlock()
        // Base `runApp`: an already-running app is a silent no-op.
        if current == .launching || current == .running {
            return
        }
        guard let container = record.containers.first else {
            throw AppError.validation(reason: "应用没有容器，请先为应用指定容器")
        }
        setState(.launching, for: bundleID)
        var didLaunch = false
        defer {
            if !didLaunch {
                setState(.notRunning, for: bundleID)
            }
        }

        // Certificate gate (base `signApp`, before the selection is written).
        // The in-place sign + exec patch itself is Wave L.
        if !record.dontSign {
            _ = try await signingEngine.validateCertificate()
        }

        // Record the selection first (base behavior): a failure below still
        // leaves a pending launch for the next cold start.
        launchEntry.write(
            relativeBundlePath: record.relativeBundlePath,
            containerFolderName: container.folderName
        )

        // JIT, when the guest needs it.
        if record.isJITNeeded {
            guard let jitService else {
                throw AppError.runtime(reason: "JIT 服务尚未接线（Phase 4），无法为需要 JIT 的应用启用 JIT")
            }
            let status = try await jitService.jitStatus(bundleID: bundleID)
            if !status.isEnabled {
                try await jitService.enableJIT(bundleID: bundleID, tool: status.tool)
            }
        }

        // Multitask stage, when this app should launch there (base
        // `LCAppModel.runApp`: classicMode == 0 && shouldLaunchInMultitaskMode;
        // `defaultClassicMode` is 0 exactly when the app's `classicMode`
        // flag is off).
        if !record.classicMode,
           let multitaskService,
           await multitaskService.shouldLaunchInMultitaskMode(bundleID: bundleID) {
            try await multitaskService.openAppOnStage(bundleID: bundleID)
            setState(.running, for: bundleID)
            didLaunch = true
            return
        }

        // Classic launch (Wave L, L1): relaunch this process; the C entry
        // point (`LiveStoreRunGuestIfSelected`) runs the guest on the next
        // start. The old process is killed by the relaunch once the new
        // one opens (base `launchToGuestAppWithClassicMode`).
        classicRelauncher(record.defaultClassicMode)
        setState(.running, for: bundleID)
        didLaunch = true
    }

    public func terminateGuest(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        lock.lock()
        let current = states[bundleID] ?? .notRunning
        lock.unlock()
        guard current == .launching || current == .running || current == .suspended else {
            throw AppError.runtime(reason: "应用未在运行：\(bundleID)")
        }
        // Interim: forget the in-memory state. Killing the guest process
        // needs the Wave L core (process registry).
        setState(.terminated, for: bundleID)
    }

    public func guestState(bundleID: String) async throws -> ContainerState {
        try BundleIDValidator.validate(bundleID)
        lock.lock()
        defer { lock.unlock() }
        return states[bundleID] ?? .notRunning
    }

    public func listGuests() async throws -> [GuestApp] {
        GuestAppRecord.scanAll(paths: paths).map { record in
            lock.lock()
            let state = states[record.id] ?? .notRunning
            lock.unlock()
            return GuestApp(
                id: record.id,
                displayName: record.displayName,
                state: state,
                isSigned: hasCodeSignature(record.bundlePath),
                isHidden: record.isHidden,
                isLocked: record.isLocked,
                containerIdentifier: record.containers.first?.folderName,
                defaultClassicMode: record.defaultClassicMode
            )
        }
    }

    // MARK: - Helpers

    private func setState(_ state: ContainerState, for bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        states[bundleID] = state
    }

    /// Presence of a `_CodeSignature` folder. Interim proxy for "signed"
    /// until Wave L can check signature validity (`LCMachOUtils`).
    private func hasCodeSignature(_ bundlePath: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: bundlePath.appendingPathComponent("_CodeSignature", isDirectory: true).path
        )
    }
}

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

    /// Guest launch signing: patch the executable, sign the bundle in
    /// place and sign the tweak folders (base `LCAppModel.signApp`).
    /// Injectable for tests (records the call instead of signing).
    public typealias GuestSigner = @Sendable (GuestAppRecord) async throws -> Void

    private let paths: RuntimePaths
    private let signingEngine: any SigningEngine
    private let multitaskService: (any MultitaskService)?
    private let jitService: (any JITService)?
    private let launchEntry: GuestLaunchEntry
    private let classicRelauncher: ClassicRelauncher
    private let guestSigner: GuestSigner?
    private let configuration: Configuration
    private let lock = NSLock()
    private var states: [String: ContainerState] = [:]

    /// - Parameters:
    ///   - paths: Runtime filesystem paths.
    ///   - signingEngine: Phase 2 signing engine (certificate gate only;
    ///     the in-place launch sign is Wave L block (b)).
    ///   - multitaskService: Wave 3 service; nil until wired.
    ///   - jitService: Wave 4 service; nil until wired.
    ///   - launchEntry: `selected` handoff keys (injectable for tests).
    ///   - classicRelauncher: classic relaunch hook (default: the
    ///     vendored `LCSharedUtils` core).
    ///   - guestSigner: launch-signing hook (default: the real
    ///     `signGuest` below, via `LCAppInfo` + `TweakSigner`).
    public init(
        paths: RuntimePaths = .standard,
        signingEngine: any SigningEngine,
        multitaskService: (any MultitaskService)? = nil,
        jitService: (any JITService)? = nil,
        launchEntry: GuestLaunchEntry? = nil,
        classicRelauncher: ClassicRelauncher? = nil,
        guestSigner: GuestSigner? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.paths = paths
        self.signingEngine = signingEngine
        self.multitaskService = multitaskService
        self.jitService = jitService
        self.launchEntry = launchEntry ?? GuestLaunchEntry(paths: paths)
        self.classicRelauncher = classicRelauncher ?? { classicMode in
            _ = LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)
        }
        self.guestSigner = guestSigner
        self.configuration = configuration
    }

    // MARK: - RuntimeService

    public func launchGuest(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        lock.lock()
        let current = states[bundleID] ?? .notRunning
        lock.unlock()
        // Base `runApp`: an already-running app is a silent no-op.
        if current == .launching || current == .running {
            return
        }
        guard let container = record.containers.first else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNoContainer"))
        }
        setState(.launching, for: bundleID)
        var didLaunch = false
        defer {
            if !didLaunch {
                setState(.notRunning, for: bundleID)
            }
        }

        // Certificate gate + launch signing (base `signApp`, before the
        // selection is written): validate the certificate, then patch
        // the executable, sign the bundle in place and sign the tweaks.
        if !record.dontSign, !configuration.lcDontSignApp {
            _ = try await signingEngine.validateCertificate()
            if let guestSigner {
                try await guestSigner(record)
            } else {
                try await signGuest(record: record)
            }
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
                throw AppError.runtime(reason: LocalizedText.string("runtime.error.jitServiceNotWired"))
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
            throw AppError.runtime(reason: LocalizedText.string("runtime.error.appNotRunning", bundleID))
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

    /// Launch signing (base `LCAppModel.signApp`): patch the guest
    /// executable and sign the bundle in place, then sign the guest's
    /// tweak folder and the global tweak folder, in that order.
    ///
    /// The `LCAppInfo` step reports success with a non-nil error string
    /// when the post-sign check passes (base ignores the string unless
    /// success is false); only a failed sign with an error throws.
    /// A guest without a tweak folder skips both tweak signings (base
    /// `guard let tweakFolder ... else { return }`).
    private func signGuest(record: GuestAppRecord) async throws {
        // `LCAppInfo(bundlePath:)` is failable in Swift: the vendored
        // header carries no nullability annotations, so the importer
        // makes the init `init?` even though the implementation never
        // returns nil. Unwrap explicitly (CI run 48016523828:
        // "value of optional type 'LCAppInfo?' must be unwrapped").
        guard let appInfo = LCAppInfo(bundlePath: record.bundlePath.path) else {
            throw AppError.signing(reason: LocalizedText.string("runtime.error.guestInfoUnreadable"))
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            appInfo.patchExecAndSignIfNeed(completionHandler: { success, errorInfo in
                if success || errorInfo == nil {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: AppError.signing(reason: errorInfo ?? LocalizedText.string("runtime.error.signingFailed")))
                }
            }, progressHandler: { _ in }, forceSign: false)
        }
        guard let tweakFolder = record.tweakFolder else { return }
        let guestTweakURL = record.isShared
            ? paths.lcGroupTweakPath.appendingPathComponent(tweakFolder)
            : paths.tweakPath.appendingPathComponent(tweakFolder)
        try await TweakSigner.signTweaks(tweakFolderURL: guestTweakURL, fileSigner: bridgeFileSigner)
        try await TweakSigner.signTweaks(tweakFolderURL: paths.tweakPath, fileSigner: bridgeFileSigner)
    }

    /// File signer for `TweakSigner`, over the `GuestSigningBridge`
    /// (set by `DependencyContainer` at startup).
    private func bridgeFileSigner(fileURLs: [URL]) async throws {
        guard let bridge = GuestSigningBridge.shared else {
            throw AppError.signing(reason: LocalizedText.string("runtime.error.signingBridgeNotWired"))
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.signFiles(at: fileURLs) { success, error in
                if success || error == nil {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? AppError.signing(reason: LocalizedText.string("runtime.error.signingFailed")))
                }
            }
        }
    }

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

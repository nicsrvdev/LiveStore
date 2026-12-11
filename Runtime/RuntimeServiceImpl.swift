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
// `guestState` is in-memory only (`.notRunning` for anything this
// service did not just start), but `terminateGuest` really closes
// a guest running on the multitask stage through
// `MultitaskManager.terminateApps`, whether or not this service
// launched it; only a guest with no stage window falls back to
// clearing the in-memory state (classic mode runs in this
// process, so there is nothing separate to kill).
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
    /// Second parameter is the force flag: false for launch signing
    /// (`patchExecAndSignIfNeed` forceSign: false), true for
    /// `forceResignGuest` (forceSign: true).
    public typealias GuestSigner = @Sendable (GuestAppRecord, Bool) async throws -> Void

    /// Restore an already-running guest's window to the front
    /// (base `LCAppModel.bringExistingMultitaskWindowIfNeeded`:
    /// native window first in native mode, virtual dock window
    /// first otherwise). Parameter is the container folder name;
    /// returns false when no live window exists for it, so the
    /// caller falls through to a fresh launch. Injectable for
    /// tests (records the call instead of touching windows).
    public typealias WindowRestorer = @Sendable (String) async -> Bool

    /// What a launch tap does when the guest may already be
    /// running. Pure, so the restore-vs-relaunch decision is
    /// unit-tested without windows.
    public enum ExistingGuestLaunchDecision: Equatable, Sendable {
        /// A launch is already in flight; do nothing.
        case waitForLaunch
        /// The guest is (or may be) on stage: bring its window
        /// to the front; only a failed restore falls through
        /// to a fresh launch.
        case tryRestore
        /// Not running: launch from scratch.
        case freshLaunch
    }

    public static func existingGuestLaunchDecision(
        state: ContainerState,
        isContainerRegistered: Bool
    ) -> ExistingGuestLaunchDecision {
        switch state {
        case .launching:
            return .waitForLaunch
        case .running, .suspended:
            return .tryRestore
        case .notRunning, .terminated:
            // Launched outside this service (stage / JIT tool
            // guest) still restores instead of relaunching.
            return isContainerRegistered ? .tryRestore : .freshLaunch
        }
    }

    private let paths: RuntimePaths
    private let signingEngine: any SigningEngine
    private let multitaskService: (any MultitaskService)?
    private let jitService: (any JITService)?
    private let launchEntry: GuestLaunchEntry
    private let classicRelauncher: ClassicRelauncher
    private let guestSigner: GuestSigner?
    private let windowRestorer: WindowRestorer
    private let configuration: Configuration
    private let launchDefaults: UserDefaults
    private var resigning: Set<String> = []
    private let logger: UnifiedLogger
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
        windowRestorer: WindowRestorer? = nil,
        configuration: Configuration = Configuration(),
        launchDefaults: UserDefaults = .standard,
        logger: UnifiedLogger = .shared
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
        self.windowRestorer = windowRestorer ?? { containerFolderName in
            await Self.restoreRunningWindow(
                containerFolderName: containerFolderName,
                modeRawValue: configuration.lcMultitaskMode
            )
        }
        self.configuration = configuration
        self.launchDefaults = launchDefaults
        self.logger = logger
    }

    // MARK: - RuntimeService

    /// Default launch: the per-app / global multitask preference
    /// decides classic vs stage, exactly as before the explicit
    /// modes existed.
    public func launchGuest(bundleID: String) async throws {
        try await launchGuest(bundleID: bundleID, mode: nil)
    }

    public func launchGuest(bundleID: String, mode: GuestLaunchMode) async throws {
        try await launchGuest(bundleID: bundleID, mode: mode as GuestLaunchMode?)
    }

    private func launchGuest(bundleID: String, mode: GuestLaunchMode?) async throws {
        do {
            try await launchGuestImpl(bundleID: bundleID, mode: mode)
        } catch {
            // 客人启动失败统一出口（含 ObjC 启动核心经
            // LCAppInfo completion 返回的签名 errorInfo、证书门、
            // JIT / 多任务失败）：弹窗的同时记 error 日志
            // （P8-023）。ObjC 侧不直接写日志——errorInfo 已有
            // 现成桥接回 Swift，在此落日志是最小侵入方案。
            logger.error(
                error,
                context: "客人启动失败（\(bundleID)）",
                category: .runtime
            )
            throw error
        }
    }

    private func launchGuestImpl(bundleID: String, mode: GuestLaunchMode?) async throws {
        try BundleIDValidator.validate(bundleID)
        guard var record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        lock.lock()
        let current = states[bundleID] ?? .notRunning
        lock.unlock()
        // Already running (e.g. minimized to the dock / PiP):
        // bring the existing window back to the front, exactly
        // like base `runApp` / the app grid. The old silent
        // no-op here made a minimized guest unreachable from
        // its home icon — the in-memory `.running` state is
        // never cleared on minimize or exit, so every later
        // tap did nothing until the app restarted. A failed
        // restore means the window is really gone (closed, or
        // stale state), so fall through to a fresh launch
        // instead of swallowing the tap.
        let containerFolderName = record.currentContainer?.folderName
        let isRegistered = containerFolderName.map {
            MultitaskManager.isUsing(container: $0)
        } ?? false
        switch Self.existingGuestLaunchDecision(
            state: current,
            isContainerRegistered: isRegistered
        ) {
        case .waitForLaunch:
            return
        case .tryRestore:
            if let containerFolderName,
               await windowRestorer(containerFolderName) {
                setState(.running, for: bundleID)
                logger.info(
                    "已运行客人窗口已恢复到前台（\(bundleID)）",
                    category: .runtime
                )
                return
            }
            if current == .running || current == .suspended {
                logger.info(
                    "客人运行状态已过期，重新启动（\(bundleID)）",
                    category: .runtime
                )
                setState(.notRunning, for: bundleID)
            }
        case .freshLaunch:
            break
        }
        // P8-016 self-healing: a guest imported before install-time
        // provisioning has no container (no `LCAppInfo.plist` at
        // all, which the bootstrap also cannot read). Base `runApp`
        // creates and assigns a default container in exactly this
        // state instead of failing; do the same, then re-read the
        // record so signing/selection see the assigned container.
        // Also heal a container that exists only on paper — legacy
        // `LCDataUUID` synthesis, or a folder/info plist deleted
        // out from under the app — by materializing it (data in
        // the folder is preserved). Bookmark containers live
        // outside the data root and are never shadow-created.
        // The no-container error below remains for the true-failure
        // case where provisioning produced nothing launchable.
        let appInfo = NSDictionary(
            contentsOf: record.bundlePath.appendingPathComponent("LCAppInfo.plist")
        ) as? [String: Any]
        let hasAssignedContainer = (appInfo?["LCContainers"] as? [[String: Any]])?
            .contains { ($0["folderName"] as? String)?.isEmpty == false } == true
        let needsProvisioning = !hasAssignedContainer || (record.currentContainer.map { container in
            container.bookmarkData == nil && !FileManager.default.fileExists(
                atPath: container.containerURL
                    .appendingPathComponent("LCContainerInfo.plist").path
            )
        } ?? true)
        if needsProvisioning {
            _ = try GuestContainerProvisioner.ensureDefaultContainer(
                bundlePath: record.bundlePath,
                bundleID: bundleID,
                displayName: record.displayName,
                isShared: record.isShared,
                dataRoot: record.isShared ? paths.lcGroupDataPath : paths.dataPath,
                additionalDataRoots: [record.isShared ? paths.dataPath : paths.lcGroupDataPath]
            )
            if let healed = GuestAppRecord.load(
                bundlePath: record.bundlePath, isShared: record.isShared, paths: paths
            ) {
                record = healed
            }
        }
        guard let container = record.currentContainer else {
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
                try await guestSigner(record, false)
            } else {
                try await signGuest(record: record, force: false)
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

        // Multitask stage decision. Explicit `.multitask` /
        // `.smallWindow` force the stage and fail honestly when it
        // cannot host this guest (classic-only app, stage not
        // wired) instead of silently falling back to classic; the
        // default (nil) keeps base `LCAppModel.runApp` semantics
        // (classicMode == 0 && shouldLaunchInMultitaskMode).
        let wantsStage: Bool
        switch mode {
        case .single:
            wantsStage = false
        case .multitask, .smallWindow:
            guard !record.classicMode else {
                throw AppError.runtime(reason: LocalizedText.string("common.error.operationFailed"))
            }
            guard multitaskService != nil else {
                throw AppError.runtime(reason: LocalizedText.string("jit.error.stageNotWired", bundleID))
            }
            wantsStage = true
        case nil:
            if record.classicMode || multitaskService == nil {
                wantsStage = false
            } else {
                wantsStage = await multitaskService!.shouldLaunchInMultitaskMode(bundleID: bundleID)
            }
        }
        if wantsStage, let multitaskService {
            // One-shot window-size override (fork
            // `LCNextLaunchMaximizedOverride`): small-window
            // launches write false + a fresh stamp right before
            // opening the stage; the window controller consumes
            // and clears it, and ignores it after 30 s. An
            // explicit multitask launch clears any stale override
            // so the global maximized default decides. The
            // default path leaves the keys untouched (fork expiry
            // semantics).
            if mode == .smallWindow {
                launchDefaults.set(false, forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride)
                launchDefaults.set(
                    Date.timeIntervalSinceReferenceDate,
                    forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverrideStamp
                )
            } else if mode == .multitask {
                launchDefaults.removeObject(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverride)
                launchDefaults.removeObject(forKey: GuestLaunchEntry.Keys.nextLaunchMaximizedOverrideStamp)
            }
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

    /// Force re-sign the guest bundle and its tweak folders
    /// (base `LCAppModel.forceResign` → `signApp(force: true)` →
    /// `patchExecAndSignIfNeed` forceSign: true, then tweak
    /// signing). Refuses while the guest is launching / running /
    /// suspended or already being re-signed, and for dontSign
    /// guests (the original asks to turn dontSign off first; the
    /// backend does not flip that setting silently). Every
    /// failure is logged and rethrown.
    public func forceResignGuest(bundleID: String) async throws {
        do {
            try BundleIDValidator.validate(bundleID)
            guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
                throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
            }
            lock.lock()
            let current = states[bundleID] ?? .notRunning
            let alreadyResigning = resigning.contains(bundleID)
            if current != .launching, current != .running, current != .suspended,
               !alreadyResigning {
                resigning.insert(bundleID)
            }
            lock.unlock()
            guard current != .launching, current != .running, current != .suspended,
                  !alreadyResigning else {
                throw AppError.runtime(reason: LocalizedText.string("common.error.operationFailed"))
            }
            defer {
                lock.lock()
                resigning.remove(bundleID)
                lock.unlock()
            }
            guard !record.dontSign, !configuration.lcDontSignApp else {
                throw AppError.runtime(reason: LocalizedText.string("common.error.operationFailed"))
            }
            _ = try await signingEngine.validateCertificate()
            // P8-040：forceSign 本身不触发 patch（patch 只看
            // LCPatchRevision），已更新坏掉的应用（如 MH_EXECUTE
            // 未转 MH_DYLIB）重签完仍打不开。先清 patch 衍生键，
            // 让 signGuest 的 patchExecAndSignIfNeed 重新 patch。
            try clearPatchRevision(for: record)
            if let guestSigner {
                try await guestSigner(record, true)
            } else {
                try await signGuest(record: record, force: true)
            }
            logger.info("客人强制重签完成（\(bundleID)）", category: .runtime)
        } catch {
            logger.error(
                error,
                context: "客人强制重签失败（\(bundleID)）",
                category: .runtime
            )
            throw error
        }
    }

    public func terminateGuest(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        // On stage: really close the window(s) and wait for the
        // exit cleanup to unregister. This also covers guests
        // this service did not launch (stage / JIT tool guests),
        // whose in-memory state here is `.notRunning`. If a
        // registered container cannot be closed (no host window,
        // or still alive after the bound), throw and keep the
        // state — never report a fake termination.
        let registered = GuestAppRecord.scanAll(paths: paths)
            .filter { $0.id == bundleID }
            .flatMap { $0.containers.map(\.folderName) }
            .filter { MultitaskManager.isUsing(container: $0) }
        if !registered.isEmpty {
            let stopped = await MultitaskManager.terminateApps(
                containers: registered
            )
            guard stopped.count == registered.count else {
                throw AppError.runtime(reason: LocalizedText.string("common.error.operationFailed"))
            }
            setState(.terminated, for: bundleID)
            logger.info("客人已关闭（\(bundleID)）", category: .runtime)
            return
        }
        lock.lock()
        let current = states[bundleID] ?? .notRunning
        lock.unlock()
        guard current == .launching || current == .running || current == .suspended else {
            throw AppError.runtime(reason: LocalizedText.string("runtime.error.appNotRunning", bundleID))
        }
        // No stage window: classic mode runs the guest in this
        // process (relaunched), so clearing the state is all
        // there is to do from here.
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
                containerIdentifier: record.currentContainer?.folderName,
                defaultClassicMode: record.defaultClassicMode
            )
        }
    }

    /// Default window restorer: native window in native mode,
    /// virtual dock window otherwise, each falling back to the
    /// other (the mode may have been switched mid-session).
    /// Gated on the multitask registry so a stale `.running`
    /// state never creates the dock manager (its init touches
    /// the key window) for a guest that is not on stage.
    private static func restoreRunningWindow(
        containerFolderName: String,
        modeRawValue: Int?
    ) async -> Bool {
        guard MultitaskManager.isUsing(container: containerFolderName) else {
            return false
        }
        return await MainActor.run {
            if modeRawValue == 1 {
                if MultitaskWindowManager.openExistingAppWindow(
                    dataUUID: containerFolderName
                ) {
                    return true
                }
                return MultitaskDockManager.shared
                    .bringMultitaskViewToFront(uuid: containerFolderName)
            }
            if MultitaskDockManager.shared
                .bringMultitaskViewToFront(uuid: containerFolderName) {
                return true
            }
            return MultitaskWindowManager.openExistingAppWindow(
                dataUUID: containerFolderName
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
    private func signGuest(record: GuestAppRecord, force: Bool) async throws {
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
            }, progressHandler: { _ in }, forceSign: force)
        }
        guard let tweakFolder = record.tweakFolder else { return }
        let guestTweakURL = record.isShared
            ? paths.lcGroupTweakPath.appendingPathComponent(tweakFolder)
            : paths.tweakPath.appendingPathComponent(tweakFolder)
        try await TweakSigner.signTweaks(tweakFolderURL: guestTweakURL, force: force, fileSigner: bridgeFileSigner)
        try await TweakSigner.signTweaks(tweakFolderURL: paths.tweakPath, force: force, fileSigner: bridgeFileSigner)
    }

    /// 清掉客人 LCAppInfo.plist 里的 patch 衍生键（P8-040）。
    /// 下次 patchExecAndSignIfNeed 见 LCPatchRevision 缺失即重新
    /// patch 可执行文件（MH_EXECUTE → MH_DYLIB）再签名。
    /// 其他键（容器指定 / 设置）原样保留。
    private func clearPatchRevision(for record: GuestAppRecord) throws {
        let appInfoURL = record.bundlePath.appendingPathComponent("LCAppInfo.plist")
        guard var appInfo = NSDictionary(contentsOf: appInfoURL) as? [String: Any] else {
            return
        }
        for key in ["LCPatchRevision", "LCTweakLoaderCantInject", "segCountMismatch"] {
            appInfo.removeValue(forKey: key)
        }
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: appInfo, format: .binary, options: 0
            )
            try data.write(to: appInfoURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: error.localizedDescription)
        }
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

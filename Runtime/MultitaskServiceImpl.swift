// MultitaskServiceImpl.swift — LiveStore Phase 3 Wave 3
//
// Multitask stage bookkeeping on top of the vendored `MultitaskManager`
// registry. Window-mode persistence uses the frozen `LCMultitaskMode` key
// (App Group suite; 0 = virtual, 1 = native — base `MultitaskMode` raw
// values). The launch-mode decision mirrors base
// `LCAppModel.shouldLaunchInMultitaskMode`: a per-app `MultitaskSpecified`
// override wins, otherwise the global `LCLaunchInMultitaskMode` switch.
//
// Track A limitation (see `docs/PHASE3_PLAN.md` §1): opening a stage
// needs the LiveProcess extension process (Wave L, litehook) plus a
// window host. L2 landed the appex and the multitask engine
// (`AppSceneViewController`, PiP, UIKit hooks); the window hosts —
// virtual `DecoratedAppSceneViewController` (needs `MultitaskDockManager`,
// L3 with `MultitaskDockView.swift` + `LCAppInfo`) and the native
// SwiftUI appView window (Phase 7) — are not here yet, so
// `openAppOnStage` still throws a clear `AppError.runtime` instead of
// registering a container that has no stage. `closeAppOnStage` only
// unregisters containers the registry actually holds.

import Foundation

/// Multitask stage service.
public final class MultitaskServiceImpl: MultitaskService, @unchecked Sendable {

    /// The stage host is not linked until Wave L finishes (L3): the
    /// LiveProcess appex landed in L2, but the window hosts are not
    /// here yet — virtual `DecoratedAppSceneViewController` needs
    /// `MultitaskDockManager` (L3) and the native window needs the
    /// Phase 7 SwiftUI app structure.
    public static let coreNotLinkedReason =
        "多任务舞台尚未链接：LiveProcess 扩展进程已就绪（Wave L L2），但窗口宿主（DecoratedAppSceneViewController / MultitaskDockManager）随 L3 落地。"

    private let configuration: Configuration
    private let paths: RuntimePaths

    public init(configuration: Configuration = Configuration(), paths: RuntimePaths = .standard) {
        self.configuration = configuration
        self.paths = paths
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
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }),
              record.containers.first != nil else {
            throw AppError.validation(reason: "应用未找到或没有容器：\(bundleID)")
        }
        // Stage creation needs the LiveProcess extension process (Wave L)
        // plus a window host (L3). Do not register the container: without
        // a stage it would falsely report as running.
        throw AppError.runtime(reason: Self.coreNotLinkedReason)
    }

    public func closeAppOnStage(bundleID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }),
              let container = record.containers.first else {
            throw AppError.validation(reason: "应用未找到或没有容器：\(bundleID)")
        }
        guard MultitaskManager.terminateApp(container: container.folderName) else {
            throw AppError.runtime(reason: "应用不在多任务舞台上：\(bundleID)")
        }
    }
}

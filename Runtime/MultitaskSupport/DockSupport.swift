// DockSupport.swift
//
// Shared helpers for the vendored multitask dock (`MultitaskDockView.swift`)
// and fan (`LCFanQuickSwitch.swift`). Small pieces taken from base, kept
// together so neither vendored file carries its own copy
// ("base" = upstream project, not part of this repo):
// - the App Group UserDefaults singleton (base `LCUtils.appGroupUserDefault`)
// - the Liquid Glass probe (base `SharedModel.isLiquidGlassEnabled`)
// - the `.liquidGlass` modifier and `IconImageView` (base
//   `ViewExtensions.swift`; nothing else is taken from that file).

import Foundation
import SwiftUI

/// The App Group suite (`LCUtils.appGroupUserDefault` in base).
///
/// A single shared instance: `@AppStorage(store:)` observation needs a
/// stable object, not a fresh `UserDefaults(suiteName:)` per access.
/// The suite is the same one the ObjC side opens as `lcSharedDefaults`.
enum LiveStoreSharedDefaults {
    static let shared: UserDefaults = UserDefaults(suiteName: LCSharedUtils.appGroupID()) ?? .standard
}

/// Liquid Glass availability probe (base `SharedModel.isLiquidGlassEnabled`).
///
/// Resolves the private `_UISolariumEnabled` symbol; false when absent.
/// Named `LiveStoreLiquidGlass` (not `SharedModel`) so it cannot collide
/// with the full `SharedModel` Phase 7 will vendor.
enum LiveStoreLiquidGlass {
    static let isEnabled: Bool = {
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_UISolariumEnabled") {
            return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)()
        }
        return false
    }()
}

extension View {
    /// Liquid Glass with a caller-provided fallback, safe on iOS versions
    /// below 26. (Base `ViewExtensions.swift`, verbatim.)
    ///
    /// Both branches return `AnyView`, so the iOS 26-only `Glass` type never
    /// appears in the caller's static view type. On iOS < 26 the Swift runtime
    /// therefore never has to resolve `SwiftUI.Glass` metadata — which does
    /// not exist in old SwiftUI — and the first render cannot abort with a
    /// type-lookup abort. LiveStore 1.0.36 crashed exactly this way on
    /// iOS 15.5 (`swift_getAssociatedTypeWitnessSlowImpl` →
    /// `swift_getTypeByMangledName` → `decodeMangledType` → abort
    /// while building the home screen, whose top bar applied `.glassEffect`
    /// inside `@ViewBuilder` conditionals). On iOS 26+ the visual result is
    /// unchanged: real Liquid Glass when `enabled`, the caller's fallback
    /// otherwise.
    func liquidGlass<S: Shape, Fallback: View>(
        in shape: S,
        interactive: Bool = false,
        enabled: Bool = true,
        @ViewBuilder fallback: (Self) -> Fallback
    ) -> some View {
        // `glassEffect` only exists in the iOS 26 SDK (Swift 6.2+ /
        // Xcode 26+); CI builds with Xcode 16.4 (iOS 18.5 SDK), where
        // the symbol is unknown even behind #available. Compile the
        // glass branch only where the SDK has it; older toolchains
        // always take the fallback (the runtime probe
        // `LiveStoreLiquidGlass.isEnabled` is false there anyway).
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), enabled {
            AnyView(glassEffect(.regular.interactive(interactive), in: shape))
        } else {
            AnyView(fallback(self))
        }
        #else
        AnyView(fallback(self))
        #endif
    }
}

/// App icon with the dock's corner ratio. (Base `ViewExtensions.swift`, verbatim.)
struct IconImageView: View {
    var icon: UIImage

    var body: some View {
        GeometryReader { g in
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: g.size.width * 0.2667))
        }
    }
}

/// Auto-relaunch of a terminated multitask guest (base
/// `MultitaskAppWindow.swift`, where it sits next to the Phase 7
/// native window host; the virtual window host calls it too, so it
/// lands here with the dock support helpers). Adaptations:
/// `LCUtils.appGroupUserDefault` → `LiveStoreSharedDefaults.shared`;
/// `MultitaskMode` int read directly (0 = virtual window); the guest
/// lookup goes through `GuestAppRecord.scanAll` (no `DataManager`);
/// relaunch records the `selected` handoff and calls the launch
/// decision function (base `LCAppModel.runApp(multitask:)`).
@objcMembers
final class MultitaskRelaunchManager: NSObject {
    private static var pendingKeys: Set<String> = []
    private static let pendingLock = NSLock()

    static func scheduleRelaunchIfNeeded(bundleId: String, dataUUID: String, isManualTermination: Bool) {
        let defaults = LiveStoreSharedDefaults.shared
        guard defaults.bool(forKey: "LCSkipTerminatedScreen"),
              defaults.bool(forKey: "LCRestartTerminatedApp"),
              defaults.integer(forKey: "LCMultitaskMode") == 0,
              !isManualTermination else { return }

        let key = "\(bundleId)#\(dataUUID)"
        guard markPendingIfNeeded(key: key) else { return }

        Task {
            defer { clearPending(key: key) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            await relaunchApp(bundleId: bundleId, dataUUID: dataUUID)
        }
    }

    private static func markPendingIfNeeded(key: String) -> Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        if pendingKeys.contains(key) {
            return false
        }
        pendingKeys.insert(key)
        return true
    }

    private static func clearPending(key: String) {
        pendingLock.lock()
        pendingKeys.remove(key)
        pendingLock.unlock()
    }

    private static func relaunchApp(bundleId: String, dataUUID: String) async {
        guard let record = GuestAppRecord.scanAll(paths: .standard)
                .first(where: { $0.relativeBundlePath == bundleId }),
              let lastLaunched = record.lastLaunched,
              lastLaunched.distance(to: .now) > 2
        else {
            return
        }

        let entry = GuestLaunchEntry()
        entry.write(relativeBundlePath: record.relativeBundlePath, containerFolderName: dataUUID)
        LCMultitaskLauncher.launchMultitaskGuestApp(record.displayName ?? bundleId) { _, error in
            if let error {
                print("Failed to restart \(bundleId): \(error)")
            }
        }
    }
}

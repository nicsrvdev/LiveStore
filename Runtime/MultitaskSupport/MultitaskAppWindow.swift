// MultitaskAppWindow.swift — LiveStore Phase 7 Wave 5a (native window host)
//
// Vendored from base
// `LiveContainerSwiftUI/MultitaskSupport/MultitaskAppWindow.swift`
// (`MultitaskAppInfo` / `MultitaskWindowManager` /
// `AppSceneViewSwiftUI` / `MultitaskAppWindow`), adapted at the app
// boundary only. `MultitaskRelaunchManager` is NOT vendored again —
// the adapted copy already lives in `DockSupport.swift`.
//
// Adaptations:
// - `DataManager.shared.model.enableMultipleWindow` /
//   `mainWindowOpened` → static state on `MultitaskWindowManager`
//   (this file). The main window marks `mainWindowOpened` through
//   `multitaskWindowActionRegistrar()` (coordinator wiring in
//   `LiveStoreApp`'s Main `WindowGroup`); the cold-start first-scene
//   logic below reads it exactly as base read the model flag.
// - `DataManager.shared.model.pidCallback` (a single global slot) →
//   the callback is stored on the `appDict` entry it belongs to and
//   consumed once by the window that initializes, so two native
//   windows opening back to back cannot steal each other's pid.
// - `LCUtils.appGroupUserDefault` → `LiveStoreSharedDefaults.shared`
//   (`DockSupport.swift`); `MultitaskMode` is read as the stored
//   `LCMultitaskMode` int (0 = virtual, 1 = native), matching
//   `MultitaskDockView` / `MultitaskRelaunchManager`.
// - `"...".loc` → `LS("...")` with the same keys
//   (`lc.multitaskAppWindow.appTerminated`, `lc.common.copy`,
//   `common.close` — all already in Localizable.xcstrings).
// - Base's `@EnvironmentObject SceneDelegate` (window/session lookup)
//   → a scene probe view in this file reporting its own
//   `UIWindowScene`; the unified app has no `SceneDelegate`, and the
//   window only ever needs its own scene (disconnect match + scene
//   destruction), never another scene's.
// - Base's static `@Environment(\.openWindow)` on the manager is kept
//   as the fallback, but a static environment wrapper is never
//   installed on a view, so the real action is captured from a live
//   view (`registerOpenWindowAction`, called by the registrar
//   modifier on the main window and by every app window) and
//   preferred when present.
// - Main-queue GCD hops → `Task { @MainActor in ... }` /
//   `Task.sleep` (codebase rule, see `scripts/validate.py`).
// - `appDict` access is lock-protected; base's plain static
//   dictionary was a data race between the launcher (main queue),
//   the service layer, and window initialization callbacks.

import Foundation
import SwiftUI
import UIKit

@available(iOS 16.1, *)
struct MultitaskAppInfo {
    var displayName: String
    var dataUUID: String
    var bundleId: String
    /// One-shot pid callback for this window's launch (base kept a
    /// single global slot on the shared model). Consumed and cleared
    /// by `MultitaskWindowManager.consumePidCallback(dataUUID:)`.
    var pidCallback: ((NSNumber, Error?) -> Void)?

    init(displayName: String, dataUUID: String, bundleId: String,
         pidCallback: ((NSNumber, Error?) -> Void)? = nil) {
        self.displayName = displayName
        self.dataUUID = dataUUID
        self.bundleId = bundleId
        self.pidCallback = pidCallback
    }
}

@available(iOS 16.1, *)
@objc final class MultitaskWindowManager: NSObject {
    /// Base verbatim: the fallback window-opening action. A static
    /// environment wrapper is never installed on a view, so this
    /// only ever yields SwiftUI's default action; the captured
    /// action below is the one that really opens windows.
    @Environment(\.openWindow) static var openWindow

    /// Base `SharedModel.enableMultipleWindow`: set when a native
    /// app window is requested. Static state in this file (the
    /// unified app has no shared model object to hang it on).
    @objc static var enableMultipleWindow = false

    /// Base `SharedModel.mainWindowOpened`: true while the main
    /// window's content is on screen (set by
    /// `multitaskWindowActionRegistrar()`). The cold-start
    /// first-scene logic in `MultitaskAppWindow` reads it to decide
    /// whether it must open the Main window before closing itself.
    @objc static var mainWindowOpened = false

    private static let lock = NSLock()
    private static var appDictStorage: [String: MultitaskAppInfo] = [:]
    private static var capturedOpenWindow: OpenWindowAction?

    /// Test hook: when set, window requests are recorded here
    /// instead of going to SwiftUI. Production code never sets it.
    static var openWindowOverride: ((String) -> Void)?

    /// Native windows by dataUUID (base `appDict`, keyed the same).
    /// A snapshot copy; mutate through the methods below.
    static var appDict: [String: MultitaskAppInfo] {
        lock.lock()
        defer { lock.unlock() }
        return appDictStorage
    }

    /// Capture the real `openWindow` action from a live view. Called
    /// by `multitaskWindowActionRegistrar()` on the main window and
    /// by every `MultitaskAppWindow` on appear, so the action is
    /// always one SwiftUI installed in a scene.
    class func registerOpenWindowAction(_ action: OpenWindowAction) {
        lock.lock()
        capturedOpenWindow = action
        lock.unlock()
    }

    /// The native-mode decision (base `launchMultitaskGuestApp`):
    /// native windows need multi-scene support and the stored
    /// `LCMultitaskMode` int == 1. Single source for the ObjC
    /// launcher and the service layer; pure, so it is unit-tested.
    @objc class func shouldUseNativeWindow(supportsMultipleScenes: Bool, modeRawValue: Int) -> Bool {
        supportsMultipleScenes && modeRawValue == 1
    }

    @objc class func openAppWindow(displayName: String, dataUUID: String, bundleId: String, pidCallback: ((NSNumber, Error?) -> Void)?) {
        enableMultipleWindow = true
        lock.lock()
        appDictStorage[dataUUID] = MultitaskAppInfo(
            displayName: displayName, dataUUID: dataUUID,
            bundleId: bundleId, pidCallback: pidCallback
        )
        lock.unlock()
        requestAppWindow(dataUUID: dataUUID)
    }

    /// Bring an already-open native window to the front (base
    /// `openExistingAppWindow`). Returns false when no native
    /// window is registered for the container, so the caller can
    /// fall through to a fresh launch.
    @objc class func openExistingAppWindow(dataUUID: String) -> Bool {
        lock.lock()
        let exists = appDictStorage.values.contains(where: { $0.dataUUID == dataUUID })
        lock.unlock()
        guard exists else { return false }
        requestAppWindow(dataUUID: dataUUID)
        return true
    }

    /// Ask the native window hosting `dataUUID` to close (the
    /// `MultitaskCloseWindowRequested` notification
    /// `MultitaskAppWindow` listens for; base posted it from the app
    /// list's red X). Delivered on the main actor, where SwiftUI's
    /// `onReceive` expects it.
    class func requestClose(dataUUID: String) async {
        await MainActor.run {
            NotificationCenter.default.post(
                name: NSNotification.MultitaskCloseWindowRequested,
                object: nil,
                userInfo: ["dataUUID": dataUUID]
            )
        }
    }

    /// Drop a container's native-window entry once its window
    /// closes or its guest exits. Without this the entry outlived
    /// the window: `terminateApp` would post the close request to
    /// nobody and report success (a fake close), and
    /// `openExistingAppWindow` would resurrect a dead window
    /// instead of launching fresh.
    class func removeAppWindow(dataUUID: String) {
        lock.lock()
        defer { lock.unlock() }
        appDictStorage.removeValue(forKey: dataUUID)
    }

    /// The registered info for a container, if a native window was
    /// opened for it.
    class func appInfo(dataUUID: String) -> MultitaskAppInfo? {
        lock.lock()
        defer { lock.unlock() }
        return appDictStorage[dataUUID]
    }

    /// Take (and clear) the one-shot pid callback registered for a
    /// window, so it fires exactly once, for its own launch.
    class func consumePidCallback(dataUUID: String) -> ((NSNumber, Error?) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        let callback = appDictStorage[dataUUID]?.pidCallback
        appDictStorage[dataUUID]?.pidCallback = nil
        return callback
    }

    /// Test/support hook: clear the registry and window state.
    class func resetForTests() {
        lock.lock()
        appDictStorage.removeAll()
        openWindowOverride = nil
        lock.unlock()
        enableMultipleWindow = false
        mainWindowOpened = false
    }

    private class func requestAppWindow(dataUUID: String) {
        if let openWindowOverride {
            openWindowOverride(dataUUID)
            return
        }
        lock.lock()
        let action = capturedOpenWindow
        lock.unlock()
        if let action {
            action(id: "appView", value: dataUUID)
        } else {
            openWindow(id: "appView", value: dataUUID)
        }
    }
}

/// Main-window wiring for the native window host: captures the real
/// `openWindow` action for `MultitaskWindowManager` and maintains
/// `mainWindowOpened` while the main content is on screen. Apply to
/// the Main `WindowGroup`'s content in `LiveStoreApp` (coordinator
/// wiring; without it native windows cannot be opened and the
/// cold-start first scene cannot tell the main window is up).
@available(iOS 16.1, *)
struct MultitaskWindowActionRegistrar: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onAppear {
                MultitaskWindowManager.registerOpenWindowAction(openWindow)
                MultitaskWindowManager.mainWindowOpened = true
            }
            .onDisappear {
                MultitaskWindowManager.mainWindowOpened = false
            }
    }
}

@available(iOS 16.1, *)
extension View {
    /// See `MultitaskWindowActionRegistrar`.
    func multitaskWindowActionRegistrar() -> some View {
        modifier(MultitaskWindowActionRegistrar())
    }
}

/// Reports the `UIWindowScene` this view lands in. Replaces base's
/// `@EnvironmentObject SceneDelegate` window lookup: an app window
/// only needs its own scene.
@available(iOS 16.1, *)
private struct MultitaskSceneProbe: UIViewRepresentable {
    let onScene: (UIWindowScene) -> Void

    final class ProbeView: UIView {
        var onScene: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene {
                onScene?(scene)
            }
        }
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onScene = onScene
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onScene = onScene
    }
}

@available(iOS 16.1, *)
struct AppSceneViewSwiftUI: UIViewControllerRepresentable {
    @Binding var show: Bool
    let bundleId: String
    let dataUUID: String
    let initSize: CGSize
    let onAppInitialize: (Int32, Error?) -> Void

    class Coordinator: NSObject, AppSceneViewControllerDelegate {
        let onExit: () -> Void
        let onAppInitialize: (Int32, Error?) -> Void
        init(onAppInitialize: @escaping (Int32, Error?) -> Void, onExit: @escaping () -> Void) {
            self.onAppInitialize = onAppInitialize
            self.onExit = onExit
        }

        func appSceneVCAppDidExit(_: AppSceneViewController!) {
            onExit()
        }

        func appSceneVC(_ vc: AppSceneViewController!, didInitializeWithError error: (any Error)!) {
            Task { @MainActor in
                (vc.view.window?.windowScene?.statusBarManager as? LCStatusBarManager)?.nativeWindowViewController = vc
            }
            onAppInitialize(vc.pid, error)
        }

        func appSceneVCWillActivateScene(_ vc: AppSceneViewController!) {
            vc.updateSettings { settings in
                guard let settings else { return }
                let defaultInsets = vc.view.window?.safeAreaInsets ?? .zero
                settings.peripheryInsets = defaultInsets
                settings.safeAreaInsetsPortrait = defaultInsets
                settings.deviceOrientation = UIDevice.current.orientation
                settings.setInterfaceOrientation(UIApplication.shared.statusBarOrientation)
                if settings.interfaceOrientation().isLandscape {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.height, height: vc.view.frame.size.width))
                } else {
                    settings.setFrame(CGRect(x: 0, y: 0, width: vc.view.frame.size.width, height: vc.view.frame.size.height))
                }
            }
            // fix live resize
            vc.contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }

        func appSceneVC(_ vc: AppSceneViewController!, didUpdateFrom settings: UIMutableApplicationSceneSettings!, transitionContext context: Any!, lifecycleActionType actionType: UInt32) {
            settings.interruptionPolicy = 0
            //settings.peripheryInsets = vc.view.window?.safeAreaInsets ?? .zero
            vc.presenter.scene.updateSettings(settings, withTransitionContext: context, completion: nil)
            // Not sure what actionType 2 is, but it's only set when this scene enters foreground, so we can pass URL scheme here
            if actionType == 2, let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
                UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
                vc.openURLScheme(launchUrl)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let dataUUID = self.dataUUID
        return Coordinator(onAppInitialize: onAppInitialize, onExit: {
            // Guest exited: its native window is gone, so the
            // registry entry goes too (see removeAppWindow).
            MultitaskWindowManager.removeAppWindow(dataUUID: dataUUID)
            show = false
        })
    }

    func makeUIViewController(context: Context) -> UIViewController {
        AppSceneViewController(bundleId: bundleId, dataUUID: dataUUID, delegate: context.coordinator)
    }

    func updateUIViewController(_ vc: UIViewController, context _: Context) {
        if let vc = vc as? AppSceneViewController {
            if !show {
                vc.terminate()
            }
        }
    }
}

@available(iOS 16.1, *)
struct MultitaskAppWindow: View {
    @State var show = true
    @State var pid = 0
    @State var appInfo: MultitaskAppInfo? = nil
    @State var errorMessage: String? = nil
    @State private var hasScheduledAutoClose = false
    @State private var didRequestManualClose = false
    @State private var hostScene: UIWindowScene? = nil
    @Environment(\.openWindow) var openWindow
    // Stored `LCMultitaskMode` int directly (0 = virtual, 1 =
    // native); base's `MultitaskMode` enum is not vendored.
    @AppStorage("LCMultitaskMode", store: LiveStoreSharedDefaults.shared) var multitaskMode = 0
    @AppStorage("LCSkipTerminatedScreen", store: LiveStoreSharedDefaults.shared) var skipTerminatedScreen = false
    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)

    init(id: String) {
        guard let appInfo = MultitaskWindowManager.appDict[id] else {
            return
        }
        _appInfo = State(initialValue: appInfo)
    }

    var body: some View {
        content
            .background(MultitaskSceneProbe { scene in
                if hostScene !== scene {
                    hostScene = scene
                }
            })
            .onAppear {
                // Every app window also refreshes the captured
                // action, so further windows can open even if the
                // main window has since closed.
                MultitaskWindowManager.registerOpenWindowAction(openWindow)
            }
    }

    @ViewBuilder
    private var content: some View {
        let isVirtualWindowMode = multitaskMode == 0
        if show, let appInfo {
            GeometryReader { geometry in
                AppSceneViewSwiftUI(show: $show, bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, initSize: geometry.size,
                                    onAppInitialize: { pid, error in
                    Task { @MainActor in
                        if error == nil {
                            self.pid = Int(pid)
                        } else {
                            if let error {
                                UnifiedLogger.shared.error(
                                    error,
                                    context: "多任务客人启动失败",
                                    category: .runtime
                                )
                            }
                            self.errorMessage = error?.localizedDescription
                        }
                        MultitaskWindowManager.consumePidCallback(dataUUID: appInfo.dataUUID)?(NSNumber(value: pid), error)
                    }
                })
                .background(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.all, edges: .all)
            .navigationTitle(Text("\(appInfo.displayName) - \(String(pid))"))
            .onReceive(pub) { out in
                if let scene1 = hostScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                    show = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.MultitaskCloseWindowRequested)) { out in
                // Red-X close request from the app list: end this window's app.
                if let dataUUID = out.userInfo?["dataUUID"] as? String, dataUUID == appInfo.dataUUID {
                    didRequestManualClose = true
                    MultitaskWindowManager.removeAppWindow(dataUUID: dataUUID)
                    show = false
                    requestSceneDestruction(isManual: true)
                }
            }

        } else if skipTerminatedScreen && isVirtualWindowMode, appInfo != nil {
            Color.clear
                .ignoresSafeArea(.all, edges: .all)
                .onAppear {
                    guard !didRequestManualClose else { return }
                    if let appInfo {
                        MultitaskRelaunchManager.scheduleRelaunchIfNeeded(bundleId: appInfo.bundleId, dataUUID: appInfo.dataUUID, isManualTermination: false)
                    }
                    if !hasScheduledAutoClose {
                        hasScheduledAutoClose = true
                        Task { @MainActor in
                            requestSceneDestruction(isManual: false)
                        }
                    }
                }
        } else {
            VStack {
                Text(LS("lc.multitaskAppWindow.appTerminated"))
                    .font(.largeTitle)
                if let errorMessage {
                    // Readable summary on screen; errorMessage
                    // itself stays raw for the copy button.
                    Text(LCSharedUtils.readableGuestLaunchErrorMessage(errorMessage))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button(LS("lc.common.copy")) {
                        UIPasteboard.general.string = errorMessage
                        requestSceneDestruction(isManual: true)
                    }
                    .buttonStyle(.bordered)
                }
                Button(LS("common.close")) {
                    requestSceneDestruction(isManual: true)
                }
                .buttonStyle(.bordered)
            }.onAppear {
                // appInfo == nil indicates this is the first scene opened in this launch. We don't want this so we open lc's main scene and close this view
                // however lc's main view may already be starting in another scene so we wait a bit before opening the main view
                // also we have to keep the view open for a little bit otherwise lc will be killed by iOS
                if appInfo == nil {
                    if MultitaskWindowManager.mainWindowOpened {
                        requestSceneDestruction()
                    } else {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            if !MultitaskWindowManager.mainWindowOpened {
                                openWindow(id: "Main")
                            }
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            requestSceneDestruction()
                        }
                    }
                }
            }
        }
    }

    private func requestSceneDestruction(isManual: Bool = false, retryCount: Int = 0) {
        if isManual {
            didRequestManualClose = true
        }
        guard let session = hostScene?.session else {
            // The scene probe reports on move-to-window, which can
            // land after the first onAppear; retry briefly instead
            // of leaving a dead window on screen.
            guard retryCount < 10 else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                requestSceneDestruction(isManual: isManual, retryCount: retryCount + 1)
            }
            return
        }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            print(error)
        }
    }
}

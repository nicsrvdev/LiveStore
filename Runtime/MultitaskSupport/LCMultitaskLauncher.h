// LCMultitaskLauncher.h — LiveStore Phase 3 Wave L (L2 + L3 block (e))
//
// Multitask launch helper: the LiveProcess extension lookup (L2) and
// the launch decision function (L3 block (e)).
//
// Base (`LiveContainerSwiftUI/Utilities/LCUtils.m`) put both next to
// the certificate helpers that D-10 forbids vendoring
// (`certificateData` / `setCertificatePassword:` read the plaintext
// password from UserDefaults), so that file is NOT vendored — this
// small class carries the two methods the multitask engine needs.
//
// Decision (base `launchMultitaskGuestApp`): read `selected` /
// `selectedContainer` from standard defaults and clear them; on the
// main queue, native mode (LCMultitaskMode == 1) with multi-scene
// support would open the native SwiftUI appView window — that host
// needs the Phase 7 SwiftUI app structure and is NOT vendored yet, so
// until Phase 7 the native branch falls back to the virtual window
// with a log (known L3 limitation, recorded in docs/PHASE3_PLAN.md,
// not a silent mock). Otherwise the virtual window host
// (`DecoratedAppSceneViewController`) opens with the pid callback.
//
@import Foundation;

API_AVAILABLE(ios(16.0))
@interface LCMultitaskLauncher : NSObject

/// Bundle ID of this app's own LiveProcess extension, or nil when the
/// appex is not embedded (e.g. a broken install). Never guesses another
/// app's extension: base's LC1 fallback
/// (`com.kdt.livecontainer.<team>.LiveProcess`) has no meaning in the
/// unified app, so it is dropped.
+ (NSString * _Nullable)liveProcessBundleIdentifier;

/// Launch the guest recorded in the `selected` / `selectedContainer`
/// handoff keys on the multitask stage (base
/// `LCUtils.launchMultitaskGuestApp`). The completion handler receives
/// the guest pid once the LiveProcess scene is up, or an error.
/// `displayName` is the window title (and the error domain when the
/// extension is missing, as in base).
+ (void)launchMultitaskGuestApp:(NSString * _Nonnull)displayName
              completionHandler:(void (^ _Nonnull)(NSNumber * _Nullable pid, NSError * _Nullable error))completionHandler;

@end

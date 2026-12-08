//
//  LCMultitaskLauncher.h
//  LiveStore
//
//  LiveStore Phase 3 Wave L (L2): multitask launch helper.
//
//  Only the extension lookup lives here for now. Base
//  (`LiveContainerSwiftUI/Utilities/LCUtils.m`) put
//  `liveProcessBundleIdentifier` next to `launchMultitaskGuestApp`, but
//  that file also holds the certificate helpers that D-10 forbids
//  vendoring (`certificateData` / `setCertificatePassword:` read the
//  plaintext password from UserDefaults), so it is NOT vendored — this
//  small class carries the one method the multitask engine needs.
//
//  The actual launch decision (native SwiftUI appView window vs virtual
//  `DecoratedAppSceneViewController`) is NOT here: the native window
//  needs the Phase 7 SwiftUI app structure and the virtual window needs
//  `MultitaskDockManager` (L3, with `MultitaskDockView.swift` +
//  `LCAppInfo`). Until then `MultitaskServiceImpl.openAppOnStage` keeps
//  throwing its loud Wave L error.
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

@end

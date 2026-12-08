// LCMultitaskLauncher.m — LiveStore Phase 3 Wave L (L2 + L3 block (e))
//
// Adapted from base `LiveContainerSwiftUI/Utilities/LCUtils.m`
// (`liveProcessBundleIdentifier` + `launchMultitaskGuestApp` only —
// see the header for why the rest of that file is not vendored).
//
#import "LCMultitaskLauncher.h"
#import "FoundationPrivate.h"  // Base declares NSExtension itself here (incl. +extensionWithIdentifier:error:); the SDK has no importable Foundation/NSExtension.h.
#import "DecoratedAppSceneViewController.h"
#import "LiveStore-Swift.h"  // MultitaskWindowManager (native window host, Phase 7 Wave 5a)
#import "utils.h"  // NSUserDefaults.lcSharedDefaults (App Group suite)
@import UIKit;

@implementation LCMultitaskLauncher

+ (NSString *)liveProcessBundleIdentifier {
    // first check if we have LiveProcess extension in our own bundle
    NSBundle *liveProcessBundle = [NSBundle bundleWithPath:[NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"LiveProcess.appex"]];
    if (liveProcessBundle) {
        return liveProcessBundle.bundleIdentifier;
    }

    // No LC1 fallback (base guessed
    // `com.kdt.livecontainer.<team>.LiveProcess`): the unified app has
    // no sibling LiveContainer whose extension could serve it. Only
    // this app's own appex is valid; check the extension registry for
    // it before giving up.
    NSString *bundleID = @"com.livestore.app.LiveProcess";
    if ([NSExtension extensionWithIdentifier:bundleID error:nil]) {
        return bundleID;
    }

    return nil;
}

+ (void)launchMultitaskGuestApp:(NSString *)displayName
              completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler {
    if (!self.liveProcessBundleIdentifier) {
        NSError *error = [NSError errorWithDomain:displayName code:2 userInfo:@{NSLocalizedDescriptionKey: @"LiveProcess extension not found. Please reinstall LiveStore and select Keep Extensions"}];
        if (completionHandler) completionHandler(nil, error);
        return;
    }

    NSUserDefaults *lcUserDefaults = NSUserDefaults.standardUserDefaults;
    NSString *bundleId = [lcUserDefaults stringForKey:@"selected"];
    NSString *dataUUID = [lcUserDefaults stringForKey:@"selectedContainer"];

    [lcUserDefaults removeObjectForKey:@"selected"];
    [lcUserDefaults removeObjectForKey:@"selectedContainer"];

    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 16.1, *)) {
            // Native window host (base `MultitaskWindowManager`,
            // SwiftUI appView window; Phase 7 Wave 5a). The mode
            // decision is the manager's pure helper, shared with
            // the service layer. A missing handoff (no bundleId /
            // dataUUID) cannot key a native window, so it falls
            // through to the virtual host exactly as base did.
            if (bundleId && dataUUID &&
                [MultitaskWindowManager shouldUseNativeWindowWithSupportsMultipleScenes:UIApplication.sharedApplication.supportsMultipleScenes
                                                                            modeRawValue:[NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode"]]) {
                [MultitaskWindowManager openAppWindowWithDisplayName:displayName
                                                            dataUUID:dataUUID
                                                            bundleId:bundleId
                                                         pidCallback:completionHandler];
                return;
            }
        }

        UIViewController *rootVC = ((UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject).keyWindow.rootViewController;
        DecoratedAppSceneViewController *launcherView = [[DecoratedAppSceneViewController alloc] initWindowName:displayName bundleId:bundleId dataUUID:dataUUID rootVC:rootVC];
        // Wire PID callback
        launcherView.pidAvailableHandler = completionHandler;
        launcherView.view.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
        // Maximized windows must not be centered on screen (base fix:
        // the window bar would slide down from the top); small windows
        // are already centered in setup, so this is a no-op for them.
        if (!launcherView.isMaximized) {
            launcherView.view.center = rootVC.view.center;
        }
    });
}

@end

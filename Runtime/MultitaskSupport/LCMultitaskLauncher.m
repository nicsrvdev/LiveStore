//
//  LCMultitaskLauncher.m
//  LiveStore
//
//  LiveStore Phase 3 Wave L (L2): multitask launch helper.
//  Adapted from base `LiveContainerSwiftUI/Utilities/LCUtils.m`
//  (`liveProcessBundleIdentifier` only — see the header for why the rest
//  of that file is not vendored).
//
#import "LCMultitaskLauncher.h"
#import "FoundationPrivate.h"  // Base declares NSExtension itself here (incl. +extensionWithIdentifier:error:); the SDK has no importable Foundation/NSExtension.h.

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

@end

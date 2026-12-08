// LCGuestSigningAdapter.m — LiveStore Phase 3 Wave L (L3)
//
// See `LCGuestSigningAdapter.h`. Forwards to the Swift
// `GuestSigningBridge` (generated header `LiveStore-Swift.h`).

#import "LCGuestSigningAdapter.h"
#import "LiveStore-Swift.h"

@implementation LCGuestSigningAdapter

+ (void)hasActiveCertificateWithCompletion:(void (^)(BOOL hasCertificate))completion {
    GuestSigningBridge *bridge = GuestSigningBridge.shared;
    if (!bridge) {
        completion(NO);
        return;
    }
    [bridge hasActiveCertificateWithCompletion:completion];
}

+ (NSProgress *)signAppBundleAtURL:(NSURL *)appURL
                 completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler {
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:1];
    GuestSigningBridge *bridge = GuestSigningBridge.shared;
    if (!bridge) {
        NSError *error = [NSError errorWithDomain:@"LiveStoreSigning" code:1 userInfo:@{
            NSLocalizedDescriptionKey: NSLocalizedString(@"runtime.error.signingServiceNotWired", nil)
        }];
        completionHandler(NO, error);
        return progress;
    }
    [bridge signAppBundleAt:appURL completion:^(BOOL success, NSError * _Nullable error) {
        progress.completedUnitCount = 1;
        completionHandler(success, error);
    }];
    return progress;
}

@end

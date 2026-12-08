// LCGuestSigningAdapter.h — LiveStore Phase 3 Wave L (L3)
//
// ObjC shim from the vendored guest model (`LCAppInfo`) to the Swift
// signing bridge (`GuestSigningBridge`, which forwards to the Phase 2
// SPI). This replaces base `LCUtils.signAppBundleWithURL:` /
// `LCUtils.certificateData` — both forbidden in the unified app
// (D-10: no plaintext certificate data, signing only through the SPI).
// Every call fails closed when the bridge is not wired yet (before
// `DependencyContainer` sets it): no silent unsigned launch.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCGuestSigningAdapter : NSObject

/// Whether an active certificate exists (presence only, no bytes).
/// Async: the answer comes from the Keychain-backed certificate
/// service. Calls back on an arbitrary queue.
+ (void)hasActiveCertificateWithCompletion:(void (^)(BOOL hasCertificate))completion;

/// Sign a guest `.app` bundle in place with the active certificate.
/// Calls back on an arbitrary queue. `progress` is a one-unit
/// NSProgress completed when signing finishes, so callers that
/// display progress (base `patchExecAndSignIfNeed`'s progressHandler)
/// keep their call shape.
+ (NSProgress *)signAppBundleAtURL:(NSURL *)appURL
                 completionHandler:(void (^)(BOOL success, NSError * _Nullable error))completionHandler;

@end

NS_ASSUME_NONNULL_END

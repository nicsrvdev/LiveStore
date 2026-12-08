// LCIconServices.h — LiveStore Phase 3 Wave L (L3)
//
// Guest icon style + generation, split out of base `LCUtils.h`
// (`LiveContainerSwiftUI/Utilities/LCUtils.h:56-67`). `LCUtils.h` itself
// is NOT vendored: it also declares the plaintext-certificate signing
// entry points (`certificateData`, `signAppBundleWithURL:`,
// `signFilesWithURLs:`), which the unified app must not have (D-10 —
// certificates live only in the Keychain, signing goes through the
// Phase 2 SPI). The icon declarations live here; the implementation is
// the vendored `IconServices.m` in this directory.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, GeneratedIconStyle){
    Original = -1,
    Light = 0,
    Dark = 1
};

@interface UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder;
@end

BOOL saveCGImage(CGImageRef image, NSURL *url);
CGImageRef loadCGImageFromURL(NSURL *url);

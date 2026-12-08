// LCTXMScript.h — LiveStore Phase 3 Wave L (L3)
//
// The two TXM helpers, lifted verbatim from base `LCUtils.m:150-163`
// (`LiveContainerSwiftUI/Utilities/LCUtils.m`). `LCUtils.h/.m` itself
// is NOT vendored (see `LCIconServices.h`): only these two functions
// are needed — `LCAppInfo.jitLaunchScriptJs` returns the universal JIT
// script for 32-bit guests when the device needs a TXM script
// (iOS 19+, TXM key in `IODeviceTree:/chosen/memory-map`).

#import <Foundation/Foundation.h>

/// YES when the device requires the universal JIT script (iOS 19+
// with a TXM key in the memory map); NO otherwise (incl. < iOS 19).
BOOL LCTXMScriptRequired(void);

/// Base64 of the main bundle's `universal.js` resource (nil when the
// resource is absent). Cached after the first read, as in base.
NSString * _Nullable LCBase64EncodedUniversalJITScript(void);

// LCTXMScript.m — LiveStore Phase 3 Wave L (L3)
//
// Lifted verbatim from base `LCUtils.m:150-163`
// (`LiveContainerSwiftUI/Utilities/LCUtils.m`): `isTXMScriptRequired`
// and `base64EncodedUniversalJITScript` as free functions.
// `LCUtils.h/.m` itself is NOT vendored (see `LCIconServices.h`).

#import "LCTXMScript.h"
// `@import` (not `#import <IOKit/IOKitLib.h>`): modules auto-link the
// IOKit framework. The app target links no IOKit.framework and no
// Swift file imports IOKit, so the plain header import left
// `IORegistryEntryFromPath` / `IORegistryEntryCreateCFProperty` /
// `IOObjectRelease` undefined at link (CI run 48017759408).
// (Base links IOKit.framework in its project instead; same effect.)
@import IOKit;

BOOL LCTXMScriptRequired(void) {
    if (@available(iOS 19.0, *)) {
        // https://github.com/opa334/Dopamine/commit/e8438b4a64ead3997d2c70a575431cb1b4070fb9
        io_registry_entry_t memory_map = IORegistryEntryFromPath(0, "IODeviceTree:/chosen/memory-map");
        if (memory_map == IO_OBJECT_NULL)
            return NO;
        NSArray *keys = (__bridge NSArray *)IORegistryEntryCreateCFProperty(memory_map, CFSTR(kIORegistryEntryPropertyKeysKey), 0, 0);
        IOObjectRelease(memory_map);
        return keys && [keys containsObject:@"TXM"];
    }
    return NO;
}

NSString * _Nullable LCBase64EncodedUniversalJITScript(void) {
    static dispatch_once_t onceToken;
    static NSString *script;
    dispatch_once(&onceToken, ^{
        NSData *data = [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"universal" ofType:@"js"]];
        script = [data base64EncodedStringWithOptions:0];
    });
    return script;
}

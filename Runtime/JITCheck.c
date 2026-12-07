// JITCheck.c — 逐字对应 base `LCBootstrap.m` 的 `checkJITEnabled`。
#include "JITCheck.h"

#include <TargetConditionals.h>
#include <sys/codesign.h>
#include <unistd.h>

#if TARGET_OS_SIMULATOR || TARGET_OS_MACCATALYST
bool LiveStoreJITEnabled(void) {
    return true;
}
#else
bool LiveStoreJITEnabled(void) {
    // 已越狱：systemhook 存在即认为有 JIT。
    if (access("/usr/lib/systemhook.dylib", R_OK) == 0) {
        return true;
    }
    // 检查代码签名标志：调试器附加时 CS_DEBUGGED 置位。
    int flags = 0;
    if (csops(getpid(), 0, &flags, sizeof(flags)) != 0) {
        return false;
    }
    return (flags & CS_DEBUGGED) != 0;
}
#endif

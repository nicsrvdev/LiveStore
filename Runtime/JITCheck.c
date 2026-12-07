// JITCheck.c — 逐字对应 base `LCBootstrap.m` 的 `checkJITEnabled`。
// 注意：iOS SDK 没有 <sys/codesign.h>；`csops` 与 `CS_DEBUGGED`
// 按 base `utils.h` 的做法直接声明（不 include 系统头）。
#include "JITCheck.h"

#include <TargetConditionals.h>
#include <sys/types.h>
#include <unistd.h>

int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
#define CS_DEBUGGED 0x10000000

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

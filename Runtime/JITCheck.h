// JITCheck.h — JIT 状态检查（C 实现，逐字对应 base `LCBootstrap.checkJITEnabled`）。
//
// 为什么用 C：检查核心是 `csops(2)` + `CS_DEBUGGED`，Swift 侧没有公开的
// csops 声明；用一个小 C 函数保持与 base 完全一致的判定逻辑。
// 模拟器 / Mac Catalyst 下永远返回 true（与 base 相同）。
// 注意：`LCIgnoreJITOnLaunch` 不在这里处理——它读标准 suite 的 UserDefaults，
// 由 Swift 侧 `JITServiceImpl` 先判断。
#ifndef LIVESTORE_JITCHECK_H
#define LIVESTORE_JITCHECK_H

#include <stdbool.h>

/// 当前进程是否已获得 JIT（调试器已附加，或设备已越狱）。
bool LiveStoreJITEnabled(void);

#endif

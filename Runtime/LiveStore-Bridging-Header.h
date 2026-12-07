// LiveStore-Bridging-Header.h — App target 的 Swift ↔ C/ObjC 桥接头。
//
// Wave 4 只桥接 `JITCheck.h`（JIT 状态检查）。Wave L（运行时核心 vendor）
// 需要桥接 `LCBootstrap` 等 ObjC 文件时，在此追加 import。
#import "JITCheck.h"

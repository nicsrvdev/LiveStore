// LiveStore-Bridging-Header.h — App target 的 Swift ↔ C/ObjC 桥接头。
//
// Wave 4 只桥接 `JITCheck.h`（JIT 状态检查）。Wave L（运行时核心 vendor）
// 桥接启动核心：`LCBootstrap.h`（访客启动入口）与 `LCSharedUtils.h`
//（容器锁、经典重启动、证书密码 presence 检查）。
#import "JITCheck.h"
#import "LCBootstrap.h"
#import "LCSharedUtils.h"

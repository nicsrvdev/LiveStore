// LiveStore-Bridging-Header.h — App target 的 Swift ↔ C/ObjC 桥接头。
//
// Wave 4 只桥接 `JITCheck.h`（JIT 状态检查）。Wave L（运行时核心 vendor）
// 桥接启动核心：`LCBootstrap.h`（访客启动入口）与 `LCSharedUtils.h`
//（容器锁、经典重启动、证书密码 presence 检查）。Wave L L2 桥接多任务
// 引擎：`LCMultitaskLauncher.h`（LiveProcess 扩展查找）与
// `AppSceneViewController.h`（扩展请求 + 场景宿主，窗口宿主随 L3 /
// Phase 7 落地）。Wave L L3 桥接客人模型与 Mach-O 工具：`LCAppInfo.h`
//（客人模型、图标、patch + 签名）与 `LCMachOUtils.h`
//（`checkCodeSignature` / `LCPatchAppBundleFixupARM64eSlice`，供 Swift
// 侧 `signTweaks` 用）。Wave L L3 桥接多任务坞：`PiPManager.h`（画中画
// 状态）、`VirtualWindowsHostView.h`（虚拟窗口宿主视图）、
// `LCStatusBarManager.h`（状态栏覆盖）与 `UIView+ViewDelegate.h`
//（私有 `-_viewDelegate`，坞用它找视图所属的控制器）；块 (e) 再桥接
// `DecoratedAppSceneViewController.h`（虚拟窗口宿主，坞按类型找窗口）。
#import "JITCheck.h"
#import "LCBootstrap.h"
#import "LCSharedUtils.h"
#import "LCMultitaskLauncher.h"
#import "AppSceneViewController.h"
#import "LCAppInfo.h"
#import "LCMachOUtils.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "LCStatusBarManager.h"
#import "UIView+ViewDelegate.h"
#import "DecoratedAppSceneViewController.h"

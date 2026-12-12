import SwiftUI

/// 应用入口：SwiftUI App 生命周期 + `AppDelegate` 适配器。
///
/// 只做组装与生命周期转发，不放业务逻辑。业务组装的唯一入口是
/// `DependencyContainer.makeDefault()`。
///
/// 注意：`DependencyContainer` 是 `@MainActor` 隔离的；本 struct 的属性初
/// 始化器与 `init` 运行在 SwiftUI 的主 actor 上（`App` 协议在当前 SDK 中
/// 是 `@MainActor` 隔离的）。若首个真实编译在此处报隔离错误，在 `init`
/// 上显式加 `@MainActor` 注解即可。
///
/// 入口不在此处：`App/main.swift`（顶层代码）先跑访客启动检查
///（`LiveStoreRunGuestIfSelected`），再调用 `LiveStoreApp.main()`；
/// 因此本 struct 不带 `@main`（两者只能留一个）。
public struct LiveStoreApp: App {

    @StateObject private var container = DependencyContainer.makeDefault()
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    public init() {
        AppDelegate.bind(container: container)
        // 宿主保活只在启动时装一次：装静默音频循环 + 后台任务通道 +
        // 看门狗定时器（默认开，见 `Configuration.lcKeepAliveWatchdogEnabled`）。
        container.keepAlive.install()
    }

    public var body: some Scene {
        WindowGroup(id: "Main") {
            ContentRootView()
                .environmentObject(container)
                .environmentObject(container.appState)
                .environmentObject(container.router)
                // 原生窗口宿主（Wave 5a）：捕获真实 openWindow
                // action + 维护 mainWindowOpened；只挂 Main 根内容。
                .multitaskWindowActionRegistrar()
                // 外部打开（分享 IPA / livestore:// 深链）：SwiftUI
                // scene 生命周期下文档打开只经 onOpenURL 投递，
                // AppDelegate 的 application:open: 不触发——此前
                // 分享 IPA 跳进来后无人接文件（真机 2026-12-12）。
                .onOpenURL { url in
                    Task { @MainActor in
                        _ = await container.router.handleURL(url)
                    }
                }
                .task {
                    // 启动数据初始化（D-16，P1-3 + P1-4）：显性启动序列——先跑
                    // 数据库版本步骤（记录版本账本），再建运行时目录；失败只记
                    // 日志不阻塞启动，下次启动重试。必须在启动入口分支之前跑。
                    await container.startupInitializer.run()
                    // 启动完成发布一次小组件快照（批次 2）：扩展
                    // 读 App Group 共享容器，失败只记日志不阻断。
                    container.publishWidgetData()
                    // 启动入口分支：上一次退出前记录的 `selected` Guest
                    // （经典单任务重启动路径）。无记录时静默跳过；失败时
                    // 错误可见地记进 `AppState.lastLaunchError`。
                    await container.runtimeManagerStore.handleLaunchEntry()
                }
        }
        // 原生多任务窗口组（Wave 5a）：每个原生窗一个 scene，
        // id 为应用 dataUUID（Info.plist 已声明支持多 scene）。
        WindowGroup(id: "appView", for: String.self) { $id in
            if let id {
                MultitaskAppWindow(id: id)
            }
        }
    }
}

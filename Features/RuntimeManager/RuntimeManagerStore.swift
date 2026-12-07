// RuntimeManagerStore.swift — LiveStore Phase 1 接口层
//
// 运行时管理（RuntimeManager）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §5 Runtime · Guest 启动：dlopen 可执行文件并跳入 main（经典单任务）
// - FEATURE_INVENTORY §5 Runtime · dyld 绕过验证（linkedit 检查绕过）
// - FEATURE_INVENTORY §5 Runtime · LiveProcess 宿主：插件进程启动 / 退出 / 状态（多任务后端）
// - FEATURE_INVENTORY §5 Runtime · 多任务模式（虚拟窗口 / 原生窗口、启动即多任务、最大化、单应用舞台）
// - FEATURE_INVENTORY §5 Runtime · [FORK] 三阶段风扇快速切换（A 按距离渐显+轻震动、B 上下选择松手打开、C 越过弧边重震动回 LC）
// - FEATURE_INVENTORY §5 Runtime · 多任务 Dock（边缘药丸 ↔ 完整 Dock 变形）
// - FEATURE_INVENTORY §5 Runtime · 浮动窗口 / PiP（画中画、窗口大小手柄、状态栏管理）
// - FEATURE_INVENTORY §5 Runtime · JIT 启用方式选择（SideJITServer / StikDebug / StosDebug / 内置 / JITStreamer-EB）
// - FEATURE_INVENTORY §5 Runtime · JIT-less 启动（无 JIT 时以脚本/PID 方式启动）
// - FEATURE_INVENTORY §5 Runtime · JIT-less 诊断页（Bundle ID / Team ID / App Group 可达性）
// - FEATURE_INVENTORY §5 Runtime · TweakLoader：启动时加载 Tweaks 文件夹内 dylib
// - FEATURE_INVENTORY §5 Runtime · 注入 Tweaks 到 LC 自身（开发者模式）
// - FEATURE_INVENTORY §5 Runtime · Guest hooks：NSBundle / NSFileManager / NSURLSession / NSUserDefaults / SecItem / IDFV / CydiaSubstrate 兼容
// - FEATURE_INVENTORY §5 Runtime · [FORK] 保活（静默音频 + 后台任务 + 看门狗，防宿主被杀）
// - FEATURE_INVENTORY §5 Runtime · 32 位模拟器选择
// - FEATURE_INVENTORY §5 Runtime · 实验性功能 / 开发者选项
// - FEATURE_INVENTORY §5 Runtime · 下载（URL 下载、断点续传、暂停/恢复、后台会话）
// - FEATURE_INVENTORY §5 Runtime · [FORK] 下载圆圈（固定 44pt 可拖动圆形进度，可吸附边缘、展开为胶囊，位置持久化）
// - FEATURE_INVENTORY §5 Runtime · 下载记录管理 / 安装 URL 历史
// - FEATURE_INVENTORY §5 Runtime · 源内安装状态跟踪（源安装进度 phases）
// - FEATURE_INVENTORY §5 Runtime · 网页打开（内置 WebView）
// - FEATURE_INVENTORY §5 Runtime · 帮助页 / 多任务引导
// - FEATURE_INVENTORY §5 Runtime · IPA 安装 pipeline（预检 → 下载 → 取描述文件 → 重签 → 发送 → 安装 → 验证）
// - FEATURE_INVENTORY §5 Runtime · IPA 解析 / 打包 / 导出已签名 IPA
// - FEATURE_INVENTORY §5 Runtime · 扩展处理（准备扩展 Bundle ID、移除扩展、自定义扩展）
// - FEATURE_INVENTORY §5 Runtime · Info.plist / Entitlements 自定义（安装时改写）
// - FEATURE_INVENTORY §5 Runtime · 应用图标更换（安装时替换图标）
// - FEATURE_INVENTORY §5 Runtime · 应用缓存 / 签名证书 / 重签元数据缓存
// - FEATURE_INVENTORY §5 Runtime · TweakLoader guest 内后台任务 / 通知 / 文件选择器
// - FEATURE_INVENTORY §5 Runtime · 证书导出到 Documents（LC 侧读取 certData / certPassword 写出 cert.p12 与 pass.txt）

import Combine
import Foundation

/// 运行时管理状态快照（只读）。
public struct RuntimeManagerSnapshot: Sendable, Equatable {
    /// Guest 应用及其运行状态。
    public var guestApps: [GuestApp]
    /// 当前多任务窗口模式。
    public var windowMode: MultitaskWindowMode
    /// 是否处于多任务状态。
    public var isMultitasking: Bool

    /// 创建一个运行时管理状态快照。
    public init(
        guestApps: [GuestApp] = [],
        windowMode: MultitaskWindowMode = .virtual,
        isMultitasking: Bool = false
    ) {
        self.guestApps = guestApps
        self.windowMode = windowMode
        self.isMultitasking = isMultitasking
    }
}

/// 运行时管理 Store 协议。
@MainActor
public protocol RuntimeManagerStore: AnyObject, ObservableObject {
    /// 当前运行时管理状态快照（只读）。
    var snapshot: RuntimeManagerSnapshot { get }

    /// 启动一个 Guest 应用。
    ///
    /// - Parameter bundleID: 待启动应用的 Bundle ID。
    /// - Throws: 启动失败时抛出 Core 的 `AppError`。
    func launchGuest(bundleID: String) async throws

    /// 退出一个正在运行的 Guest 应用。
    ///
    /// - Parameter bundleID: 待退出应用的 Bundle ID。
    /// - Throws: 退出失败时抛出 Core 的 `AppError`。
    func terminateGuest(bundleID: String) async throws

    /// 切换多任务窗口模式。
    ///
    /// - Parameter mode: 目标窗口模式。
    /// - Throws: 切换失败时抛出 Core 的 `AppError`。
    func setWindowMode(_ mode: MultitaskWindowMode) async throws

    /// 为一个应用启用 JIT。
    ///
    /// - Parameters:
    ///   - bundleID: 应用的 Bundle ID。
    ///   - tool: 使用的 JIT 工具形态。
    /// - Throws: 启用失败时抛出 Core 的 `AppError`。
    func enableJIT(bundleID: String, tool: JITTool) async throws

    /// 处理启动时记录的 Guest 启动入口（`selected` 交接键）。
    ///
    /// 无记录时什么也不做。记录指向的 Guest 不存在或启动失败时，把可见
    /// 错误写进 `AppState.lastLaunchError` 并清除该条 stale 记录，避免
    /// 下次启动再次尝试同一条记录而陷入启动循环。启动成功时保留记录
    /// （base 行为：跨重启动的 Guest 由该记录驱动）。
    func handleLaunchEntry() async
}

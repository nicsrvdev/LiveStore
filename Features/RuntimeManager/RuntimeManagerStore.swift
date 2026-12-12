// RuntimeManagerStore.swift
//
// 运行时管理（RuntimeManager）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
//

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

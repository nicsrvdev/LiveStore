// MultitaskService.swift — LiveStore Phase 1 接口层
//
// 多任务服务接口。对应 FEATURE_INVENTORY §5 Runtime · 多任务模式 /
// 多任务 Dock / 浮动窗口 / PiP / 三阶段风扇快速切换，
// 以及 §7 Settings · LC 多任务设置。
// 注意区分：这里的 virtual / native 是 LCMultitaskMode 的窗口模式
// （虚拟窗口 vs 原生窗口），与网络层无关——网络没有 Native 模式，
// 网络只走回环（见 Network/NetworkProvider.swift 的决策）。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 多任务窗口模式。
///
/// 对应原 `LCMultitaskMode`：只描述窗口的呈现方式，与网络传输模式无关。
public enum MultitaskWindowMode: String, Sendable, Equatable, CaseIterable {
    /// 虚拟窗口模式。
    case virtual
    /// 原生窗口模式。
    case native
}

/// 多任务服务协议。
public protocol MultitaskService: AnyObject, Sendable {
    /// 当前多任务窗口模式。
    var windowMode: MultitaskWindowMode { get async }

    /// 切换多任务窗口模式。
    ///
    /// - Parameter mode: 目标窗口模式。
    /// - Throws: 切换失败时抛出 Core 的 `AppError`。
    func setWindowMode(_ mode: MultitaskWindowMode) async throws

    /// 是否处于多任务状态（有多个窗口 / 应用在运行）。
    ///
    /// - Returns: 处于多任务状态为 true。
    func isMultitasking() async -> Bool

    /// 该应用是否应在多任务舞台上启动（Phase 3 补：Phase 1 接口漏了这个
    /// 启动决策；对应 base `LCAppModel.shouldLaunchInMultitaskMode`——
    /// 应用级 `MultitaskSpecified` 覆盖全局 `LCLaunchInMultitaskMode` 开关）。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Returns: 应在舞台上启动为 true。
    func shouldLaunchInMultitaskMode(bundleID: String) async -> Bool

    /// 打开一个应用到多任务舞台。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 打开失败时抛出 Core 的 `AppError`。
    func openAppOnStage(bundleID: String) async throws

    /// 关闭舞台上的一个应用窗口。
    ///
    /// - Parameter bundleID: 应用的 Bundle ID。
    /// - Throws: 关闭失败时抛出 Core 的 `AppError`。
    func closeAppOnStage(bundleID: String) async throws
}

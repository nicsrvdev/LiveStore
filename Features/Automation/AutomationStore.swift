// AutomationStore.swift — LiveStore Phase 1 接口层
//
// 自动化（Automation）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §8 Automation · 快捷指令：刷新全部应用（Refresh All Apps，含进度上报、前台可继续）
// - FEATURE_INVENTORY §8 Automation · 快捷指令：安装 IPA
// - FEATURE_INVENTORY §8 Automation · 快捷指令：开始蜂窝续签（四步工作流 Begin）
// - FEATURE_INVENTORY §8 Automation · 快捷指令：继续蜂窝续签（Continue，取 Step 的接续标识）
// - FEATURE_INVENTORY §8 Automation · 快捷指令：结束蜂窝续签（Finish）
// - FEATURE_INVENTORY §8 Automation · 快捷指令：刷新全部应用（工作流版，供自动化调用）
// - FEATURE_INVENTORY §8 Automation · Widget 刷新 intent（小组件内刷新）
// - FEATURE_INVENTORY §8 Automation · Legacy Intent：RefreshAll（旧版 intentdefinition）+ ViewApp intent
// - FEATURE_INVENTORY §8 Automation · App Shortcuts 暴露（系统 Shortcuts 应用内可见的快捷方式）
// - FEATURE_INVENTORY §8 Automation · 后台音频保活服务（静默音频延长后台）
// - FEATURE_INVENTORY §8 Automation · 后台定位服务（定位延长后台）
// - FEATURE_INVENTORY §8 Automation · 扩展后台任务（beginBackgroundTask 延长刷新窗口）
// - FEATURE_INVENTORY §8 Automation · 到期警告通知调度
// - FEATURE_INVENTORY §8 Automation · 续签完成通知（蜂窝分支由程序在 pipeline 完成时发送）
// - FEATURE_INVENTORY §8 Automation · 通知前台展示策略（willPresent）

import Combine
import Foundation

/// 自动化状态快照（只读）。
public struct AutomationSnapshot: Sendable, Equatable {
    /// 是否有未完成的后台任务。
    public var hasPendingBackgroundTasks: Bool
    /// 未完成后台任务数。
    public var pendingBackgroundTaskCount: Int

    /// 创建一个自动化状态快照。
    public init(hasPendingBackgroundTasks: Bool = false, pendingBackgroundTaskCount: Int = 0) {
        self.hasPendingBackgroundTasks = hasPendingBackgroundTasks
        self.pendingBackgroundTaskCount = pendingBackgroundTaskCount
    }
}

/// 自动化 Store 协议。
@MainActor
public protocol AutomationStore: AnyObject, ObservableObject {
    /// 当前自动化状态快照（只读）。
    var snapshot: AutomationSnapshot { get }

    /// 执行一个快捷指令动作。
    ///
    /// - Parameters:
    ///   - action: 快捷指令动作。
    ///   - bundleID: 动作涉及的应用 Bundle ID（与动作无关时为 nil）。
    /// - Throws: 执行失败时抛出 Core 的 `AppError`。
    /// - Note: AppIntents 实体留到 Phase 5；本方法只定义 Store 侧入口。
    func performShortcutAction(_ action: ShortcutAction, bundleID: String?) async throws

    /// 恢复未完成的后台任务状态。
    ///
    /// - Throws: 恢复失败时抛出 Core 的 `AppError`。
    func restoreBackgroundTasks() async throws
}

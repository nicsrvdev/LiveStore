// RefreshAllAppsWidgetIntent.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 小组件倒计时按钮的续签 intent。本文件同时编进主 App 与
// Widget 扩展两个 target（协调者 pbxproj 串行事项：扩展 target
// 定义 `WIDGET_EXTENSION` 编译条件，主 App 经同步组例外集包含
// 本文件）：系统凭 `ForegroundContinuableIntent` 把执行路由到
// 主 App 进程，真正调用主 App 的 `WidgetRenewalEntry`（应用内管线）
// （Automation 层，扩展编译上下文里不存在，故条件编译隔离）。
// 扩展侧的 perform 永不真正执行续签，只占位返回。
//
// 失败不静默吞掉：主 App 侧记日志后仍返回 result（小组件按钮
// 无处呈现错误详情；续签结果以刷新历史与通知为准，与 base 一致）。

import AppIntents
import Foundation
import os

struct RefreshAllAppsWidgetIntent: AppIntent, ProgressReportingIntent {
    static var title: LocalizedStringResource = "intent.refreshAll.title"
    /// 不出现在快捷指令 / Spotlight（只供小组件按钮）。
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        do {
            try await WidgetRenewalEntry.refreshAllInApp()
        } catch {
            Logger(subsystem: "com.livestore.app", category: "Widget")
                .error("Widget refresh failed: \(error.localizedDescription)")
        }
        #endif
        return .result()
    }
}

// 让系统在主 App 而非扩展进程执行本 intent。ForegroundContinuableIntent
// 在 app extension 中标记 unavailable，故用 unavailable 扩展“ conform ”
//（与 base 同款做法）。
@available(iOS, unavailable)
extension RefreshAllAppsWidgetIntent: ForegroundContinuableIntent {}

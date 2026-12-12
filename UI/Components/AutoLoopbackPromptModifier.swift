import SwiftUI

// MARK: - AutoLoopbackPromptModifier（自动回环提示弹窗）
//
// 黄色状态入口操作的跳转确认、空名告知与开回环失败告知，
// 由 ContentRootView 单点挂载（各入口页不重复挂，避免根
// 与子页同绑一状态重复弹）：确认跳单指令开回环、回前台
// 执行原操作；取消不执行；开回环失败时原操作未执行。
// 绑定 setter 必须无操作：SwiftUI alert 点任一按钮都会先
// 把 isPresented 置 false，若 setter 里调 cancelPrompt，
// 会抢在确认 Task 之前清掉挂起操作，点「跳转开启」毫无
// 反应（srv 2026-12-13 真机）。取消只认取消按钮本身；
// alert 无下滑收起，不存在无按钮的收起路径。单指令名
// 为空 / 开回环跳转失败时明确告知且原操作未执行。

struct AutoLoopbackPromptModifier: ViewModifier {
    @ObservedObject var coordinator: AutoLoopbackCoordinator

    func body(content: Content) -> some View {
        content
            .appAlert(
                title: LS("autoLoopback.prompt.title"),
                isPresented: Binding(
                    get: { coordinator.pendingPrompt },
                    // 无操作：见文件头注释，setter 里取消会误杀确认。
                    set: { _ in }
                ),
                message: LS("autoLoopback.prompt.message"),
                actions: [
                    AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                        coordinator.cancelPrompt()
                    },
                    AppAlertAction(
                        title: LS("autoLoopback.prompt.confirm")
                    ) {
                        Task { await coordinator.confirmPrompt() }
                    },
                ]
            )
            .appAlert(
                title: LS("autoLoopback.name.empty.title"),
                isPresented: $coordinator.showNameEmptyAlert,
                message: LS("autoLoopback.name.empty.message")
            )
            .appAlert(
                title: LS("autoLoopback.leftover.title"),
                isPresented: Binding(
                    get: { coordinator.showLeftoverClosePrompt },
                    // 无操作：同确认窗，取消只认取消按钮，
                    // setter 里取消会误杀确认补关。
                    set: { _ in }
                ),
                message: LS("autoLoopback.leftover.message"),
                actions: [
                    AppAlertAction(title: LS("common.cancel"), role: .cancel) {
                        coordinator.cancelLeftoverClose()
                    },
                    AppAlertAction(
                        title: LS("autoLoopback.leftover.confirm")
                    ) {
                        Task { await coordinator.confirmLeftoverClose() }
                    },
                ]
            )
            .appAlert(
                title: LS("autoLoopback.open.failed.title"),
                isPresented: $coordinator.showOpenFailedAlert,
                message: LS("autoLoopback.open.failed.message")
            )
    }
}

extension View {
    /// 挂自动回环跳转确认 / 空名 / 补关 / 开回环失败弹窗（根视图单点）。
    func autoLoopbackPrompts(
        coordinator: AutoLoopbackCoordinator
    ) -> some View {
        modifier(AutoLoopbackPromptModifier(coordinator: coordinator))
    }
}

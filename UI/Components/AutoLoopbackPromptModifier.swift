import SwiftUI

// MARK: - AutoLoopbackPromptModifier（自动回环提示弹窗）
//
// 黄色药丸点刷新/安装时的跳转确认与空名告知，侧载页与
// 源页共用同一套弹窗（与 MyAppsView 原挂载同文案同行为）：
// 确认跳开回环快捷指令、回前台执行原操作；取消不执行。
// 绑定 setter 必须无操作：SwiftUI alert 点任一按钮都会先
// 把 isPresented 置 false，若 setter 里调 cancelPrompt，
// 会抢在确认 Task 之前清掉挂起操作，点「跳转开启」毫无
// 反应（srv 2026-12-13 真机）。取消只认取消按钮本身；
// alert 无下滑收起，不存在无按钮的收起路径。开回环名
// 为空时明确告知且原操作未
// 执行（收尾名为空只记日志、不弹此窗，见协调器）。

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
    }
}

extension View {
    /// 挂自动回环跳转确认 / 空名告知弹窗。
    func autoLoopbackPrompts(
        coordinator: AutoLoopbackCoordinator
    ) -> some View {
        modifier(AutoLoopbackPromptModifier(coordinator: coordinator))
    }
}

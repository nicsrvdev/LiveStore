import SwiftUI

// MARK: - AutoLoopbackPromptModifier（自动回环提示弹窗）
//
// 黄色药丸点刷新/安装时的跳转确认与空名告知，侧载页与
// 源页共用同一套弹窗（与 MyAppsView 原挂载同文案同行为）：
// 确认跳开回环快捷指令、回前台执行原操作；取消不执行。
// 弹窗被系统收起（绑定置 false）按取消回报；确认后
// pendingPrompt 已清，收起回写经 cancelPrompt 幂等守卫
// 不会误杀在途跳转。开回环名为空时明确告知且原操作未
// 执行（收尾名为空只记日志、不弹此窗，见协调器）。

struct AutoLoopbackPromptModifier: ViewModifier {
    @ObservedObject var coordinator: AutoLoopbackCoordinator

    func body(content: Content) -> some View {
        content
            .appAlert(
                title: LS("autoLoopback.prompt.title"),
                isPresented: Binding(
                    get: { coordinator.pendingPrompt },
                    set: { if !$0 { coordinator.cancelPrompt() } }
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

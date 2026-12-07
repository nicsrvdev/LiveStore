import SwiftUI

// MARK: - AppSheet / AppAlert（弹窗统一包装）
//
// 原型：COMPONENT_GUIDELINES §7.1。原型中不存在任何 modal / 底部 sheet /
// 确认框 / 警告框 / Toast（全文 grep 无 sheet/modal/dialog/confirm/alert）。
// 因此本包装只提供 iOS 规范的呈现方式，注释写明“非原型设计”；
// 不得声称弹窗样式“按原型”。
// 影响范围：删除证书、退出登录、清除通知、取消下载、添加源、导入失败等
// 一切需要确认或输入的流程，在原型里都没有呈现方式，Phase 1 用本包装
// 按 iOS 规范呈现（alert / confirmationDialog / sheet），
// 真实流程（文件选择、链接输入、登录）待 Phase 2+ 接线。
// 用法：调用方持有一个 @State Bool 或 Identifiable item，
// 用 .appAlert / .appSheet / .appConfirmationDialog 修饰目标 View。

struct AppAlertAction {
    let title: String
    let role: ButtonRole?
    let action: () -> Void

    init(title: String, role: ButtonRole? = nil, action: @escaping () -> Void = {}) {
        self.title = title
        self.role = role
        self.action = action
    }
}

extension View {
    /// 统一 alert 包装（非原型设计，iOS 规范呈现）。
    func appAlert(
        title: String,
        isPresented: Binding<Bool>,
        message: String? = nil,
        actions: [AppAlertAction] = [AppAlertAction(title: LS("common.done"))]
    ) -> some View {
        alert(title, isPresented: isPresented) {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, item in
                Button(item.title, role: item.role, action: item.action)
            }
        } message: {
            if let message {
                Text(message)
            }
        }
    }

    /// 统一 confirmationDialog 包装（非原型设计，iOS 规范呈现）。
    /// 危险操作（删除证书、退出登录）优先用本包装而非 alert。
    func appConfirmationDialog(
        title: String,
        isPresented: Binding<Bool>,
        message: String? = nil,
        actions: [AppAlertAction]
    ) -> some View {
        confirmationDialog(title, isPresented: isPresented) {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, item in
                Button(item.title, role: item.role, action: item.action)
            }
        } message: {
            if let message {
                Text(message)
            }
        }
    }

    /// 统一 sheet 包装（非原型设计，iOS 规范呈现）。
    /// 文件选择、链接输入、登录、添加源等流程待 Phase 2+ 用本包装承载。
    func appSheet<SheetContent: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> SheetContent
    ) -> some View {
        sheet(isPresented: isPresented, content: content)
    }
}

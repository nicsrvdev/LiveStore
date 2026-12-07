import SwiftUI

// MARK: - AppRootView（NavigationStack 根，初始 HomeView）
//
// 导航结构依据：NAVIGATION_MAP.md §1–§2（33 条跳转）。
// 用 NavigationStack + NavigationLink；返回按真实导航栈“从哪来回哪去”
//（各内页的返回按钮只做 dismiss，不写死返回目标——原型写死返回目标
// 是原型简化，不是规范，见 NAVIGATION_MAP §5）。
// 本文件只负责导航壳；不引用 App/ 或 Features/ 的类型；
// 各 View 自带本地 ViewModel（定义在 UI/Views 内，仅含占位状态），
// 真实业务接线留到 Phase 2+（Pending）。
// 本文件无业务数据区，故无 AppEmptyState 占位；各屏的 Pending 标注见各 View。

struct AppRootView: View {
    var body: some View {
        NavigationStack {
            HomeView()
        }
    }
}

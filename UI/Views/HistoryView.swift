import SwiftUI

// MARK: - HistoryView（刷新记录）
//
// 原型：SCREEN_INVENTORY Screen 9（history）。
// 结构：圆形返回按钮 + 居中标题「记录」+ 右侧「清除全部」按钮；
// 逐条记录列表（成功/失败行）。
// 导航（NAVIGATION_MAP #7/#26/#33）：我的应用刷新头、
// 高级 → 查看刷新记录均可进入；返回按真实导航栈回哪去。
//
// Phase 7 Wave 2 接线：真实刷新历史（经 ViewModel 注入，
// 两入口同源）。记录字段为单应用尝试（bundleID / 时间 / 成败 /
// 错误 / 方式 / 到期时间，srv 2026-12-10 19:42 补齐到期
// 时间；通知只报成败计数，详情在此页）。
//
// srv 2026-12-10：左划删除单条记录（删记录本身，不影响
// 应用），右侧按钮清除全部记录且需二次确认。行粒度因此为
// 单条记录（不再按「方式 + 分钟」批次合并行）：左划删的
// 正是该行那一条，不会连带删掉同批其它应用的记录。
// 无记录时真实空态，清除按钮随之隐藏。删除/清除失败如实
// 弹窗并记日志，列表恢复真实状态（Store 乐观移除后回滚）。
//
// srv 2026-12-11：左边缘右划返回（与设置页同一边缘
// 手势）。本页自挂 pop 探针出现时重申安装，且 pop 与
// List 左划删单条的失败关系在 InteractivePopGesture
// 显式区分（边缘向右返回 / 向左删单条，不冲突）。

struct HistoryView: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel
    @Environment(\.dismiss) private var dismiss

    /// 清除全部二次确认是否呈现。
    @State private var showClearConfirmation = false
    /// 清除全部进行中（按钮转圈、防重复触发）。
    @State private var isClearing = false
    /// 左划删除进行中的记录 id（防重复触发；行已乐观移除，
    /// 此集合同时挡住清除全部与单条删除并发竞态）。
    @State private var deletingIDs: Set<String> = []
    /// 删除/清除失败文案（弹窗呈现，nil 不呈现）。
    @State private var actionError: String?

    private var entries: [RefreshHistoryEntry] {
        viewModel.history
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if entries.isEmpty {
                AppEmptyState(
                    title: LS("history.empty.title"),
                    detail: LS("history.empty.detail")
                )
                .padding(.init(top: 12, leading: 16, bottom: 0, trailing: 16))
                Spacer()
            } else {
                List {
                    ForEach(entries) { entry in
                        entryRow(entry)
                            .listRowBackground(AppColors.groupBackground)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    delete(entry)
                                } label: {
                                    Label(LS("home.menu.delete"), systemImage: "trash")
                                }
                                .disabled(isClearing || deletingIDs.contains(entry.id))
                            }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        // 左边缘右划返回：本页出现时重申 pop 安装，
        // 不只依赖首页探针（List 左划删除 pan 抢手势
        // 的口径见 InteractivePopGesture 文件头）。
        .interactivePopGestureInstalled()
        // 左边缘右划返回兜底：不只依赖系统 pop 识别器
        // （List 左划删除 pan 可抢先），本页自带边缘
        // 手势，触发与返回按钮同路 dismiss。
        .edgeSwipeBack { dismiss() }
        .task {
            await viewModel.reloadHistory()
        }
        .appConfirmationDialog(
            title: LS("Clear all refresh history?"),
            isPresented: $showClearConfirmation,
            message: LS("This deletes all refresh history records. Your apps are not affected."),
            actions: [
                AppAlertAction(title: LS("Clear All"), role: .destructive) {
                    clearAll()
                },
                AppAlertAction(title: LS("common.cancel"), role: .cancel),
            ]
        )
        .appAlert(
            title: LS("home.action.failed.title"),
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            ),
            message: actionError
        )
    }

    // MARK: - 头部（返回 + 居中标题 + 右侧清除全部）

    private var header: some View {
        ZStack {
            Text(LS("history.title"))
                .font(AppFont.title2())
                .foregroundStyle(AppColors.label)
            HStack(spacing: 10) {
                AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                    dismiss()
                }
                Spacer()
                if !entries.isEmpty {
                    Button {
                        showClearConfirmation = true
                    } label: {
                        HStack(spacing: 4) {
                            if isClearing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "trash")
                            }
                            Text(LS("Clear All"))
                        }
                        .font(AppFont.smallSemibold())
                        .foregroundStyle(AppColors.danger)
                        .padding(.init(top: 6, leading: 10, bottom: 6, trailing: 10))
                        .background(AppColors.groupBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isClearing || !deletingIDs.isEmpty)
                    .accessibilityLabel(LS("Clear All"))
                }
            }
        }
        .padding(.init(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    // MARK: - 单条记录行

    private func entryRow(_ entry: RefreshHistoryEntry) -> some View {
        // 自动续签跳过行（srv 2026-12-10）：标题「自动续签
        // 已跳过」，详情为跳过原因（次要色，非错误红），
        // 图标中性跳过态；其余行与既有一致。
        let isAutoRenewSkip = entry.method
            == RefreshMethod.autoRenewSkipped.rawValue
        return HStack(alignment: .top, spacing: 10) {
            AppHistoryStatusIcon(
                status: isAutoRenewSkip
                    ? .skipped
                    : (entry.succeeded ? .success : .failure)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(isAutoRenewSkip
                    ? LS("autoRenew.skipped.title")
                    : entry.bundleIdentifier)
                    .font(AppFont.bodySmallSemibold())
                    .foregroundStyle(AppColors.label)
                Text(entrySubtitle(entry))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
                if let expirationLine = RefreshHistoryText
                    .expirationLine(entry: entry) {
                    Text(expirationLine)
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                if let errorMessage = entry.errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(AppFont.small())
                        .foregroundStyle(isAutoRenewSkip
                            ? AppColors.secondaryLabel
                            : AppColors.danger)
                }
            }
            Spacer()
            if deletingIDs.contains(entry.id) {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
    }

    /// 行副标题：方式 · 时间 · 成败。跳过行无成败：自动
    /// 刷新 · 时间（标题已是「自动续签已跳过」）。
    private func entrySubtitle(_ entry: RefreshHistoryEntry) -> String {
        let time = entry.date.formatted(date: .abbreviated, time: .shortened)
        if entry.method == RefreshMethod.autoRenewSkipped.rawValue {
            return "\(LS("refresh.method.autoRefresh")) · \(time)"
        }
        let method = RefreshHistoryText.methodLabel(rawValue: entry.method)
        let outcome = entry.succeeded
            ? LS("myapps.refresh.last.success")
            : LS("myapps.refresh.last.failed")
        return "\(method) · \(time) · \(outcome)"
    }

    // MARK: - 删除动作

    /// 左划删除单条：只删该记录，不影响应用。进行中防重复；
    /// 失败弹窗（Store 已记日志并恢复列表）。
    private func delete(_ entry: RefreshHistoryEntry) {
        guard !isClearing, !deletingIDs.contains(entry.id) else { return }
        deletingIDs.insert(entry.id)
        Task {
            do {
                try await viewModel.deleteHistoryEntry(id: entry.id)
            } catch {
                actionError = error.localizedDescription
            }
            deletingIDs.remove(entry.id)
        }
    }

    /// 清除全部（二次确认后）：只删记录，不影响应用；
    /// 成功后列表为空态，失败弹窗并恢复列表。
    private func clearAll() {
        guard !isClearing, deletingIDs.isEmpty else { return }
        isClearing = true
        Task {
            do {
                try await viewModel.clearHistory()
            } catch {
                actionError = error.localizedDescription
            }
            isClearing = false
        }
    }
}

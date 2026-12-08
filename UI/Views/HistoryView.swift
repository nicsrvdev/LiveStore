import SwiftUI

// MARK: - HistoryView（刷新记录）
//
// 原型：SCREEN_INVENTORY Screen 9（history）。
// 结构：圆形返回按钮 + 标题「记录」；分组列表（成功/失败行）。
// 导航（NAVIGATION_MAP #7/#26/#33）：我的应用刷新头、
// 高级 → 查看刷新记录均可进入；返回按真实导航栈回哪去。
//
// Phase 7 Wave 2 接线：真实刷新历史（经 ViewModel 注入，
// 两入口同源）。记录字段为单应用尝试（bundleID / 时间 / 成败 /
// 错误 / 方式），无批次字段；行按「方式 + 分钟」批次渲染
//（时间 / 方式 / 成败 / 应用数），批内失败逐条列明应用与原因。
// 无记录时真实空态。只有成功/失败两种行态；无筛选、无清空入口。

struct HistoryView: View {
    @EnvironmentObject private var viewModel: RefreshCenterViewModel
    @Environment(\.dismiss) private var dismiss

    private var batches: [RefreshHistoryBatch] {
        RefreshHistoryBatch.group(viewModel.history)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    AppGlassRoundButton(systemImage: "chevron.left", accessibilityLabel: LS("common.back")) {
                        dismiss()
                    }
                    Text(LS("history.title"))
                        .font(AppFont.title2())
                        .foregroundStyle(AppColors.label)
                    Spacer()
                }
                .padding(.bottom, 4)
                if batches.isEmpty {
                    AppEmptyState(
                        title: LS("history.empty.title"),
                        detail: LS("history.empty.detail")
                    )
                    .padding(.top, 8)
                } else {
                    AppGroupCard {
                        ForEach(Array(batches.enumerated()), id: \.element.id) { index, batch in
                            batchRow(batch)
                            if index < batches.count - 1 {
                                Divider().padding(.leading, 58)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.init(top: 4, leading: 16, bottom: 28, trailing: 16))
        }
        .background(AppColors.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.reloadHistory()
        }
    }

    // MARK: - 批次行

    private func batchRow(_ batch: RefreshHistoryBatch) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AppHistoryStatusIcon(status: batch.isSuccess ? .success : .failure)
            VStack(alignment: .leading, spacing: 2) {
                Text(batchTitle(batch))
                    .font(AppFont.bodySmallSemibold())
                    .foregroundStyle(AppColors.label)
                Text(batchSubtitle(batch))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
                ForEach(batch.entries.filter { !$0.succeeded }) { entry in
                    Text(failureDetail(entry))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.danger)
                }
            }
            Spacer()
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
    }

    /// 行标题：单应用批显示 Bundle ID，多应用批显示应用数与成败汇总。
    private func batchTitle(_ batch: RefreshHistoryBatch) -> String {
        if batch.appCount == 1, let entry = batch.entries.first {
            return entry.bundleIdentifier
        }
        let apps = LS("history.batch.apps")
            .replacingOccurrences(of: "%lld", with: "\(batch.appCount)")
        let summary = LS("history.batch.summary")
            .replacingOccurrences(of: "%1$lld", with: "\(batch.successCount)")
            .replacingOccurrences(of: "%2$lld", with: "\(batch.failureCount)")
        return "\(apps) · \(summary)"
    }

    /// 行副标题：方式 · 时间（单应用批再带成败）。
    private func batchSubtitle(_ batch: RefreshHistoryBatch) -> String {
        let method = RefreshHistoryText.methodLabel(rawValue: batch.method)
        let time = batch.date.formatted(date: .abbreviated, time: .shortened)
        if batch.appCount == 1 {
            let outcome = batch.isSuccess
                ? LS("myapps.refresh.last.success")
                : LS("myapps.refresh.last.failed")
            return "\(method) · \(time) · \(outcome)"
        }
        return "\(method) · \(time)"
    }

    private func failureDetail(_ entry: RefreshHistoryEntry) -> String {
        if let errorMessage = entry.errorMessage, !errorMessage.isEmpty {
            return "\(entry.bundleIdentifier)：\(errorMessage)"
        }
        return entry.bundleIdentifier
    }
}

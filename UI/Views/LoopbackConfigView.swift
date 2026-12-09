import SwiftUI

// MARK: - LoopbackConfigView（回环连接，Phase 4，P1-2）
//
// 自动发现（srv 2026-12-10：默认开启，内容置于自定义回环地址与
// 端口上方并显示发现结果）+ 自定义地址/端口手动覆盖 + 就绪探针
// 结果显示 + 错误文案。保存自定义即切换为手动覆盖并关闭自动
// 发现；重新开启自动发现随即运行发现。
// 本页不显示任何配对文件相关项（状态/导入/删除，srv UI 清单
// 第 9 条）；配对文件导入/导出/删除入口在高级 → 配对文件管理
//（PairingFileManagementView），后端能力保留不动。
// ViewModel 由依赖容器持有，经 `.environmentObject` 从根视图注入
//（UI 文件只认 ViewModel，不直接认 Store）。

struct LoopbackConfigView: View {
    @EnvironmentObject private var viewModel: LoopbackConfigViewModel

    var body: some View {
        Group {
            // 自动发现卡片（自定义上方）：开关 + 发现结果 + 重新发现。
            AppGroupCard {
                AppListRow(
                    title: LS("loopback.auto.title"),
                    subtitle: LS("loopback.auto.subtitle"),
                    style: .plain,
                    trailing: .toggle(autoDiscoveryBinding),
                    isDisabled: viewModel.busyActionID != nil,
                    isBusy: viewModel.isDiscovering,
                    showsDivider: true
                )
                discoveryResultRow
                Divider().padding(.leading, 14)
                AppListRow(
                    title: LS("loopback.auto.rediscover"),
                    style: .link,
                    trailing: .none,
                    isDisabled: !viewModel.isAutoDiscoveryEnabled
                        || viewModel.busyActionID != nil
                        || viewModel.isDiscovering,
                    isBusy: viewModel.busyActionID == .autoDiscovery
                        && viewModel.isDiscovering
                ) {
                    Task { await viewModel.discover() }
                }
            }
            feedbackRow(actions: [.autoDiscovery], showsBusy: false)
            AppSectionTitle(LS("loopback.custom.title"), centered: true)
            AppGroupCard {
                fieldRow(
                    label: LS("loopback.host.label"),
                    text: $viewModel.endpointHost,
                    keyboard: .URL
                )
                Divider().padding(.leading, 14)
                fieldRow(
                    label: LS("loopback.port.label"),
                    text: $viewModel.endpointPort,
                    keyboard: .numberPad
                )
            }
            AppGroupCard {
                AppListRow(
                    title: LS("loopback.save"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.busyActionID != nil,
                    isBusy: viewModel.busyActionID == .saveEndpoint,
                    showsDivider: true
                ) {
                    Task { await viewModel.saveEndpoint() }
                }
                AppListRow(
                    title: LS("loopback.probe"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.busyActionID != nil,
                    isBusy: viewModel.busyActionID == .probe
                ) {
                    Task { await viewModel.probe() }
                }
            }
            .padding(.top, 12)
            feedbackRow(actions: [.saveEndpoint, .probe])
            AppGroupCard {
                AppListRow(
                    title: LS("loopback.status.title"),
                    style: .keyValue,
                    // P8-017：自动探针刷新此状态；首次探针中
                    // 显示检查中，已有结果时保留旧文案不闪烁。
                    trailing: .value(
                        viewModel.probeDetail
                            ?? (viewModel.isProbing || viewModel.isDiscovering
                                ? LS("health.status.checking")
                                : LS("loopback.status.notChecked"))
                    )
                )
            }
            .padding(.top, 12)
            AppFootnote(LS("loopback.footnote"))
        }
        .task {
            await viewModel.onAppear()
        }
    }

    /// 自动发现开关绑定：拨动即持久化，开启随即发现（结果在
    /// 卡片内就近显示），不只改本地状态。
    private var autoDiscoveryBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isAutoDiscoveryEnabled },
            set: { enabled in
                Task { await viewModel.setAutoDiscoveryEnabled(enabled) }
            }
        )
    }

    /// 发现结果行：发现中 spinner / 已发现就绪绿勾 / 已发现未
    /// 就绪、未发现、失败红叹号 / 已关闭、未发现过灰色提示。
    private var discoveryResultRow: some View {
        HStack(spacing: 8) {
            if viewModel.isDiscovering {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: discoveryIconName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(discoveryIconColor)
            }
            Text(viewModel.discoveryDetail)
                .font(AppFont.secondary())
                .foregroundStyle(AppColors.secondaryLabel)
            Spacer()
        }
        .padding(.init(top: 10, leading: 14, bottom: 10, trailing: 14))
    }

    private var discoveryIconName: String {
        switch viewModel.discoveryState {
        case .found(_, .reachable):
            return "checkmark.circle.fill"
        case .found, .notFound, .failed:
            return "exclamationmark.circle.fill"
        case .disabled, .idle, .discovering:
            return "magnifyingglass.circle"
        }
    }

    private var discoveryIconColor: Color {
        switch viewModel.discoveryState {
        case .found(_, .reachable):
            return AppColors.success
        case .found, .notFound, .failed:
            return AppColors.danger
        case .disabled, .idle, .discovering:
            return AppColors.tertiaryLabel
        }
    }

    /// 卡片旁就近反馈（P8-013）：只显示本卡片动作的
    /// 进行中 / 完成 / 失败。
    private func feedbackRow(
        actions: [LoopbackActionID], showsBusy: Bool = true
    ) -> some View {
        let feedback = viewModel.actionFeedback.flatMap {
            actions.contains($0.id) ? $0 : nil
        }
        return SettingsActionStatusRow(
            // 自动发现进行中已在卡片内结果行显示，不重复 spinner。
            isBusy: showsBusy
                && (viewModel.busyActionID.map { actions.contains($0) } ?? false),
            message: feedback?.message,
            isError: feedback?.isError ?? false
        )
    }

    /// 一行可编辑字段：标签 + 右对齐输入框（与 `AppListRow` 同款行距）。
    private func fieldRow(
        label: String,
        text: Binding<String>,
        keyboard: UIKeyboardType
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
            Spacer()
            TextField(label, text: text)
                .font(AppFont.body())
                .foregroundStyle(AppColors.label)
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .autocapitalization(.none)
                .disableAutocorrection(true)
        }
        .padding(.init(top: 12, leading: 14, bottom: 12, trailing: 14))
    }
}

import SwiftUI

// MARK: - LoopbackConfigView（回环连接，最小可用配置入口，Phase 4，P1-2）
//
// 回环 IP 编辑 + 就绪探针结果显示 + 错误文案；完整设置页仍留 Phase 7。
// ViewModel 由依赖容器持有，经 `.environmentObject` 从根视图注入
//（UI 文件只认 ViewModel，不直接认 Store）。

struct LoopbackConfigView: View {
    @EnvironmentObject private var viewModel: LoopbackConfigViewModel

    var body: some View {
        Group {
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
                AppListRow(title: LS("loopback.save"), style: .link, trailing: .none, showsDivider: true) {
                    Task { await viewModel.saveEndpoint() }
                }
                AppListRow(title: LS("loopback.probe"), style: .link, trailing: .none) {
                    Task { await viewModel.probe() }
                }
            }
            .padding(.top, 12)
            AppGroupCard {
                AppListRow(
                    title: LS("loopback.status.title"),
                    style: .keyValue,
                    trailing: .value(viewModel.probeDetail ?? LS("loopback.status.notChecked"))
                )
            }
            .padding(.top, 12)
            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(AppFont.secondary())
                    .foregroundStyle(AppColors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            AppFootnote(LS("loopback.footnote"))
        }
        .task {
            await viewModel.probe()
        }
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

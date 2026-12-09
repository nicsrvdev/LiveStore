import SwiftUI
import UniformTypeIdentifiers

// MARK: - LoopbackConfigView（回环连接，最小可用配置入口，Phase 4，P1-2）
//
// 回环 IP 编辑 + 就绪探针结果显示 + 配对文件导入/状态/删除
//（Phase 7 Wave 1a）+ 错误文案。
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
            AppGroupCard {
                AppListRow(
                    title: LS("loopback.pairing.title"),
                    style: .keyValue,
                    trailing: .value(
                        !viewModel.hasPairingFile
                            ? LS("loopback.pairing.notImported")
                            : viewModel.isPairingFileApplied
                                ? LS("loopback.pairing.applied")
                                : LS("loopback.pairing.importedNotApplied")
                    ),
                    showsDivider: true
                )
                AppListRow(
                    title: LS("loopback.pairing.import"),
                    style: .link,
                    trailing: .none,
                    isDisabled: viewModel.isPairingFileBusy,
                    showsDivider: viewModel.hasPairingFile
                ) {
                    viewModel.showPairingFileImporter = true
                }
                if viewModel.hasPairingFile {
                    AppListRow(
                        title: LS("loopback.pairing.delete"),
                        style: .danger,
                        trailing: .none,
                        isDisabled: viewModel.isPairingFileBusy
                    ) {
                        Task { await viewModel.deletePairingFile() }
                    }
                }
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
        .fileImporter(
            isPresented: $viewModel.showPairingFileImporter,
            allowedContentTypes: [.propertyList, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await viewModel.importPairingFile(from: url) }
            case .failure(let error):
                viewModel.reportPairingImportFailure(error)
            }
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

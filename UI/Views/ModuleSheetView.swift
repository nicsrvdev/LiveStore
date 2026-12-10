import SwiftUI
import UniformTypeIdentifiers

// MARK: - ModuleSheetView（模块半屏，srv 2026-12-10）
//
// 首页顶栏模块图标打开的半屏弹窗，形态与健康半屏
// （HealthStatusSheet）/ 安装 sheet 一致：左上角返回关闭、
// 标题居中、右上角动作按钮（「签名模块」），下拉或点上半屏
// 由系统收起（呈现方设 detents，不禁交互关闭）。
// 此前模块图标错接安装全页；模块后端（全局 Tweaks 文件夹 /
// TweakSigner / GuestSigningBridge）原本就有，缺管理 UI，
// 本页经 ModuleService 补齐：列表（名称 / 大小 / 已签名
// 标记）、导入 .dylib、签名全部、删除。
// 已签名标记来自 checkCodeSignature 真实判定（见
// ModuleService 文件头），签名后重扫列表刷新标记。
// 文案为英文键，zh/en 在 Localizable.xcstrings；传给
// String 参数组件的必须经 LS() 查表，裸字面量不本地化。

@MainActor
final class ModuleSheetViewModel: ObservableObject {
    @Published private(set) var modules: [ModuleEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSigning = false
    /// 动作结果反馈（导入 / 签名 / 删除）；nil 不显示。
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var statusIsError = false
    @Published var showImporter = false
    /// 待确认删除的模块；nil 表示无确认框。
    @Published var pendingDelete: ModuleEntry? = nil

    /// 扫描全局模块（签名判定逐文件走 checkCodeSignature，
    /// 放后台线程，不卡半屏打开动画）。
    func load() async {
        isLoading = true
        modules = await Task.detached(priority: .userInitiated) {
            ModuleService.listModules()
        }.value
        isLoading = false
    }

    /// 导入所选文件（可多选）；逐个导入，失败的如实汇总
    /// 并记日志，成功的照常落盘，不因一个失败全丢。
    func importModules(from urls: [URL]) async {
        var imported: [String] = []
        var failures: [String] = []
        for url in urls {
            do {
                imported.append(
                    try await Task.detached(priority: .userInitiated) {
                        try ModuleService.importModule(from: url)
                    }.value
                )
            } catch {
                UnifiedLogger.shared.error(
                    error,
                    context: "导入模块失败（\(url.lastPathComponent)）",
                    category: .runtime
                )
                failures.append(error.localizedDescription)
            }
        }
        await load()
        if failures.isEmpty {
            statusIsError = false
            statusMessage = imported.count == 1
                ? String(
                    format: String(localized: "Imported %@. Tap Sign Modules to sign it."),
                    imported[0]
                )
                : String(
                    format: String(localized: "Imported %lld modules. Tap Sign Modules to sign them."),
                    imported.count
                )
        } else {
            statusIsError = true
            statusMessage = failures.joined(separator: "\n")
        }
    }

    /// 签名全部全局模块（右上角按钮）：进行中转圈禁用。
    /// 结果以签后复查为准如实反馈：全部已签名才报成功；
    /// 部分 / 全部失败报成功数与逐个真实原因（红字 + 日志），
    /// 绝不以「签名完成」掩盖 0 成功。
    func signModules() async {
        guard !isSigning else { return }
        isSigning = true
        statusMessage = nil
        defer { isSigning = false }
        let outcome = await ModuleService.signModules()
        await load()
        if outcome.skippedNoCertificate {
            let message = String(localized: "No certificate is available, so modules were not signed. Import a certificate in Settings first.")
            UnifiedLogger.shared.warning(
                presentedMessage: message,
                context: "签名模块跳过：无证书",
                category: .signing
            )
            statusIsError = true
            statusMessage = message
        } else if outcome.noFiles {
            statusIsError = false
            statusMessage = String(localized: "There are no modules to sign.")
        } else if outcome.isFullSuccess {
            UnifiedLogger.shared.info(
                "模块签名完成：\(outcome.signedCount)/\(outcome.totalCount) 已签名",
                category: .signing
            )
            statusIsError = false
            statusMessage = String(
                format: String(localized: "Signing finished. %lld of %lld modules are signed."),
                outcome.signedCount, outcome.totalCount
            )
        } else {
            for failure in outcome.failures {
                UnifiedLogger.shared.warning(
                    presentedMessage: "\(failure.name)：\(failure.reason)",
                    context: "模块签名失败",
                    category: .signing
                )
            }
            UnifiedLogger.shared.warning(
                presentedMessage: "模块签名未全部成功：\(outcome.signedCount)/\(outcome.totalCount) 已签名",
                context: "模块签名结果",
                category: .signing
            )
            statusIsError = true
            let details = outcome.failures
                .map { "\($0.name): \($0.reason)" }
                .joined(separator: "\n")
            statusMessage = String(
                format: String(localized: "Signed %lld of %lld modules. Failures:"),
                outcome.signedCount, outcome.totalCount
            ) + "\n" + details
        }
    }

    /// 删除模块（确认后）：失败记日志并显示，不静默。
    func deleteModule(_ entry: ModuleEntry) async {
        pendingDelete = nil
        do {
            try await Task.detached(priority: .userInitiated) {
                try ModuleService.deleteModule(entry)
            }.value
            await load()
            statusIsError = false
            statusMessage = String(format: String(localized: "Deleted %@."), entry.name)
        } catch {
            UnifiedLogger.shared.error(
                error,
                context: "删除模块失败（\(entry.name)）",
                category: .runtime
            )
            statusIsError = true
            statusMessage = error.localizedDescription
        }
    }

    func reportImporterFailure(_ error: Error) {
        UnifiedLogger.shared.error(
            error, context: "模块文件选择失败", category: .runtime
        )
        statusIsError = true
        statusMessage = error.localizedDescription
    }
}

struct ModuleSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ModuleSheetViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let statusMessage = viewModel.statusMessage {
                        Text(statusMessage)
                            .font(AppFont.small())
                            .foregroundStyle(
                                viewModel.statusIsError
                                    ? AppColors.danger
                                    : AppColors.success
                            )
                            .padding(.bottom, 12)
                    }
                    AppGroupCard {
                        AppListRow(
                            title: LS("Import Module"),
                            subtitle: ".dylib",
                            style: .link,
                            trailing: .none,
                            icon: (
                                systemImage: "plus",
                                background: AppColors.accent
                            )
                        ) {
                            viewModel.showImporter = true
                        }
                    }
                    moduleList
                        .padding(.top, 12)
                    AppFootnote(
                        LS("Modules in the global Tweaks folder load into guest apps. Sign modules after importing or changing certificates.")
                    )
                }
                .padding(.init(top: 0, leading: 16, bottom: 28, trailing: 16))
            }
        }
        .background(AppColors.pageBackground)
        .task { await viewModel.load() }
        .fileImporter(
            isPresented: $viewModel.showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await viewModel.importModules(from: urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    viewModel.reportImporterFailure(error)
                }
            }
        }
        .confirmationDialog(
            "Delete Module?",
            isPresented: Binding(
                get: { viewModel.pendingDelete != nil },
                set: { if !$0 { viewModel.pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entry = viewModel.pendingDelete {
                Button(LS("settings.common.delete"), role: .destructive) {
                    Task { await viewModel.deleteModule(entry) }
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                viewModel.pendingDelete = nil
            }
        } message: {
            if let entry = viewModel.pendingDelete {
                Text(String(
                    format: String(localized: "Delete %@? Guest apps will no longer load it."),
                    entry.name
                ))
            }
        }
    }

    // MARK: - 头部（与健康半屏同形态）

    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                AppGlassRoundButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: LS("common.back")
                ) {
                    dismiss()
                }
                Spacer()
                signButton
            }
            Text(LS("home.topbar.modules"))
                .font(AppFont.centeredNavTitle())
                .foregroundStyle(AppColors.label)
        }
        .padding(.init(top: 14, leading: 16, bottom: 12, trailing: 16))
    }

    /// 右上角「签名模块」：签名中转圈 + 禁用；无模块时
    /// 禁用变灰（导入行仍可达），给可见反馈。
    private var signButton: some View {
        Button {
            Task { await viewModel.signModules() }
        } label: {
            HStack(spacing: 5) {
                if viewModel.isSigning {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(AppColors.accent)
                }
                Text(LS("Sign Modules"))
                    .font(AppFont.pill())
                    .foregroundStyle(
                        signButtonEnabled
                            ? AppColors.accent
                            : AppColors.secondaryLabel
                    )
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!signButtonEnabled)
        .accessibilityLabel(LS("Sign Modules"))
    }

    private var signButtonEnabled: Bool {
        !viewModel.isSigning && !viewModel.modules.isEmpty
    }

    // MARK: - 模块列表

    @ViewBuilder
    private var moduleList: some View {
        if viewModel.isLoading && viewModel.modules.isEmpty {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(.vertical, 20)
        } else if viewModel.modules.isEmpty {
            AppEmptyState(
                title: LS("No Modules"),
                detail: LS("Import a .dylib module to get started.")
            )
        } else {
            AppGroupCard {
                ForEach(
                    Array(viewModel.modules.enumerated()),
                    id: \.element.id
                ) { index, entry in
                    moduleRow(entry)
                    if index < viewModel.modules.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
        }
    }

    private func moduleRow(_ entry: ModuleEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: 17))
                .foregroundStyle(AppColors.accent)
                .frame(width: 29, height: 29)
                .background(
                    AppColors.accent.opacity(0.13),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(AppFont.body())
                    .foregroundStyle(AppColors.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detailText(for: entry))
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.secondaryLabel)
            }
            Spacer()
            signedBadge(entry)
            Button {
                viewModel.pendingDelete = entry
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15))
                    .foregroundStyle(AppColors.danger)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                String(format: String(localized: "Delete %@"), entry.name)
            )
        }
        .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
        .frame(minHeight: 44)
    }

    /// 大小 + 共享 / 已禁用标记（真实来源与状态）。
    private func detailText(for entry: ModuleEntry) -> String {
        var parts = [
            ByteCountFormatter.string(
                fromByteCount: entry.sizeBytes, countStyle: .file
            )
        ]
        if entry.isShared { parts.append(LS("Shared")) }
        if entry.isDisabled { parts.append(LS("Disabled")) }
        return parts.joined(separator: " · ")
    }

    /// 已签名标记：真实签名判定结果，绿已签 / 橙未签。
    private func signedBadge(_ entry: ModuleEntry) -> some View {
        HStack(spacing: 3) {
            Image(
                systemName: entry.isSigned
                    ? "checkmark.seal.fill"
                    : "exclamationmark.triangle.fill"
            )
            .font(.system(size: 11, weight: .semibold))
            Text(LocalizedStringKey(
                entry.isSigned ? "Signed" : "Not Signed"
            ))
                .font(AppFont.smallSemibold())
        }
        .foregroundStyle(
            entry.isSigned
                ? AppColors.daysBadgeGreenText
                : AppColors.daysBadgeOrangeText
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            entry.isSigned
                ? AppColors.daysBadgeGreenBackground
                : AppColors.daysBadgeOrangeBackground,
            in: Capsule()
        )
    }
}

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
// 本页经 ModuleService 补齐：全局模块列表 / 导入 / 签名 /
// 删除，以及模块文件夹（srv 2026-12-10 22:45）：新建 /
// 重命名 / 删除文件夹、模块移入移出、文件夹指定到客人
// （多选，写客人 `LCTweakFolder`，与客人长按设置里的
// 文件夹选择同一数据源）。
// 已签名标记来自 checkCodeSignature 真实判定（见
// ModuleService 文件头），签名覆盖全局 + 文件夹内模块，
// 签后重扫列表刷新标记。
// 文案为英文键，zh/en 在 Localizable.xcstrings；传给
// String 参数组件的必须经 LS() 查表，裸字面量不本地化。

@MainActor
final class ModuleSheetViewModel: ObservableObject {
    /// 根目录全局模块（加载进同根全部客人）。
    @Published private(set) var modules: [ModuleEntry] = []
    /// 全部模块文件夹（含其中模块）。
    @Published private(set) var folders: [ModuleFolder] = []
    /// 全部客人（文件夹指定状态数据源）。
    @Published private(set) var guests: [GuestAppRecord] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSigning = false
    /// 动作结果反馈（导入 / 签名 / 文件夹操作）；nil 不显示。
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var statusIsError = false
    @Published var showImporter = false
    /// 导入目标文件夹；nil 导入到全局根目录。
    var importTargetFolder: ModuleFolder? = nil
    /// 待确认删除的模块；nil 表示无确认框。
    @Published var pendingDelete: ModuleEntry? = nil
    /// 待确认删除的文件夹；nil 表示无确认框。
    @Published var pendingDeleteFolder: ModuleFolder? = nil

    var hasAnyModules: Bool {
        !modules.isEmpty
            || folders.contains { !$0.modules.isEmpty }
    }

    /// 是否存在共享根（建文件夹时提供位置选择）。
    var hasSharedRoot: Bool { ModuleService.hasSharedRoot() }

    func folder(id: String?) -> ModuleFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    /// 当前指定了该文件夹的同根客人。
    func assignedGuests(for folder: ModuleFolder) -> [GuestAppRecord] {
        guests.filter {
            $0.isShared == folder.isShared
                && $0.tweakFolder == folder.name
        }
    }

    /// 扫描模块 / 文件夹 / 客人（签名判定逐文件走
    /// checkCodeSignature，放后台线程，不卡半屏打开动画）。
    func load() async {
        isLoading = true
        let snapshot = await Task.detached(priority: .userInitiated) {
            (
                modules: ModuleService.listModules(),
                folders: ModuleService.listFolders(),
                guests: ModuleService.guests()
            )
        }.value
        modules = snapshot.modules
        folders = snapshot.folders
        guests = snapshot.guests
        isLoading = false
    }

    /// 后台执行一个文件操作并重扫；成功 / 失败都给可见
    /// 反馈，失败记日志并显示真实原因，不静默。
    @discardableResult
    private func run(
        successMessage: String?,
        logContext: String,
        work: @escaping @Sendable () throws -> Void
    ) async -> Bool {
        do {
            try await Task.detached(priority: .userInitiated) {
                try work()
            }.value
            await load()
            statusIsError = false
            statusMessage = successMessage
            return true
        } catch {
            UnifiedLogger.shared.error(
                error, context: logContext, category: .runtime
            )
            await load()
            statusIsError = true
            statusMessage = error.localizedDescription
            return false
        }
    }

    /// 导入所选文件（可多选）到全局根目录或目标文件夹；
    /// 逐个导入，失败的如实汇总并记日志，成功的照常落盘，
    /// 不因一个失败全丢。
    func importModules(from urls: [URL]) async {
        let target = importTargetFolder
        importTargetFolder = nil
        var imported: [String] = []
        var failures: [String] = []
        for url in urls {
            do {
                imported.append(
                    try await Task.detached(priority: .userInitiated) {
                        try ModuleService.importModule(
                            from: url, into: target
                        )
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

    /// 签名全部模块（全局 + 文件夹内，右上角按钮）：
    /// 进行中转圈禁用。结果以签后复查为准如实反馈：全部
    /// 已签名才报成功；部分 / 全部失败报成功数与逐个真实
    /// 原因（红字 + 日志），绝不以「签名完成」掩盖 0 成功。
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
        await run(
            successMessage: String(
                format: String(localized: "Deleted %@."), entry.name
            ),
            logContext: "delete module failed (\(entry.name))"
        ) {
            try ModuleService.deleteModule(entry)
        }
    }

    /// 新建文件夹；成功返回新文件夹（供直接打开详情）。
    func createFolder(
        name: String, isShared: Bool
    ) async -> ModuleFolder? {
        do {
            let folder = try await Task.detached(
                priority: .userInitiated
            ) {
                try ModuleService.createFolder(
                    name: name, isShared: isShared
                )
            }.value
            await load()
            statusIsError = false
            statusMessage = String(
                format: String(localized: "Created folder “%@”."),
                folder.name
            )
            return self.folder(id: folder.id) ?? folder
        } catch {
            UnifiedLogger.shared.error(
                error,
                context: "新建模块文件夹失败（\(name)）",
                category: .runtime
            )
            await load()
            statusIsError = true
            statusMessage = error.localizedDescription
            return nil
        }
    }

    /// 重命名文件夹（指定关系同步改名，见 ModuleService）。
    @discardableResult
    func renameFolder(
        _ folder: ModuleFolder, to name: String
    ) async -> Bool {
        await run(
            successMessage: String(
                format: String(localized: "Renamed folder to “%@”."),
                name.trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            logContext: "rename module folder failed (\(folder.name))"
        ) {
            try ModuleService.renameFolder(folder, to: name)
        }
    }

    /// 删除文件夹（确认后，含内容去向选择）。
    @discardableResult
    func deleteFolder(
        _ folder: ModuleFolder,
        disposition: ModuleService.FolderDeletion
    ) async -> Bool {
        pendingDeleteFolder = nil
        return await run(
            successMessage: String(
                format: String(localized: "Deleted folder “%@”."),
                folder.name
            ),
            logContext: "delete module folder failed (\(folder.name))"
        ) {
            try ModuleService.deleteFolder(
                folder, disposition: disposition
            )
        }
    }

    /// 把模块移入文件夹 / 移回全局（folder=nil）。
    func moveModule(
        _ entry: ModuleEntry, to folder: ModuleFolder?
    ) async {
        let message = folder.map {
            String(
                format: String(localized: "Moved %@ to “%@”."),
                entry.name, $0.name
            )
        } ?? String(
            format: String(localized: "Moved %@ to the global folder."),
            entry.name
        )
        await run(
            successMessage: message,
            logContext: "move module failed (\(entry.name))"
        ) {
            try ModuleService.moveModule(entry, to: folder)
        }
    }

    /// 切换某客人对文件夹的指定（立即写入客人
    /// `LCTweakFolder` 并重扫；选中即替换客人原文件夹）。
    func toggleAssignment(
        folder: ModuleFolder, guest: GuestAppRecord
    ) async {
        var selected = Set(assignedGuests(for: folder).map(\.id))
        let assigning = !selected.contains(guest.id)
        if assigning {
            selected.insert(guest.id)
        } else {
            selected.remove(guest.id)
        }
        let guestName = guest.displayName ?? guest.id
        let message = assigning
            ? String(
                format: String(localized: "“%@” will now load into %@."),
                folder.name, guestName
            )
            : String(
                format: String(localized: "“%@” will no longer load into %@."),
                folder.name, guestName
            )
        await run(
            successMessage: message,
            logContext: "assign module folder failed (\(folder.name) -> \(guest.id))"
        ) {
            try ModuleService.setFolderAssignment(
                folderName: folder.name,
                isShared: folder.isShared,
                selectedGuestIDs: selected
            )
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
    /// 当前打开的文件夹详情（文件夹 id）；nil 为根页面。
    @State private var openFolderID: String? = nil
    /// 当前打开的指定客人页（文件夹 id）。
    @State private var assigningFolderID: String? = nil
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renamingFolder: ModuleFolder? = nil
    @State private var renameText = ""

    private var openFolder: ModuleFolder? {
        viewModel.folder(id: openFolderID)
    }

    private var assigningFolder: ModuleFolder? {
        viewModel.folder(id: assigningFolderID)
    }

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
                    if let assigningFolder {
                        assignmentPage(assigningFolder)
                    } else if let openFolder {
                        folderPage(openFolder)
                    } else {
                        rootPage
                    }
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
        .alert(
            LS("New Folder"),
            isPresented: $showNewFolder
        ) {
            TextField(LS("Folder Name"), text: $newFolderName)
            if viewModel.hasSharedRoot {
                Button(LS("Create Private Folder")) {
                    createFolder(isShared: false)
                }
                Button(LS("Create Shared Folder")) {
                    createFolder(isShared: true)
                }
            } else {
                Button(LS("Create")) {
                    createFolder(isShared: false)
                }
            }
            Button(LS("common.cancel"), role: .cancel) {}
        } message: {
            Text(LS("Modules in a folder only load into the apps you assign it to. Private folders are for private apps, shared folders for shared apps."))
        }
        .alert(
            LS("Rename Folder"),
            isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            ),
            presenting: renamingFolder
        ) { folder in
            TextField(LS("Folder Name"), text: $renameText)
            Button(LS("Rename")) {
                let name = renameText
                renamingFolder = nil
                Task {
                    if await viewModel.renameFolder(folder, to: name) {
                        // 改名后路径变化，详情页跟随新文件夹。
                        let trimmed = name.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )
                        openFolderID = viewModel.folders.first {
                            $0.name == trimmed
                                && $0.isShared == folder.isShared
                        }?.id
                    }
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                renamingFolder = nil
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
        .confirmationDialog(
            "Delete Folder?",
            isPresented: Binding(
                get: { viewModel.pendingDeleteFolder != nil },
                set: { if !$0 { viewModel.pendingDeleteFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let folder = viewModel.pendingDeleteFolder {
                Button(LS("Move Modules to Global Folder")) {
                    deleteFolder(folder, disposition: .moveContentsToRoot)
                }
                Button(
                    LS("Delete Folder and Modules"),
                    role: .destructive
                ) {
                    deleteFolder(folder, disposition: .deleteContents)
                }
            }
            Button(LS("common.cancel"), role: .cancel) {
                viewModel.pendingDeleteFolder = nil
            }
        } message: {
            if let folder = viewModel.pendingDeleteFolder {
                Text(String(
                    format: String(localized: "Delete folder “%@”? Apps assigned to it will no longer load its modules. Moving modules to the global folder makes them load into all apps in the same location."),
                    folder.name
                ))
            }
        }
    }

    private func createFolder(isShared: Bool) {
        let name = newFolderName
        newFolderName = ""
        Task {
            if let folder = await viewModel.createFolder(
                name: name, isShared: isShared
            ) {
                openFolderID = folder.id
            }
        }
    }

    private func deleteFolder(
        _ folder: ModuleFolder,
        disposition: ModuleService.FolderDeletion
    ) {
        Task {
            if await viewModel.deleteFolder(
                folder, disposition: disposition
            ), openFolderID == folder.id {
                openFolderID = nil
                assigningFolderID = nil
            }
        }
    }

    // MARK: - 头部（与健康半屏同形态）

    private var headerTitle: String {
        if let assigningFolder {
            return String(
                format: String(localized: "Assign “%@”"),
                assigningFolder.name
            )
        }
        if let openFolder {
            return openFolder.name
        }
        return LS("home.topbar.modules")
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                AppGlassRoundButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: LS("common.back")
                ) {
                    if assigningFolderID != nil {
                        assigningFolderID = nil
                    } else if openFolderID != nil {
                        openFolderID = nil
                    } else {
                        dismiss()
                    }
                }
                Spacer()
                signButton
            }
            Text(headerTitle)
                .font(AppFont.centeredNavTitle())
                .foregroundStyle(AppColors.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 90)
        }
        .padding(.init(top: 14, leading: 16, bottom: 12, trailing: 16))
    }

    /// 右上角「签名模块」：签名中转圈 + 禁用；无模块
    /// （全局与文件夹内皆空）时禁用变灰，给可见反馈。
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
        !viewModel.isSigning && viewModel.hasAnyModules
    }

    // MARK: - 根页面

    @ViewBuilder
    private var rootPage: some View {
        AppGroupCard {
            AppListRow(
                title: LS("Import Module"),
                subtitle: ".dylib",
                style: .link,
                trailing: .none,
                icon: (
                    systemImage: "plus",
                    background: AppColors.accent
                ),
                showsDivider: true
            ) {
                viewModel.importTargetFolder = nil
                viewModel.showImporter = true
            }
            AppListRow(
                title: LS("New Folder"),
                subtitle: LS("Group modules for specific apps"),
                style: .link,
                trailing: .none,
                icon: (
                    systemImage: "folder.badge.plus",
                    background: AppColors.accent
                )
            ) {
                newFolderName = ""
                showNewFolder = true
            }
        }
        if viewModel.isLoading
            && viewModel.modules.isEmpty
            && viewModel.folders.isEmpty {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(.vertical, 20)
        } else {
            if !viewModel.folders.isEmpty {
                sectionTitle(LS("Module Folders"))
                AppGroupCard {
                    ForEach(
                        Array(viewModel.folders.enumerated()),
                        id: \.element.id
                    ) { index, folder in
                        folderRow(folder)
                        if index < viewModel.folders.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
            }
            sectionTitle(LS("Global Modules"))
            if viewModel.modules.isEmpty {
                AppEmptyState(
                    title: LS("No Modules"),
                    detail: LS("Import a .dylib module to get started.")
                )
            } else {
                moduleCard(viewModel.modules)
            }
        }
        AppFootnote(
            LS("Global modules load into all guest apps in the same location. Modules in a folder only load into apps assigned to that folder. Sign modules after importing or changing certificates.")
        )
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(AppFont.sectionTitle())
            .foregroundStyle(AppColors.secondaryLabel)
            .padding(.init(top: 18, leading: 4, bottom: 8, trailing: 0))
    }

    private func folderRow(_ folder: ModuleFolder) -> some View {
        Button {
            openFolderID = folder.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 29, height: 29)
                    .background(
                        AppColors.accent.opacity(0.13),
                        in: RoundedRectangle(
                            cornerRadius: 7, style: .continuous
                        )
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .font(AppFont.body())
                        .foregroundStyle(AppColors.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(folderDetailText(folder))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppColors.tertiaryLabel)
            }
            .padding(.init(top: 9, leading: 14, bottom: 9, trailing: 14))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                assigningFolderID = folder.id
            } label: {
                Label(LS("Assign to Apps"), systemImage: "person.2")
            }
            Button {
                renameText = folder.name
                renamingFolder = folder
            } label: {
                Label(LS("Rename Folder"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                viewModel.pendingDeleteFolder = folder
            } label: {
                Label(LS("Delete Folder"), systemImage: "trash")
            }
        }
    }

    /// 模块数 + 共享 / 禁用 + 指定客人数（真实状态）。
    private func folderDetailText(_ folder: ModuleFolder) -> String {
        var parts = [
            String(
                format: String(localized: "%lld modules"),
                folder.modules.count
            )
        ]
        if folder.isShared { parts.append(LS("Shared")) }
        if folder.isDisabled { parts.append(LS("Disabled")) }
        let assigned = viewModel.assignedGuests(for: folder).count
        parts.append(
            assigned > 0
                ? String(
                    format: String(localized: "Assigned to %lld apps"),
                    assigned
                )
                : LS("Not assigned")
        )
        return parts.joined(separator: " · ")
    }

    // MARK: - 文件夹详情

    @ViewBuilder
    private func folderPage(_ folder: ModuleFolder) -> some View {
        AppGroupCard {
            AppListRow(
                title: LS("Assign to Apps"),
                subtitle: assignmentSummary(folder),
                style: .plain,
                trailing: .chevron,
                icon: (
                    systemImage: "person.2.fill",
                    background: AppColors.accent
                ),
                showsDivider: true
            ) {
                assigningFolderID = folder.id
            }
            AppListRow(
                title: LS("Import Module"),
                subtitle: ".dylib",
                style: .link,
                trailing: .none,
                icon: (
                    systemImage: "plus",
                    background: AppColors.accent
                ),
                showsDivider: true
            ) {
                viewModel.importTargetFolder = folder
                viewModel.showImporter = true
            }
            AppListRow(
                title: LS("Rename Folder"),
                style: .plain,
                trailing: .none,
                icon: (
                    systemImage: "pencil",
                    background: AppColors.secondaryLabel
                ),
                showsDivider: true
            ) {
                renameText = folder.name
                renamingFolder = folder
            }
            AppListRow(
                title: LS("Delete Folder"),
                style: .danger,
                trailing: .none,
                icon: (
                    systemImage: "trash",
                    background: AppColors.danger
                )
            ) {
                viewModel.pendingDeleteFolder = folder
            }
        }
        sectionTitle(LS("Modules in Folder"))
        if folder.modules.isEmpty {
            AppEmptyState(
                title: LS("No Modules"),
                detail: LS("Import a .dylib module, or move one here from the global folder.")
            )
        } else {
            moduleCard(folder.modules)
        }
        AppFootnote(
            folder.isDisabled
                ? LS("This folder is disabled, so its modules do not load even into assigned apps.")
                : LS("These modules only load into apps assigned to this folder, in addition to global modules.")
        )
    }

    private func assignmentSummary(_ folder: ModuleFolder) -> String {
        let assigned = viewModel.assignedGuests(for: folder)
        if assigned.isEmpty {
            return LS("No apps assigned")
        }
        return assigned
            .map { $0.displayName ?? $0.id }
            .joined(separator: ", ")
    }

    // MARK: - 指定客人

    @ViewBuilder
    private func assignmentPage(_ folder: ModuleFolder) -> some View {
        let matching = viewModel.guests.filter {
            $0.isShared == folder.isShared
        }
        let otherLocation = viewModel.guests.filter {
            $0.isShared != folder.isShared
        }
        AppFootnote(
            LS("Select the apps this folder loads into. Each app can have one module folder; selecting an app switches it from its current folder. This is the same setting as Tweak Folder in an app's long-press settings.")
        )
        if matching.isEmpty {
            AppEmptyState(
                title: LS("No Apps"),
                detail: LS("Install a guest app first, then assign this folder to it.")
            )
            .padding(.top, 12)
        } else {
            AppGroupCard {
                ForEach(
                    Array(matching.enumerated()), id: \.element.id
                ) { index, guest in
                    AppListRow(
                        title: guest.displayName ?? guest.id,
                        subtitle: guestAssignmentSubtitle(
                            guest, folder: folder
                        ),
                        style: .plain,
                        trailing: .check(
                            guest.tweakFolder == folder.name
                        ),
                        showsDivider: index < matching.count - 1
                    ) {
                        Task {
                            await viewModel.toggleAssignment(
                                folder: folder, guest: guest
                            )
                        }
                    }
                }
            }
            .padding(.top, 12)
        }
        if !otherLocation.isEmpty {
            sectionTitle(
                folder.isShared
                    ? LS("Private Apps")
                    : LS("Shared Apps")
            )
            AppGroupCard {
                ForEach(
                    Array(otherLocation.enumerated()),
                    id: \.element.id
                ) { index, guest in
                    AppListRow(
                        title: guest.displayName ?? guest.id,
                        subtitle: guest.id,
                        style: .plain,
                        trailing: .none,
                        isDisabled: true,
                        showsDivider: index < otherLocation.count - 1
                    )
                }
            }
            AppFootnote(
                folder.isShared
                    ? LS("This is a shared folder, so it can only be assigned to shared apps. Create a private folder for private apps.")
                    : LS("This is a private folder, so it can only be assigned to private apps. Create a shared folder for shared apps.")
            )
        }
    }

    private func guestAssignmentSubtitle(
        _ guest: GuestAppRecord, folder: ModuleFolder
    ) -> String {
        if let current = guest.tweakFolder,
           current != folder.name {
            return String(
                format: String(localized: "%@ · Current folder: %@"),
                guest.id, current
            )
        }
        return guest.id
    }

    // MARK: - 模块列表

    private func moduleCard(_ entries: [ModuleEntry]) -> some View {
        AppGroupCard {
            ForEach(
                Array(entries.enumerated()), id: \.element.id
            ) { index, entry in
                moduleRow(entry)
                if index < entries.count - 1 {
                    Divider().padding(.leading, 14)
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
            moveMenu(entry)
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

    /// 移动菜单：移入同根文件夹 / 移回全局。无可移动
    /// 目标时不显示（全局模块且无同根文件夹）。
    @ViewBuilder
    private func moveMenu(_ entry: ModuleEntry) -> some View {
        let targets = viewModel.folders.filter {
            $0.isShared == entry.isShared
                && $0.name != entry.folderName
        }
        if entry.folderName != nil || !targets.isEmpty {
            Menu {
                if entry.folderName != nil {
                    Button {
                        Task {
                            await viewModel.moveModule(entry, to: nil)
                        }
                    } label: {
                        Label(
                            LS("Move to Global Folder"),
                            systemImage: "globe"
                        )
                    }
                }
                ForEach(targets, id: \.id) { folder in
                    Button {
                        Task {
                            await viewModel.moveModule(
                                entry, to: folder
                            )
                        }
                    } label: {
                        Label(
                            String(
                                format: String(localized: "Move to “%@”"),
                                folder.name
                            ),
                            systemImage: "folder"
                        )
                    }
                }
            } label: {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 15))
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(
                String(
                    format: String(localized: "Move %@"), entry.name
                )
            )
        }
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
                systemImage: entry.isSigned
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

import SwiftUI
import UIKit

// MARK: - ContainerManagementView（容器管理 sheet，P8-016）
//
// 入口：首页客人卡长按菜单「容器」。此前启动报无容器时
// 无处指定——本 sheet 列出该应用当前容器与全部容器
// （当前指定打勾），可新建容器并指定、切换指定到已有
// 容器、删除容器数据、打开私有容器数据文件夹。
// 对照 LC 原版长按菜单容器项：Containers 内联选择
// （多于 1 个才出现、打勾当前）+ 打开数据文件夹；本
// sheet 覆盖两者，且 0 / 1 个容器时同样可指定。
// 后端：ContainerService（create / list / delete /
// moveApp / storageSize）；moveApp 把应用 LCContainers
// 换成单目标，即「指定」语义。删除走 deleteData: true，
// 删当前容器后应用暂时无容器，确认文案明示、删后就近
// 反馈提醒重新指定。动作成功就近反馈、失败弹窗
// （srv 规则）。

/// 容器指定状态的纯判定（单测钉死）。
enum ContainerAssignment {

    /// 当前指定给该应用的容器 ID 集合（容器 appIdentifiers
    /// 含该 bundleID；LC 多容器时可多于一个，moveApp 后
    /// 收敛为单个）。
    static func currentContainerIDs(
        bundleID: String, containers: [ContainerInfo]
    ) -> Set<String> {
        Set(
            containers
                .filter { $0.appIdentifiers.contains(bundleID) }
                .map(\.id)
        )
    }

    /// 该容器是否已是唯一当前指定（点按无需再切换）。
    static func isSoleCurrent(
        containerID: String, bundleID: String,
        containers: [ContainerInfo]
    ) -> Bool {
        currentContainerIDs(bundleID: bundleID, containers: containers)
            == [containerID]
    }

    /// 私有容器数据文件夹的 Files 跳转 URL（LC 原版
    /// openDataFolder 同款 shareddocuments://）；共享容器
    /// 或标识含非法字符时返回 nil，不拼路径。
    static func dataFolderURL(
        container: ContainerInfo,
        paths: RuntimePaths = .standard
    ) -> URL? {
        guard !container.isShared,
              !container.id.isEmpty,
              container.id.allSatisfy({
                  $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
              }) else { return nil }
        let folder = paths.dataPath
            .appendingPathComponent(container.id, isDirectory: true)
        return URL(string: "shareddocuments://\(folder.path)")
    }
}

final class ContainerManagementViewModel: ObservableObject {
    /// 全部容器（后端按名称排序）。
    @Published var containers: [ContainerInfo] = []
    /// 容器占用字节数（查不到的容器不在表中，行内不显示）。
    @Published var storageSizes: [String: Int64] = [:]
    /// 首次 / 重新加载中。
    @Published var isLoading = false
    /// 动作（指定 / 新建 / 删除）进行中，防重复点按。
    @Published var isWorking = false
    /// 加载失败说明（就近错误态）；nil 表示未失败。
    @Published var loadError: String? = nil
    /// 动作失败说明（弹窗）；nil 表示未失败。
    @Published var actionError: String? = nil
    /// 动作成功就近反馈；nil 表示无。
    @Published var feedback: String? = nil
    /// 新建容器名称输入。
    @Published var newContainerName: String = ""
    /// 待确认删除数据的容器；nil 表示无确认框。
    @Published var pendingDelete: ContainerInfo? = nil

    let app: InstalledAppListItem
    private let containerService: (any ContainerService)?

    init(
        app: InstalledAppListItem,
        containerService: (any ContainerService)?
    ) {
        self.app = app
        self.containerService = containerService
    }

    /// 当前指定容器（可多于一个，见 ContainerAssignment）。
    var currentContainers: [ContainerInfo] {
        let ids = ContainerAssignment.currentContainerIDs(
            bundleID: app.id, containers: containers
        )
        return containers.filter { ids.contains($0.id) }
    }

    func isCurrent(_ container: ContainerInfo) -> Bool {
        container.appIdentifiers.contains(app.id)
    }

    func isSoleCurrent(_ container: ContainerInfo) -> Bool {
        ContainerAssignment.isSoleCurrent(
            containerID: container.id, bundleID: app.id,
            containers: containers
        )
    }

    /// 加载全部容器与占用大小。单个容器大小查询失败只
    /// 省略该行大小，不拖垮整表。
    @MainActor
    func load() async {
        guard let containerService else {
            let message = LS("container.sheet.unavailable")
            UnifiedLogger.shared.error(
                presentedMessage: message,
                context: "容器管理不可用",
                category: .runtime
            )
            loadError = message
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let listed = try await containerService.listContainers()
            containers = listed
            loadError = nil
            var sizes: [String: Int64] = [:]
            for container in listed {
                if let size = try? await containerService
                    .containerStorageSize(containerID: container.id) {
                    sizes[container.id] = size
                }
            }
            storageSizes = sizes
        } catch {
            UnifiedLogger.shared.error(error, context: "容器列表加载失败", category: .runtime)
            loadError = error.localizedDescription
        }
    }

    /// 切换指定到已有容器（moveApp 收敛为单目标）。
    @MainActor
    func assign(_ container: ContainerInfo) async {
        guard let containerService, !isWorking,
              !isSoleCurrent(container) else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await containerService.moveApp(
                bundleID: app.id, toContainer: container.id
            )
            feedback = LS("container.sheet.feedback.assigned")
                .replacingOccurrences(of: "%@", with: container.name)
            await load()
        } catch {
            UnifiedLogger.shared.error(error, context: "容器操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
        }
    }

    /// 新建容器并立即指定给该应用。指定失败时新容器
    /// 仍留在全部列表中可手动指定，不假装成功。
    @MainActor
    func createAndAssign() async {
        guard let containerService, !isWorking else { return }
        let name = newContainerName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            feedback = LS("container.sheet.feedback.name.empty")
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let created = try await containerService
                .createContainer(name: name)
            try await containerService.moveApp(
                bundleID: app.id, toContainer: created.id
            )
            newContainerName = ""
            feedback = LS("container.sheet.feedback.created")
                .replacingOccurrences(of: "%@", with: created.name)
            await load()
        } catch {
            UnifiedLogger.shared.error(error, context: "容器操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
            await load()
        }
    }

    /// 删除容器数据（deleteData: true）。删的是当前容器
    /// 时应用暂时无容器，反馈中明示需重新指定。
    @MainActor
    func deleteData(_ container: ContainerInfo) async {
        guard let containerService, !isWorking else { return }
        let wasCurrent = isCurrent(container)
        isWorking = true
        defer { isWorking = false }
        do {
            try await containerService.deleteContainer(
                containerID: container.id, deleteData: true
            )
            var message = LS("container.sheet.feedback.deleted")
                .replacingOccurrences(of: "%@", with: container.name)
            if wasCurrent {
                message += " " + LS("container.sheet.none.current")
            }
            feedback = message
            await load()
        } catch {
            UnifiedLogger.shared.error(error, context: "容器操作失败（\(app.id)）", category: .runtime)
            actionError = error.localizedDescription
        }
    }
}

struct ContainerManagementView: View {
    @StateObject private var viewModel: ContainerManagementViewModel
    @Environment(\.dismiss) private var dismiss

    init(
        app: InstalledAppListItem,
        containerService: (any ContainerService)?
    ) {
        _viewModel = StateObject(wrappedValue: ContainerManagementViewModel(
            app: app, containerService: containerService
        ))
    }

    var body: some View {
        NavigationStack {
            List {
                if let feedback = viewModel.feedback {
                    Section {
                        Label(feedback, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(AppColors.success)
                    }
                }
                currentSection
                allSection
                createSection
            }
            .navigationTitle(LS("container.sheet.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LS("common.close")) { dismiss() }
                }
            }
            .task { await viewModel.load() }
            .confirmationDialog(
                LS("container.sheet.delete.confirm.title"),
                isPresented: Binding(
                    get: { viewModel.pendingDelete != nil },
                    set: { if !$0 { viewModel.pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let container = viewModel.pendingDelete {
                    Button(
                        LS("container.sheet.delete.data"),
                        role: .destructive
                    ) {
                        viewModel.pendingDelete = nil
                        Task { await viewModel.deleteData(container) }
                    }
                }
                Button(LS("common.cancel"), role: .cancel) {
                    viewModel.pendingDelete = nil
                }
            } message: {
                if let container = viewModel.pendingDelete {
                    Text(deleteConfirmMessage(for: container))
                }
            }
            .appAlert(
                title: LS("home.action.failed.title"),
                isPresented: Binding(
                    get: { viewModel.actionError != nil },
                    set: { if !$0 { viewModel.actionError = nil } }
                ),
                message: viewModel.actionError
            )
        }
    }

    private func deleteConfirmMessage(
        for container: ContainerInfo
    ) -> String {
        var message = LS("container.sheet.delete.confirm.message")
            .replacingOccurrences(of: "%@", with: container.name)
        if viewModel.isCurrent(container) {
            message += " " + LS("container.sheet.delete.current.warning")
        }
        return message
    }

    // MARK: - 当前容器

    @ViewBuilder
    private var currentSection: some View {
        Section {
            if viewModel.isLoading && viewModel.containers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(viewModel.app.name)
                        .foregroundStyle(AppColors.secondaryLabel)
                }
            } else if let loadError = viewModel.loadError {
                AppErrorView(
                    title: LS("common.load.failed.title"),
                    detail: loadError
                )
            } else if viewModel.currentContainers.isEmpty {
                Text(LS("container.sheet.none.current"))
                    .foregroundStyle(AppColors.secondaryLabel)
            } else {
                ForEach(viewModel.currentContainers) { container in
                    containerRow(container)
                }
            }
        } header: {
            Text(LS("container.sheet.current.section"))
        } footer: {
            Text(viewModel.app.name)
        }
    }

    // MARK: - 全部容器（点按切换指定）

    @ViewBuilder
    private var allSection: some View {
        Section {
            if viewModel.containers.isEmpty && !viewModel.isLoading {
                Text(LS("container.sheet.empty"))
                    .foregroundStyle(AppColors.secondaryLabel)
            } else {
                ForEach(viewModel.containers) { container in
                    containerRow(container)
                }
            }
        } header: {
            Text(LS("container.sheet.all.section"))
        }
    }

    private func containerRow(_ container: ContainerInfo) -> some View {
        Button {
            Task { await viewModel.assign(container) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(container.name)
                        .foregroundStyle(AppColors.label)
                    Text(containerSubtitle(container))
                        .font(AppFont.small())
                        .foregroundStyle(AppColors.secondaryLabel)
                }
                Spacer()
                if viewModel.isCurrent(container) {
                    Label(
                        LS("container.sheet.current.badge"),
                        systemImage: "checkmark"
                    )
                    .font(AppFont.small())
                    .foregroundStyle(AppColors.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isWorking || viewModel.isSoleCurrent(container))
        .contextMenu {
            if !viewModel.isSoleCurrent(container) {
                Button {
                    Task { await viewModel.assign(container) }
                } label: {
                    Label(
                        LS("container.sheet.assign"),
                        systemImage: "checkmark.circle"
                    )
                }
            }
            if let url = ContainerAssignment.dataFolderURL(
                container: container
            ) {
                Button {
                    Task { await UIApplication.shared.open(url) }
                } label: {
                    Label(
                        LS("container.sheet.open.data.folder"),
                        systemImage: "folder"
                    )
                }
            }
            Button(role: .destructive) {
                viewModel.pendingDelete = container
            } label: {
                Label(
                    LS("container.sheet.delete.data"),
                    systemImage: "trash"
                )
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                viewModel.pendingDelete = container
            } label: {
                Label(
                    LS("container.sheet.delete.data"),
                    systemImage: "trash"
                )
            }
        }
    }

    private func containerSubtitle(_ container: ContainerInfo) -> String {
        var parts = [
            LS(container.isShared
                ? "container.sheet.shared"
                : "container.sheet.private"),
            LS("container.sheet.apps.count").replacingOccurrences(
                of: "%lld", with: "\(container.appIdentifiers.count)"
            ),
        ]
        if let size = viewModel.storageSizes[container.id] {
            parts.append(
                ByteCountFormatter.string(
                    fromByteCount: size, countStyle: .file
                )
            )
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 新建并指定

    private var createSection: some View {
        Section {
            TextField(
                LS("container.sheet.create.placeholder"),
                text: $viewModel.newContainerName
            )
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            Button {
                Task { await viewModel.createAndAssign() }
            } label: {
                if viewModel.isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(LS("container.sheet.create.assign"))
                    }
                } else {
                    Label(
                        LS("container.sheet.create.assign"),
                        systemImage: "plus.circle"
                    )
                }
            }
            .disabled(viewModel.isWorking)
        } header: {
            Text(LS("container.sheet.create.section"))
        }
    }
}

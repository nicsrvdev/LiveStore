// SourceManagerViewModel.swift — LiveStore Phase 7 Wave 4b（P1）
//
// 源管理 UI 状态层：SourcesView / SourceDetailView 经
// environmentObject 读取本 ViewModel（协调者在
// ContentRootView 注入，见交付报告接线清单）；MyApps「更新」
// 分区读 `sideloadedUpdates`（仅侧载条目）+
// `installUpdate(_:)`，源页 / 首页客人箭头读全量 `updates`。
//
// 更新区（MyApps / 源页底部）只读 `sideloadedUpdates`，
// 客人更新只经首页箭头 / 源详情徽章呈现。
// 选择需求暴露：源内安装判定为 needsChoice 时
// `pendingInstallChoice` 非空，UI 呈现 InstallTargetChoiceView，
// 选定调 `resolveInstallChoice(target:)`、取消调
// `cancelInstallChoice()`。错误一律进 `errorMessage` 诚实展示。

import Combine
import Foundation

@MainActor
public final class SourceManagerViewModel: ObservableObject {

    public let store: SourceManagerStoreImpl
    private let logger: UnifiedLogger
    private var cancellables: Set<AnyCancellable> = []

    /// 进行中的动作标识（刷新/添加/安装），UI 禁用重复触发。
    @Published public private(set) var busyAction: String?
    /// 最近一次动作的诚实错误文案（UI 弹窗展示后清空）。
    @Published public var errorMessage: String?
    /// 待用户选择安装目标的源内安装（D-11 needsChoice）。
    @Published public private(set) var pendingInstallChoice: PendingSourceInstall?
    /// 正在安装的应用 Bundle ID 集合（源行进度态）。
    @Published public private(set) var installingBundleIdentifiers: Set<String> = []
    /// 启动自动检查是否已触发（每进程一次）。
    private var didStartLaunchUpdateCheck = false
    /// 是否进过后台（回前台自动检查只认后台回来，
    /// 不认控制中心等 inactive 往返）。
    private var wasBackgrounded = false

    public init(store: SourceManagerStoreImpl, logger: UnifiedLogger = .shared) {
        self.store = store
        self.logger = logger
        store.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        if let loadError = store.loadError {
            // 已在 SourceManagerStoreImpl 记录，此处只呈现。
            errorMessage = loadError
        }
    }

    public var sources: [SourceRow] { store.snapshot.sources }
    public var records: [SourceRecord] { store.records }
    /// 全部可用更新（客人 + 侧载；首页客人箭头与源
    /// 详情徽章数据，更新区不直接读全量）。
    public var updates: [SourceAppUpdate] { store.updates }
    /// 更新区数据（MyApps / 源页底部共用）：仅侧载
    /// 安装的应用更新，客人应用更新不进更新区。
    public var sideloadedUpdates: [SourceAppUpdate] {
        SourceUpdateDetector.sideloadedUpdates(from: store.updates)
    }
    public var isBusy: Bool { busyAction != nil }

    public func record(sourceID: String) -> SourceRecord? {
        store.records.first { $0.id == sourceID }
    }

    /// 源内单个应用（应用详情页实时取行；源刷新或应用被
    /// 源移除后返回最新行 / nil，详情页据此诚实空态）。
    public func app(sourceID: String, bundleIdentifier: String) -> SourceApp? {
        record(sourceID: sourceID)?.apps.first {
            $0.bundleIdentifier == bundleIdentifier
        }
    }

    /// 该应用是否正在安装（源行 / 详情页进度态共用判定）。
    public func isInstalling(bundleIdentifier: String) -> Bool {
        installingBundleIdentifiers.contains(bundleIdentifier)
    }

    /// 更新查询透传：首页客人卡传 `target: .guest` 只认
    /// 容器内更新；源详情不传，按源 ID 查任一目标。
    public func update(
        forBundleIdentifier bundleIdentifier: String,
        target: InstallationTarget? = nil
    ) -> SourceAppUpdate? {
        store.update(forBundleIdentifier: bundleIdentifier, target: target)
    }

    // MARK: - 动作

    /// 首次进入源页：重算更新徽章（不联网，读缓存+已装版本）。
    public func onAppear() {
        Task { await store.recomputeUpdates() }
    }

    public func refreshAll() {
        run("refreshAll") { try await self.store.refreshSources() }
    }

    public func refresh(sourceID: String) {
        run("refresh:\(sourceID)") {
            try await self.store.refreshSource(sourceID: sourceID)
        }
    }

    public func checkForUpdates() {
        run("checkForUpdates") { try await self.store.checkForUpdates() }
    }

    // MARK: - 自动更新检查（srv 2026-12-10）

    /// 启动自动查一次更新（根视图 .task 调用，每进程
    /// 一次；重复调用不重查）。结果进共享 `updates`，
    /// 源页列表与首页客人箭头同源。失败只记日志，
    /// 不弹窗打扰（官方源 404 等单源失败记在源行）。
    public func startAutomaticUpdateChecks(now: Date = Date()) {
        guard !didStartLaunchUpdateCheck else { return }
        didStartLaunchUpdateCheck = true
        runAutomaticCheck(trigger: .launch, now: now)
    }

    /// 进后台标记（根视图 scenePhase 调用）。
    public func handleAppBackground() {
        wasBackgrounded = true
    }

    /// 回前台：曾进后台且距上次检查 ≥12 小时才再查
    /// （节流判定见 SourceUpdateCheckPolicy，上次检查
    /// 时间持久化在 Configuration，重启保留）。
    public func handleAppForeground(now: Date = Date()) {
        guard wasBackgrounded else { return }
        wasBackgrounded = false
        runAutomaticCheck(trigger: .foreground, now: now)
    }

    private func runAutomaticCheck(
        trigger: SourceUpdateCheckTrigger,
        now: Date
    ) {
        guard SourceUpdateCheckPolicy.shouldCheck(
            trigger: trigger,
            lastCheckAt: store.lastUpdateCheckAt,
            now: now
        ) else { return }
        // 已有源动作在跑（手动刷新全部等）时不并发刷新：
        // 该动作本身即一次检查并写入检查时间。
        guard busyAction == nil else { return }
        busyAction = "checkForUpdates"
        Task {
            defer { busyAction = nil }
            do {
                try await store.checkForUpdates()
            } catch {
                // 自动检查失败不打扰：只记日志，不写
                // errorMessage；更新列表已按旧缓存重算。
                logger.error(
                    error,
                    context: "自动检查软件源更新失败",
                    category: .network
                )
            }
        }
    }

    /// 添加源：校验输入 → fetch/parse/去重（Store 内）。
    /// - Returns: 是否添加成功（UI 据此关 sheet）。
    @discardableResult
    public func addSource(input: String) async -> Bool {
        guard let url = SourceIdentifier.parseUserInput(input) else {
            let message = LS("sources.add.invalid")
            logger.warning(
                presentedMessage: message,
                context: "添加源失败",
                category: .network
            )
            errorMessage = message
            return false
        }
        busyAction = "addSource"
        defer { busyAction = nil }
        do {
            try await store.addSource(url: url)
            return true
        } catch {
            present(error)
            return false
        }
    }

    public func removeSource(sourceID: String) {
        run("remove:\(sourceID)") {
            try await self.store.removeSource(sourceID: sourceID)
        }
    }

    /// 源内安装：D-11 直达则直接装；需要选择则置
    /// pendingInstallChoice 等 UI sheet 回调。
    public func install(
        app: SourceApp,
        sourceID: String,
        forcedTarget: InstallationTarget? = nil
    ) {
        guard !installingBundleIdentifiers.contains(app.bundleIdentifier) else { return }
        installingBundleIdentifiers.insert(app.bundleIdentifier)
        Task {
            defer { installingBundleIdentifiers.remove(app.bundleIdentifier) }
            do {
                if let pending = try await store.beginInstall(
                    app: app, sourceID: sourceID,
                    forcedTarget: forcedTarget
                ) {
                    pendingInstallChoice = pending
                }
            } catch {
                present(error)
            }
        }
    }

    /// 更新行一键更新（侧载页 / 源页 / 首页箭头共用）：
    /// 直达已装目标覆盖（客人→容器、侧载→侧载），
    /// 不弹选择安装位置（srv 2026-12-11）；目标未知才
    /// 回退 D-11 判定。
    public func installUpdate(_ update: SourceAppUpdate) {
        guard let record = record(sourceID: update.sourceID),
              let app = record.apps.first(where: {
                  $0.bundleIdentifier == update.bundleIdentifier
              })
        else {
            let message = LS("sources.update.sourceMissing")
            logger.warning(
                presentedMessage: message,
                context: "源内更新失败",
                category: .network
            )
            errorMessage = message
            return
        }
        install(
            app: app, sourceID: update.sourceID,
            forcedTarget: update.installedTarget
        )
    }

    /// 选择 sheet 选定目标。
    public func resolveInstallChoice(target: InstallationTarget) {
        guard let pending = pendingInstallChoice else { return }
        pendingInstallChoice = nil
        installingBundleIdentifiers.insert(pending.bundleIdentifier)
        Task {
            defer { installingBundleIdentifiers.remove(pending.bundleIdentifier) }
            do {
                try await store.install(pending, target: target)
            } catch {
                present(error)
            }
        }
    }

    /// 选择 sheet 取消：放弃，不安装。
    public func cancelInstallChoice() {
        guard let pending = pendingInstallChoice else { return }
        pendingInstallChoice = nil
        store.cancelPendingInstall(pending)
    }

    // MARK: - 内部

    private func run(_ action: String, _ work: @escaping () async throws -> Void) {
        guard busyAction == nil else { return }
        busyAction = action
        Task {
            defer { busyAction = nil }
            do {
                try await work()
            } catch {
                present(error)
            }
        }
    }

    /// 弹窗错误的统一出口：记 error 日志（含域/码）后呈现
    /// （P8-023；源刷新 / 添加 / 安装此前只弹窗不记日志）。
    /// 源内安装的管线失败已在 InstallationServiceImpl 记录，
    /// 此处记录的是源层呈现的同一错误上下文——两条分别对应
    /// 安装管线与源动作，不合并。
    private func present(_ error: Error) {
        logger.error(error, context: "源操作失败", category: .network)
        errorMessage = Self.message(for: error)
    }

    private static func message(for error: Error) -> String {
        (error as? AppError)?.message ?? error.localizedDescription
    }
}

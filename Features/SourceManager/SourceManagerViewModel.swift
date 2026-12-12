// SourceManagerViewModel.swift
//
// 源管理 UI 状态层：SourcesView / SourceDetailView 经
// environmentObject 读取本 ViewModel（协调者在
// ContentRootView 注入，见交付报告接线清单）；MyApps「更新」
// 分区读 `sideloadedUpdates`（仅侧载条目）+
// `installUpdate(_:)`，源页 / 首页客人箭头读全量 `updates`。
//
// 更新区（MyApps / 源页底部）只读 `sideloadedUpdates`，
// 客人更新只经首页箭头 / 源详情徽章呈现。
// 源内安装固定分流（P8-050）：首次安装恒直达侧载，更新直达
// 原安装目标覆盖，不弹选择。错误一律进 `errorMessage` 诚实展示。

import Combine
import Foundation

@MainActor
public final class SourceManagerViewModel: ObservableObject {

    public let store: SourceManagerStoreImpl
    private let logger: UnifiedLogger
    /// 已装应用打开器（P8-061）：客人走舞台、侧载走系统
    /// workspace 桥接；nil 时打开动作诚实报错，不静默
    /// 无事发生。生产由容器注入真实现，测试注入假 opener。
    private let appOpener: (any InstalledAppOpener)?
    private var cancellables: Set<AnyCancellable> = []

    /// 进行中的动作标识（刷新/添加/安装），UI 禁用重复触发。
    @Published public private(set) var busyAction: String?
    /// 最近一次动作的诚实错误文案（UI 弹窗展示后清空）。
    @Published public var errorMessage: String?
    /// 正在安装的应用 Bundle ID 集合（源行进度态）。
    @Published public private(set) var installingBundleIdentifiers: Set<String> = []
    /// 正在等装机槽的应用 Bundle ID 集合（P8-050 队列标签）：
    /// 在其中的源行显示「排队中」而非「正在安装…」；由容器
    /// 接线安装服务的排队变化回调写回。
    @Published public private(set) var queuedBundleIdentifiers: Set<String> = []
    /// 启动自动检查是否已触发（每进程一次）。
    private var didStartLaunchUpdateCheck = false
    /// 是否进过后台（回前台自动检查只认后台回来，
    /// 不认控制中心等 inactive 往返）。
    private var wasBackgrounded = false

    public init(
        store: SourceManagerStoreImpl,
        logger: UnifiedLogger = .shared,
        appOpener: (any InstalledAppOpener)? = nil
    ) {
        self.store = store
        self.logger = logger
        self.appOpener = appOpener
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

    /// 源行五态（P8-061，UI 按此选按钮：排队中 / 正在安装… /
    /// 更新 / 打开 / 获取）。优先级：排队 > 安装中 > 更新 >
    /// 已装 > 未装；已装与更新判定复用 Store 的更新检测与
    /// 已装记录匹配，不另写判定。
    public func rowState(forBundleIdentifier bundleIdentifier: String) -> SourceRowState {
        SourceRowStateResolver.resolve(
            installed: store.installedVersion(forBundleIdentifier: bundleIdentifier),
            update: update(forBundleIdentifier: bundleIdentifier),
            installing: isInstalling(bundleIdentifier: bundleIdentifier),
            queued: queuedBundleIdentifiers.contains(bundleIdentifier)
        )
    }

    /// 打开已装应用（P8-061，源行 / 详情页「打开」按钮共用）：
    /// 按已装记录的 target 分流——客人走舞台，侧载走系统
    /// workspace 桥接；打开一律用已装记录的 bundleIdentifier
    /// （侧载为重签后的真实 ID），不用源里的原始 ID。
    /// 失败走现有 `present(error)` → `errorMessage` 弹窗，
    /// 诚实报错。未装 / opener 未接线时同样诚实报错，
    /// 不静默无事发生。
    public func openInstalledApp(bundleIdentifier: String) {
        guard let record = store.installedVersion(forBundleIdentifier: bundleIdentifier) else {
            logger.warning(
                presentedMessage: LocalizedText.string(
                    "sources.detail.open.failed", bundleIdentifier
                ),
                context: "打开已装应用失败：无已装记录",
                category: .network
            )
            present(
                AppError.runtime(
                    reason: LocalizedText.string(
                        "sources.detail.open.failed", bundleIdentifier
                    )
                )
            )
            return
        }
        guard let appOpener else {
            logger.warning(
                presentedMessage: LocalizedText.string(
                    "sources.detail.open.failed", bundleIdentifier
                ),
                context: "打开已装应用失败：打开器未接线",
                category: .network
            )
            present(
                AppError.runtime(
                    reason: LocalizedText.string(
                        "sources.detail.open.failed", bundleIdentifier
                    )
                )
            )
            return
        }
        // 目标未知时按 ID 形态推断：已装 ID 与源原始 ID 精确
        // 相等即客人版（重签 ID 恒带团队后缀，不相等），
        // 否则按侧载版走系统打开。
        let target = record.target ?? (
            record.bundleIdentifier.lowercased()
                == bundleIdentifier.lowercased()
                ? .guest : .sideloaded
        )
        let installedBundleIdentifier = record.bundleIdentifier
        Task {
            do {
                try await appOpener.openApp(
                    bundleIdentifier: installedBundleIdentifier,
                    target: target
                )
            } catch {
                present(error)
            }
        }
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

    /// 侧载门控（P8-050）：源页获取按钮用——健康红或免费
    /// 帐户活动侧载满 3 个时锁住首次安装（更新不受限）。
    public func sideloadGate(
        healthVerdict: HealthVerdict,
        autoLoopbackRelaxed: Bool = false
    ) async -> SideloadGate {
        await store.sideloadGate(
            healthVerdict: healthVerdict,
            autoLoopbackRelaxed: autoLoopbackRelaxed
        )
    }

    /// 源内安装：首次安装目标由入口决定（P8-066：容器入口
    /// forcedTarget .guest，侧载入口不传恒直达侧载），更新
    /// 直达原安装目标覆盖；侧载门控在侧载入口获取按钮上。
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
                try await store.beginInstall(
                    app: app, sourceID: sourceID,
                    forcedTarget: forcedTarget
                )
            } catch {
                present(error)
            }
        }
    }

    /// 更新行一键更新（侧载页 / 源页 / 首页箭头共用）：
    /// 直达已装目标覆盖（客人→容器、侧载→侧载），
    /// 不弹选择安装位置（srv 2026-12-11）；目标未知时
    /// 按首次安装走（恒直达侧载）。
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

    /// 容器接线用：安装服务排队集合变化时写回（@MainActor）。
    public func updateQueuedBundleIdentifiers(_ queued: Set<String>) {
        queuedBundleIdentifiers = queued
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

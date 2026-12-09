// RuntimeManagerStoreImpl.swift — LiveStore Phase 3 Wave 8
//
// RuntimeManagerStore 的真实实现：把 Store 动作委托给 Phase 3 的
// Runtime / Multitask / JIT 服务，动作成功后刷新快照。
//
// - 快照只从服务层重读（`RuntimeService.listGuests` 的运行状态、
//   `MultitaskService.windowMode` / `isMultitasking`），不维护第二份
//   Guest 状态副本。
// - `handleLaunchEntry` 是启动时的 `selected` 入口分支（见
//   `Runtime/GuestLaunchEntry.swift`）：无记录时静默跳过；记录过期或
//   启动失败时把可见错误写进 `AppState.lastLaunchError` 并清除记录，
//   避免下次启动再次尝试同一条记录而陷入启动循环。
// - 启动成功时保留 `selected` 记录（base 行为：跨重启动的 Guest 由
//   该记录驱动；`LiveContainer/LCBootstrap.m:750-755`）。
// - Wave L（L1）后经典启动是真实的：`launchGuest` 经
//   `LCSharedUtils.launchToGuestAppWithClassicMode` 重启动进程，C 入口
//   在下次启动时跑访客；访客启动失败时 C 入口把错误写进 `error` 键，
//   本入口分支在处理 `selected` 记录前先把它读出来写进
//   `AppState.lastLaunchError` 并清除。

import Combine
import Foundation

/// 运行时管理 Store 的真实实现。
@MainActor
public final class RuntimeManagerStoreImpl: RuntimeManagerStore {

    @Published public var snapshot: RuntimeManagerSnapshot

    private let runtimeService: any RuntimeService
    private let multitaskService: any MultitaskService
    private let jitService: any JITService
    private let launchEntry: GuestLaunchEntry
    private let paths: RuntimePaths
    private let appState: AppState
    private let logger: UnifiedLogger

    /// - Parameters:
    ///   - runtimeService: Guest 启动/退出/列表服务。
    ///   - multitaskService: 多任务窗口模式服务。
    ///   - jitService: JIT 启用服务。
    ///   - launchEntry: `selected` 交接键（默认标准路径；测试注入）。
    ///   - paths: 运行时文件系统路径（默认标准路径；测试注入）。
    ///   - appState: 全局 UI 状态（入口分支的可见错误写在这里）。
    public init(
        runtimeService: any RuntimeService,
        multitaskService: any MultitaskService,
        jitService: any JITService,
        launchEntry: GuestLaunchEntry? = nil,
        paths: RuntimePaths = .standard,
        appState: AppState,
        logger: UnifiedLogger = .shared
    ) {
        self.runtimeService = runtimeService
        self.multitaskService = multitaskService
        self.jitService = jitService
        self.paths = paths
        self.launchEntry = launchEntry ?? GuestLaunchEntry(paths: paths)
        self.appState = appState
        self.logger = logger
        self.snapshot = RuntimeManagerSnapshot()
    }

    /// 从服务层重读快照。列表失败时保留上一次的 Guest 列表（不把
    /// 快照清成空列表伪装成“没有应用”）。
    public func refresh() async {
        if let guests = try? await runtimeService.listGuests() {
            snapshot.guestApps = guests
        }
        snapshot.windowMode = await multitaskService.windowMode
        snapshot.isMultitasking = await multitaskService.isMultitasking()
    }

    public func launchGuest(bundleID: String) async throws {
        try await runtimeService.launchGuest(bundleID: bundleID)
        await refresh()
    }

    public func terminateGuest(bundleID: String) async throws {
        try await runtimeService.terminateGuest(bundleID: bundleID)
        await refresh()
    }

    public func setWindowMode(_ mode: MultitaskWindowMode) async throws {
        try await multitaskService.setWindowMode(mode)
        await refresh()
    }

    public func enableJIT(bundleID: String, tool: JITTool) async throws {
        try await jitService.enableJIT(bundleID: bundleID, tool: tool)
    }

    public func handleLaunchEntry() async {
        // A launch failure recorded by the C entry point before the UI
        // started (Wave L, L1): surface it and clear it, then continue
        // with the selection as usual.
        if let launchError = launchEntry.readLaunchError() {
            // ObjC 启动核心（LCBootstrap invokeAppMain 的
            // appError / 异常）经 UserDefaults `error` 键中转到
            // 此处：弹窗的同时落 error 日志（P8-023 最小侵入
            // 方案——ObjC 侧不改，Swift 侧在既有中转出口记录；
            // 此前只弹窗、错误日志页看不到启动失败原因）。
            logger.error(
                presentedMessage: launchError,
                context: "客人启动失败（启动核心）",
                category: .runtime
            )
            appState.lastLaunchError = launchError
            launchEntry.clearLaunchError()
        }
        guard let selectedPath = launchEntry.selectedRelativePath else {
            return
        }
        guard let record = GuestAppRecord.scanAll(paths: paths)
            .first(where: { $0.relativeBundlePath == selectedPath })
        else {
            let message = String(
                format: NSLocalizedString("runtime.launchEntry.stale", comment: ""),
                selectedPath
            )
            logger.error(
                presentedMessage: message,
                context: "客人启动失败（启动记录过期）",
                category: .runtime
            )
            appState.lastLaunchError = message
            launchEntry.clear()
            await refresh()
            return
        }
        do {
            try await runtimeService.launchGuest(bundleID: record.id)
        } catch {
            // launchGuest 已在 RuntimeServiceImpl 记 error 日志，
            // 此处只呈现，不重复记录（P8-023）。
            appState.lastLaunchError = error.localizedDescription
            launchEntry.clear()
        }
        await refresh()
    }
}

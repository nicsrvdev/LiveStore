// LoopbackConfigViewModel.swift — LiveStore Phase 4 网络实现
//
// 回环配置页的 ViewModel（最小可用配置入口，P1-2）：自动发现
// 开关/结果（srv 2026-12-10，默认开启，置于自定义上方）+ 自定义
// 回环地址/端口手动覆盖 + 就绪探针结果显示 + 配对文件导入/删除
//（Phase 7 Wave 1a）+ 错误文案。
//
// - 由 `DependencyContainer` 持有，经 `.environmentObject` 注入视图；
//   UI 文件只认本类型，不直接认 `NetworkCenterStore`（接口层约束）。
// - 可编辑的 host / port 是字符串，保存时解析并经 Store 校验；
//   校验失败把错误文案留在本层，不改已生效的端点。
// - 探针结果只读 Store 快照（`isLoopbackReady` / `networkStatus` /
//   `pairingStatus`），不另维护状态副本。
//
// 状态：Implemented（未真机验收）。

import Combine
import Foundation

/// 回环页动作标识（P8-013）：行内 spinner 与就近状态按此区分
/// 保存 / 检测 / 配对导入 / 配对删除，不再只有页底错误文案。
public enum LoopbackActionID: String, Equatable, Sendable {
    case saveEndpoint
    case probe
    case pairingImport
    case pairingDelete
    /// 自动发现开关 / 重新发现（回环页自动发现卡片就近反馈）。
    case autoDiscovery
}

/// 回环页最近一次动作的完成 / 失败反馈（就近显示用）。
public struct LoopbackActionFeedback: Equatable, Sendable {
    public var id: LoopbackActionID
    public var message: String
    public var isError: Bool
    public init(id: LoopbackActionID, message: String, isError: Bool = false) {
        self.id = id
        self.message = message
        self.isError = isError
    }
}

/// 回环配置页的 ViewModel。
@MainActor
public final class LoopbackConfigViewModel: ObservableObject {

    /// 可编辑的回环地址。
    @Published public var endpointHost: String
    /// 可编辑的回环端口（字符串，保存时解析）。
    @Published public var endpointPort: String
    /// 最近一次探针是否就绪（nil 表示尚未探针）。
    @Published public private(set) var isLoopbackReady: Bool?
    /// 最近一次探针的说明（就绪/不可达/状态）。
    @Published public private(set) var probeDetail: String?
    /// 最近一次操作的错误文案（工具通用措辞，不点具体回环工具名）。
    @Published public private(set) var errorMessage: String?
    /// 是否正在探针。
    @Published public private(set) var isProbing = false
    /// 是否已有已存配对文件（读 Store 快照，导入/删除后同步）。
    @Published public private(set) var hasPairingFile: Bool
    /// 配对文件是否已应用到 core（P8-011 三态展示）。
    @Published public private(set) var isPairingFileApplied: Bool
    /// 是否显示配对文件导入选择器（视图 fileImporter 绑定）。
    @Published public var showPairingFileImporter = false
    /// 是否正在导入/删除配对文件。
    @Published public private(set) var isPairingFileBusy = false
    /// 自动发现是否开启（默认开启；保存自定义后关闭）。
    @Published public private(set) var isAutoDiscoveryEnabled: Bool
    /// 最近一次自动发现状态（发现中 / 已发现 / 未发现 / 失败）。
    @Published public private(set) var discoveryState: LoopbackDiscoveryState
    /// 正在执行的动作（行内 spinner 用，P8-013）。
    @Published public private(set) var busyActionID: LoopbackActionID?
    /// 最近一次动作的完成 / 失败反馈（卡片旁就近显示，P8-013）。
    @Published public private(set) var actionFeedback: LoopbackActionFeedback?

    private let store: any NetworkCenterStore
    /// 探针进行中又来请求（P8-017 自动重检/手动连点）：
    /// 合并为一次补跑，不并发、不丢最后一次。
    private var hasPendingProbe = false
    /// 待补跑是否需要就近反馈（手动请求才报，自动静默）。
    private var pendingProbeAnnounces = false

    /// - Parameter store: 网络中心 Store（快照与端点更新由此走）。
    public init(store: any NetworkCenterStore) {
        self.store = store
        // 可编辑字段是自定义（手动覆盖）值，不是发现到的生效
        // 端点——自动发现不覆盖用户填的自定义地址/端口。
        self.endpointHost = store.snapshot.customLoopbackEndpoint.host
        self.endpointPort = String(store.snapshot.customLoopbackEndpoint.port)
        self.hasPairingFile = store.snapshot.hasPairingFile
        self.isPairingFileApplied = store.snapshot.isPairingFileApplied
        self.isAutoDiscoveryEnabled = store.snapshot.isAutoDiscoveryEnabled
        self.discoveryState = store.snapshot.loopbackDiscoveryState
    }

    /// 从 Store 快照同步可编辑字段（保存成功 / 外部改动后调用）。
    public func syncFromStore() {
        endpointHost = store.snapshot.customLoopbackEndpoint.host
        endpointPort = String(store.snapshot.customLoopbackEndpoint.port)
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
        isAutoDiscoveryEnabled = store.snapshot.isAutoDiscoveryEnabled
        discoveryState = store.snapshot.loopbackDiscoveryState
    }

    /// 是否正在自动发现（开关行 / 重新发现行 spinner 用）。
    public var isDiscovering: Bool { discoveryState == .discovering }

    /// 自动发现结果文案（卡片内就近显示：发现中 / 已发现端点
    /// 及就绪判定 / 未发现 / 失败 / 已关闭）。
    public var discoveryDetail: String {
        switch discoveryState {
        case .disabled:
            return LocalizedText.string("loopback.auto.disabled")
        case .idle:
            return LocalizedText.string("loopback.auto.idle")
        case .discovering:
            return LocalizedText.string("loopback.auto.discovering")
        case .found(let endpoint, let probe):
            let host = endpoint.host
            let port = String(endpoint.port)
            switch probe {
            case .reachable:
                return LocalizedText.string(
                    "loopback.auto.found.ready", host, port)
            case .refused:
                return LocalizedText.string(
                    "loopback.auto.found.notListening", host, port)
            case .unreachable:
                return LocalizedText.string(
                    "loopback.auto.found.unreachable", host, port)
            }
        case .notFound:
            return LocalizedText.string("loopback.auto.notFound")
        case .failed(let message):
            return LocalizedText.string("loopback.auto.failed", message)
        }
    }

    /// 页面出现：自动发现开启时运行一次发现（默认开启，
    /// srv 2026-12-10），关闭时走原有探针刷新状态。
    public func onAppear() async {
        if isAutoDiscoveryEnabled {
            await discover(announce: false)
        } else {
            await probe(announce: false)
        }
    }

    /// 开关自动发现：持久化后就近反馈；开启随即运行发现并
    /// 显示结果，关闭回落自定义端点并刷新探针状态。
    public func setAutoDiscoveryEnabled(_ enabled: Bool) async {
        guard busyActionID == nil, enabled != isAutoDiscoveryEnabled else {
            return
        }
        busyActionID = .autoDiscovery
        actionFeedback = nil
        await store.setAutoDiscoveryEnabled(enabled)
        syncFromStore()
        if enabled {
            busyActionID = nil
            await discover(announce: true)
        } else {
            busyActionID = nil
            report(
                .autoDiscovery,
                LocalizedText.string("loopback.auto.disabled")
            )
            await probe(announce: false)
        }
    }

    /// 重新发现（手动）/ 页面自动发现：结果写进发现状态行；
    /// 手动触发另在卡片旁就近报完成 / 未发现 / 失败。
    public func discover(announce: Bool = true) async {
        guard isAutoDiscoveryEnabled, !isDiscovering,
              busyActionID == nil else { return }
        // 页面自动发现也占用 busy：发现期间保存自定义 / 拨开关
        // 会与发现结果互相覆盖，UI 据此禁用其它动作。
        busyActionID = .autoDiscovery
        if announce {
            actionFeedback = nil
        }
        discoveryState = .discovering
        let state = await store.discoverLoopback()
        discoveryState = state
        isAutoDiscoveryEnabled = store.snapshot.isAutoDiscoveryEnabled
        isLoopbackReady = store.snapshot.isLoopbackReady
        probeDetail = probeDetailText(snapshot: store.snapshot)
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
        if busyActionID == .autoDiscovery { busyActionID = nil }
        if announce {
            switch state {
            case .found(_, .reachable):
                report(.autoDiscovery, discoveryDetail)
            case .found, .notFound, .failed:
                report(.autoDiscovery, discoveryDetail, isError: true)
            case .disabled, .idle, .discovering:
                break
            }
        }
    }

    private func report(
        _ id: LoopbackActionID, _ message: String, isError: Bool = false
    ) {
        // 回环错误统一出口：呈现的同时记 error 日志（P8-023；
        // 此前配对导入 / 探针 / 端点保存失败只进界面不进日志）。
        if isError {
            UnifiedLogger.shared.error(
                presentedMessage: message,
                context: "回环操作失败（\(id.rawValue)）",
                category: .network
            )
        }
        actionFeedback = LoopbackActionFeedback(
            id: id, message: message, isError: isError
        )
        errorMessage = isError ? message : nil
    }

    /// 导入配对文件：委托 Store（校验落盘 + core 生效分流在下层），
    /// 失败把明确错误留在本层展示，不改已导入状态。
    public func importPairingFile(from url: URL) async {
        guard !isPairingFileBusy else { return }
        isPairingFileBusy = true
        busyActionID = .pairingImport
        actionFeedback = nil
        defer {
            isPairingFileBusy = false
            if busyActionID == .pairingImport { busyActionID = nil }
        }
        do {
            try await store.importPairingFile(from: url)
            report(
                .pairingImport,
                LocalizedText.string("loopback.pairing.import.done")
            )
        } catch {
            report(.pairingImport, errorMessageText(error), isError: true)
        }
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 删除已存配对文件：委托 Store，失败留错误文案。
    public func deletePairingFile() async {
        guard !isPairingFileBusy else { return }
        isPairingFileBusy = true
        busyActionID = .pairingDelete
        actionFeedback = nil
        defer {
            isPairingFileBusy = false
            if busyActionID == .pairingDelete { busyActionID = nil }
        }
        do {
            try await store.deletePairingFile()
            report(
                .pairingDelete,
                LocalizedText.string("loopback.pairing.delete.done")
            )
        } catch {
            report(.pairingDelete, errorMessageText(error), isError: true)
        }
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 探针：刷新 Store 快照，并把就绪结果写进本层展示字段。
    /// 进行中再来的请求合并为一次补跑（P8-017：网络变化时
    /// 自动重检与手动检测共用同一探针，不各搞一套）。
    /// - Parameter announce: 手动检测就近报完成/失败
    ///   （P8-013）；自动重检静默刷新状态，不冒充用户动作
    ///   弹反馈、不抢行内 spinner。
    public func probe(announce: Bool = true) async {
        if isProbing {
            hasPendingProbe = true
            pendingProbeAnnounces = pendingProbeAnnounces || announce
            return
        }
        isProbing = true
        defer {
            isProbing = false
            if busyActionID == .probe { busyActionID = nil }
        }
        var shouldAnnounce = announce
        repeat {
            hasPendingProbe = false
            if shouldAnnounce {
                busyActionID = .probe
                actionFeedback = nil
            }
            var probeError: String?
            do {
                try await store.refreshNetworkStatus()
            } catch {
                probeError = errorMessageText(error)
            }
            let snapshot = store.snapshot
            hasPairingFile = snapshot.hasPairingFile
            isPairingFileApplied = snapshot.isPairingFileApplied
            isAutoDiscoveryEnabled = snapshot.isAutoDiscoveryEnabled
            if !isDiscovering {
                discoveryState = snapshot.loopbackDiscoveryState
            }
            isLoopbackReady = snapshot.isLoopbackReady
            probeDetail = probeDetailText(snapshot: snapshot)
            if shouldAnnounce {
                // 检测完成即就近报结果（就绪 / 不可达都算完成
                // 反馈），抛错时报失败，不再点了没反应（P8-013）。
                if let probeError {
                    report(.probe, probeError, isError: true)
                } else {
                    report(.probe, LocalizedText.string("loopback.probe.done"))
                }
            } else if let probeError {
                UnifiedLogger.shared.warning(
                    presentedMessage: probeError,
                    context: "回环探针失败（自动检测）",
                    category: .network
                )
                errorMessage = probeError
            }
            shouldAnnounce = pendingProbeAnnounces
            pendingProbeAnnounces = false
        } while hasPendingProbe
    }

    /// 保存自定义端点（手动覆盖）：解析失败或 Store 校验失败时
    /// 只留错误文案，不改已生效的端点；成功后关闭自动发现、
    /// 自定义端点生效，并从快照同步字段与开关状态。
    public func saveEndpoint() async {
        guard busyActionID == nil else { return }
        let host = endpointHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(endpointPort.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            report(
                .saveEndpoint,
                LocalizedText.string("loopback.error.invalidPort"),
                isError: true
            )
            return
        }
        busyActionID = .saveEndpoint
        actionFeedback = nil
        defer {
            if busyActionID == .saveEndpoint { busyActionID = nil }
        }
        do {
            try await store.updateEndpoint(LoopbackEndpoint(host: host, port: port))
            syncFromStore()
            isLoopbackReady = store.snapshot.isLoopbackReady
            probeDetail = probeDetailText(snapshot: store.snapshot)
            report(
                .saveEndpoint,
                LocalizedText.string("loopback.save.done")
            )
        } catch {
            report(.saveEndpoint, errorMessageText(error), isError: true)
        }
    }

    /// 文件选择器本身失败时记录错误文案（视图回调转发）。
    public func reportPairingImportFailure(_ error: Error) {
        report(.pairingImport, errorMessageText(error), isError: true)
    }

    /// 清掉错误文案（视图关闭 / 用户重新输入时调用）。
    public func clearError() {
        errorMessage = nil
    }

    // MARK: - 文案

    /// 探针结果说明：就绪 / 连接中 / 不可达 / 未连接。
    private func probeDetailText(snapshot: NetworkCenterSnapshot) -> String {
        switch snapshot.networkStatus {
        case .connected:
            return LocalizedText.string("loopback.status.ready", snapshot.loopbackEndpoint.host, String(snapshot.loopbackEndpoint.port))
        case .connecting:
            return LocalizedText.string("loopback.status.connecting", snapshot.loopbackEndpoint.host, String(snapshot.loopbackEndpoint.port))
        case .unreachable:
            return LocalizedText.string("loopback.status.unreachable", snapshot.loopbackEndpoint.host, String(snapshot.loopbackEndpoint.port))
        case .disconnected:
            return LocalizedText.string("loopback.status.notConnected")
        }
    }

    /// 错误文案：`AppError` 用其用户可读 message；其它错误用通用措辞。
    private func errorMessageText(_ error: Error) -> String {
        if let appError = error as? AppError {
            return appError.message
        }
        return LocalizedText.string("loopback.error.operationFailed", error.localizedDescription)
    }
}

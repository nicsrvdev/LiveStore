// LoopbackConfigViewModel.swift — LiveStore Phase 4 网络实现
//
// 回环配置页的 ViewModel（最小可用配置入口，P1-2）：回环 IP 编辑 +
// 就绪探针结果显示 + 配对文件导入/删除（Phase 7 Wave 1a）+ 错误文案。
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

    private let store: any NetworkCenterStore

    /// - Parameter store: 网络中心 Store（快照与端点更新由此走）。
    public init(store: any NetworkCenterStore) {
        self.store = store
        self.endpointHost = store.snapshot.loopbackEndpoint.host
        self.endpointPort = String(store.snapshot.loopbackEndpoint.port)
        self.hasPairingFile = store.snapshot.hasPairingFile
        self.isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 从 Store 快照同步可编辑字段（保存成功 / 外部改动后调用）。
    public func syncFromStore() {
        endpointHost = store.snapshot.loopbackEndpoint.host
        endpointPort = String(store.snapshot.loopbackEndpoint.port)
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 导入配对文件：委托 Store（校验落盘 + core 生效分流在下层），
    /// 失败把明确错误留在本层展示，不改已导入状态。
    public func importPairingFile(from url: URL) async {
        guard !isPairingFileBusy else { return }
        isPairingFileBusy = true
        defer { isPairingFileBusy = false }
        do {
            try await store.importPairingFile(from: url)
            errorMessage = nil
        } catch {
            errorMessage = errorMessageText(error)
        }
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 删除已存配对文件：委托 Store，失败留错误文案。
    public func deletePairingFile() async {
        guard !isPairingFileBusy else { return }
        isPairingFileBusy = true
        defer { isPairingFileBusy = false }
        do {
            try await store.deletePairingFile()
            errorMessage = nil
        } catch {
            errorMessage = errorMessageText(error)
        }
        hasPairingFile = store.snapshot.hasPairingFile
        isPairingFileApplied = store.snapshot.isPairingFileApplied
    }

    /// 探针一次：刷新 Store 快照，并把就绪结果写进本层展示字段。
    public func probe() async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        do {
            try await store.refreshNetworkStatus()
            errorMessage = nil
        } catch {
            errorMessage = errorMessageText(error)
        }
        let snapshot = store.snapshot
        hasPairingFile = snapshot.hasPairingFile
        isPairingFileApplied = snapshot.isPairingFileApplied
        isLoopbackReady = snapshot.isLoopbackReady
        probeDetail = probeDetailText(snapshot: snapshot)
    }

    /// 保存可编辑的端点：解析失败或 Store 校验失败时只留错误文案，
    /// 不改已生效的端点；成功后从快照同步字段。
    public func saveEndpoint() async {
        let host = endpointHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(endpointPort.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = LocalizedText.string("loopback.error.invalidPort")
            return
        }
        do {
            try await store.updateEndpoint(LoopbackEndpoint(host: host, port: port))
            errorMessage = nil
            syncFromStore()
            isLoopbackReady = store.snapshot.isLoopbackReady
            probeDetail = probeDetailText(snapshot: store.snapshot)
        } catch {
            errorMessage = errorMessageText(error)
        }
    }

    /// 文件选择器本身失败时记录错误文案（视图回调转发）。
    public func reportPairingImportFailure(_ error: Error) {
        errorMessage = errorMessageText(error)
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

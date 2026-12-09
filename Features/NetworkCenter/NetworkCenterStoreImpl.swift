// NetworkCenterStoreImpl.swift — LiveStore Phase 4 网络实现
//
// 网络中心 Store 的真实实现：把 Store 动作委托给 Phase 4 的回环
// Provider 与健康检查服务，动作成功后刷新快照。
//
// - 快照只从 Provider / 健康服务重读（探针状态、配对项、UDID），
//   不维护第二份网络状态副本。
// - 配对状态由健康配对项推导：通过 → 已配对；失败但已加载配对文件 →
//   设备不可达；失败且无配对文件 → 未配对。过期（expired）暂无信号
//   来源（需解析配对文件元数据），不产生。
// - 设备信息只在已配对时取（UDID 握手）；取不到时为 nil，不伪造。
//
// 状态：Implemented（未真机验收）。

import Combine
import Foundation

/// 网络中心 Store 的真实实现。
@MainActor
public final class NetworkCenterStoreImpl: NetworkCenterStore {

    @Published public var snapshot: NetworkCenterSnapshot

    private let provider: MinimuxerLoopbackProvider
    private let healthService: MinimuxerHealthCheckService

    /// - Parameters:
    ///   - provider: 回环 Provider。
    ///   - healthService: 健康检查服务（配对项由此读）。
    public init(provider: MinimuxerLoopbackProvider, healthService: MinimuxerHealthCheckService) {
        self.provider = provider
        self.healthService = healthService
        self.snapshot = NetworkCenterSnapshot(
            loopbackEndpoint: provider.loopbackEndpoint,
            hasPairingFile: provider.hasStoredPairingFile,
            isPairingFileApplied: provider.isPairingFileLoaded,
            isAutoDiscoveryEnabled: provider.isAutoDiscoveryEnabled,
            customLoopbackEndpoint: provider.customLoopbackEndpoint,
            loopbackDiscoveryState: provider.loopbackDiscoveryState
        )
    }

    /// 建立与设备的连接，成功后刷新快照。
    public func connect() async throws {
        try await provider.connect()
        try await refreshNetworkStatus()
    }

    /// 断开与设备的连接，成功后刷新快照。
    public func disconnect() async throws {
        try await provider.disconnect()
        try await refreshNetworkStatus()
    }

    /// 刷新网络状态与配对状态（探针 + 配对项 + 设备信息）。
    public func refreshNetworkStatus() async throws {
        let status = await provider.healthCheck()
        let pairingItem = try await healthService.checkItem(.pairing)
        let pairingStatus: PairingStatus
        if pairingItem.isPassing {
            pairingStatus = .paired
        } else if provider.isPairingFileLoaded {
            pairingStatus = .unreachable
        } else {
            pairingStatus = .unpaired
        }
        var deviceInfo: DeviceInfo?
        if pairingStatus == .paired {
            deviceInfo = try? await fetchDeviceInfo()
        }
        snapshot = NetworkCenterSnapshot(
            networkStatus: status,
            pairingStatus: pairingStatus,
            loopbackEndpoint: provider.loopbackEndpoint,
            isLoopbackReady: status == .connected,
            deviceInfo: deviceInfo,
            hasPairingFile: provider.hasStoredPairingFile,
            isPairingFileApplied: provider.isPairingFileLoaded,
            isAutoDiscoveryEnabled: provider.isAutoDiscoveryEnabled,
            customLoopbackEndpoint: provider.customLoopbackEndpoint,
            loopbackDiscoveryState: provider.loopbackDiscoveryState
        )
    }

    /// 开关自动发现：委托 Provider 持久化与端点切换，快照
    /// 就地更新（不跑完整探针，开启后的发现会刷新状态）。
    public func setAutoDiscoveryEnabled(_ enabled: Bool) async {
        provider.setAutoDiscoveryEnabled(enabled)
        var updated = snapshot
        updated.isAutoDiscoveryEnabled = provider.isAutoDiscoveryEnabled
        updated.loopbackEndpoint = provider.loopbackEndpoint
        updated.customLoopbackEndpoint = provider.customLoopbackEndpoint
        updated.loopbackDiscoveryState = provider.loopbackDiscoveryState
        snapshot = updated
    }

    /// 运行一次自动发现：先把「发现中」写进快照供页面就近
    /// 显示，再委托 Provider 发现，最后刷新网络状态快照
    /// （发现状态从 Provider 重读，不维护第二份副本）。
    public func discoverLoopback() async -> LoopbackDiscoveryState {
        var discovering = snapshot
        discovering.loopbackDiscoveryState = .discovering
        snapshot = discovering
        let state = await provider.discoverLoopbackEndpoint()
        try? await refreshNetworkStatus()
        if snapshot.loopbackDiscoveryState != state {
            var updated = snapshot
            updated.loopbackDiscoveryState = state
            updated.loopbackEndpoint = provider.loopbackEndpoint
            updated.isAutoDiscoveryEnabled = provider.isAutoDiscoveryEnabled
            updated.customLoopbackEndpoint = provider.customLoopbackEndpoint
            snapshot = updated
        }
        return state
    }

    /// 更新回环端点配置，成功后刷新快照。
    public func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {
        try await provider.updateEndpoint(endpoint)
        try await refreshNetworkStatus()
    }

    /// 导入配对文件，成功后刷新快照（导入动作封装在此层，
    /// UI 只调用本方法）。
    public func importPairingFile(from url: URL) async throws {
        try await provider.importPairingFile(from: url)
        try await refreshNetworkStatus()
    }

    /// 删除已存配对文件，成功后刷新快照。
    public func deletePairingFile() async throws {
        try await provider.deletePairingFile()
        try await refreshNetworkStatus()
    }

    /// 取设备信息（UDID 握手；取不到时抛错，调用方以 try? 接为 nil）。
    private func fetchDeviceInfo() async throws -> DeviceInfo {
        let response = try await provider.execute(request: DeviceRequest(command: "fetchUDID"))
        guard let udid = response.payload["udid"], !udid.isEmpty else {
            throw AppError.network(reason: LocalizedText.string("network.error.deviceUDIDUnavailable"))
        }
        return DeviceInfo(udid: udid, pairingStatus: .paired)
    }
}

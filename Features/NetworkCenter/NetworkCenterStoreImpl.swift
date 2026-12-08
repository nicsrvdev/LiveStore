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
        self.snapshot = NetworkCenterSnapshot()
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
            deviceInfo: deviceInfo
        )
    }

    /// 更新回环端点配置，成功后刷新快照。
    public func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {
        try await provider.updateEndpoint(endpoint)
        try await refreshNetworkStatus()
    }

    /// 取设备信息（UDID 握手；取不到时抛错，调用方以 try? 接为 nil）。
    private func fetchDeviceInfo() async throws -> DeviceInfo {
        let response = try await provider.execute(request: DeviceRequest(command: "fetchUDID"))
        guard let udid = response.payload["udid"], !udid.isEmpty else {
            throw AppError.network(reason: "未取到设备 UDID")
        }
        return DeviceInfo(udid: udid, pairingStatus: .paired)
    }
}

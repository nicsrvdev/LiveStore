// DeviceService.swift — LiveStore Phase 1 接口层
//
// 设备服务接口。对应 FEATURE_INVENTORY §3 Network · 设备就绪检测 / 配对文件管理，
// 以及 §2 Refresh · 健康检查页的设备侧输入。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 配对状态。
public enum PairingStatus: String, Sendable, Equatable, CaseIterable {
    /// 未配对（无配对文件）。
    case unpaired
    /// 已配对且可达。
    case paired
    /// 配对文件存在但设备不可达。
    case unreachable
    /// 配对已过期或失效，需重新配对。
    case expired
}

/// 设备信息。
///
/// 只含展示与诊断所需的只读信息；不含配对密钥等敏感材料。
public struct DeviceInfo: Sendable, Equatable {
    /// 设备 UDID。
    public var udid: String
    /// 设备名称（若能取到）。
    public var deviceName: String?
    /// 设备型号（若能取到）。
    public var model: String?
    /// 系统版本（若能取到）。
    public var systemVersion: String?
    /// 当前配对状态。
    public var pairingStatus: PairingStatus

    /// 创建一个设备信息。
    public init(
        udid: String,
        deviceName: String? = nil,
        model: String? = nil,
        systemVersion: String? = nil,
        pairingStatus: PairingStatus
    ) {
        self.udid = udid
        self.deviceName = deviceName
        self.model = model
        self.systemVersion = systemVersion
        self.pairingStatus = pairingStatus
    }
}

/// 设备服务协议。
///
/// 封装配对状态查询、设备信息读取与健康检查的设备侧入口；
/// 传输层面的操作（Lockdown 会话、AFC、DDI）由 `Network/NetworkProvider.swift` 承载。
public protocol DeviceService: AnyObject, Sendable {
    /// 查询当前配对状态。
    ///
    /// - Returns: 当前配对状态。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func pairingStatus() async throws -> PairingStatus

    /// 读取设备信息。
    ///
    /// - Returns: 设备信息。
    /// - Throws: 设备不可达或读取失败时抛出 Core 的 `AppError`。
    func deviceInfo() async throws -> DeviceInfo

    /// 执行一次设备就绪检查（Lockdown 会话：UDID 握手）。
    ///
    /// 带重试的 UDID 握手入口，供健康检查页调用；不做网络与 DDI 判断，
    /// 那些属于 `Network/HealthCheck.swift` 的检查项。
    /// - Returns: 就绪为 true；未就绪为 false。
    /// - Throws: 检查过程出错时抛出 Core 的 `AppError`。
    func checkDeviceReady() async throws -> Bool

    /// 触发一次设备 UDID 握手（供迁移 / 配对验证后调用）。
    ///
    /// - Returns: 握手成功取到的 UDID。
    /// - Throws: 握手失败时抛出 Core 的 `AppError`。
    func fetchUDID() async throws -> String
}

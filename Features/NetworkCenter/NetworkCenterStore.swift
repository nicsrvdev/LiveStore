// NetworkCenterStore.swift — LiveStore Phase 1 接口层
//
// 网络中心（NetworkCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现见 `NetworkCenterStoreImpl`（Phase 4）。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Implemented（NetworkCenterStoreImpl，Phase 4）。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §3 Network · Minimuxer 启动 / 停止 / 重启 / 配对数据重初始化
// - FEATURE_INVENTORY §3 Network · 设备就绪检测（Lockdown 会话：UDID 握手、网络检查、DDI 挂载检查）
// - FEATURE_INVENTORY §3 Network · 连接模式判定 / 连接配置绑定（LocalVPN / USB / 无线）
// - FEATURE_INVENTORY §3 Network · DDI（开发者磁盘映像）挂载 / 挂载状态查询
// - FEATURE_INVENTORY §3 Network · AFC 文件传输：发送 IPA / 应用包 / 安装 / 删除应用 / 清容器
// - FEATURE_INVENTORY §3 Network · 描述文件批量注入 / 单个注入 / 删除 / 导出
// - FEATURE_INVENTORY §3 Network · 设备调试：debugApp / attach debugger
// - FEATURE_INVENTORY §3 Network · 配对文件解析 / 保存 / 导入 / 删除 / 全部重置 / 元数据
// - FEATURE_INVENTORY §3 Network · 配对文件导出（分享 / 对话）
// - FEATURE_INVENTORY §3 Network · 无线配对（Bonjour 广播 + 配对触发）
// - FEATURE_INVENTORY §3 Network · 网络发现 mDNS（Bonjour 扫描设备服务）
// - FEATURE_INVENTORY §3 Network · 本地网络权限检查
// - FEATURE_INVENTORY §3 Network · 连接配置页（对端 IP / 远端服务器 / WireGuard / 是否用本地 VPN）
// - FEATURE_INVENTORY §3 Network · 设备端点探测 / 网络接口扫描 / 网络变化监听
// - FEATURE_INVENTORY §3 Network · usbmuxd 代理服务器 / EMProxy（设备网关）
// - FEATURE_INVENTORY §3 Network · tvOS 配对网页上传 / 文件传输服务器

import Combine
import Foundation

/// 网络中心状态快照（只读）。
public struct NetworkCenterSnapshot: Sendable, Equatable {
    /// 当前网络状态。
    public var networkStatus: NetworkStatus
    /// 当前配对状态。
    public var pairingStatus: PairingStatus
    /// 当前回环端点。
    public var loopbackEndpoint: LoopbackEndpoint
    /// 回环是否就绪。
    public var isLoopbackReady: Bool
    /// 设备信息（nil 表示未连接）。
    public var deviceInfo: DeviceInfo?
    /// 是否已有已存配对文件（导入状态；与 core 是否已加载分开）。
    public var hasPairingFile: Bool
    /// 配对文件是否已应用到 core（isPairingFileLoaded；P8-011
    /// 区分已导入未应用 / 已导入已应用）。
    public var isPairingFileApplied: Bool
    /// 回环自动发现是否开启（默认开启，srv 2026-12-10）。
    public var isAutoDiscoveryEnabled: Bool
    /// 自定义回环端点（手动覆盖值，自动发现时保留）。
    public var customLoopbackEndpoint: LoopbackEndpoint
    /// 最近一次自动发现状态（发现中 / 已发现 / 未发现 / 失败）。
    public var loopbackDiscoveryState: LoopbackDiscoveryState

    /// 创建一个网络中心状态快照。
    public init(
        networkStatus: NetworkStatus = .disconnected,
        pairingStatus: PairingStatus = .unpaired,
        loopbackEndpoint: LoopbackEndpoint = .default,
        isLoopbackReady: Bool = false,
        deviceInfo: DeviceInfo? = nil,
        hasPairingFile: Bool = false,
        isPairingFileApplied: Bool = false,
        isAutoDiscoveryEnabled: Bool = true,
        customLoopbackEndpoint: LoopbackEndpoint = .default,
        loopbackDiscoveryState: LoopbackDiscoveryState = .idle
    ) {
        self.networkStatus = networkStatus
        self.pairingStatus = pairingStatus
        self.loopbackEndpoint = loopbackEndpoint
        self.isLoopbackReady = isLoopbackReady
        self.deviceInfo = deviceInfo
        self.hasPairingFile = hasPairingFile
        self.isPairingFileApplied = isPairingFileApplied
        self.isAutoDiscoveryEnabled = isAutoDiscoveryEnabled
        self.customLoopbackEndpoint = customLoopbackEndpoint
        self.loopbackDiscoveryState = loopbackDiscoveryState
    }
}

/// 网络中心 Store 协议。
@MainActor
public protocol NetworkCenterStore: AnyObject, ObservableObject {
    /// 当前网络中心状态快照（只读）。
    var snapshot: NetworkCenterSnapshot { get }

    /// 建立与设备的连接。
    ///
    /// - Throws: 连接失败时抛出 Core 的 `AppError`。
    func connect() async throws

    /// 断开与设备的连接。
    ///
    /// - Throws: 断开失败时抛出 Core 的 `AppError`。
    func disconnect() async throws

    /// 刷新网络状态与配对状态。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshNetworkStatus() async throws

    /// 更新回环端点配置。
    ///
    /// - Parameter endpoint: 新的回环端点。
    /// - Throws: 配置非法时抛出 Core 的 `AppError`。
    func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws

    /// 导入配对文件（校验落盘后立即应用：已启动重初始化、
    /// 未启动启动 core），成功后刷新快照。
    ///
    /// - Parameter url: 配对文件 URL（fileImporter / 深链 / 文件打开）。
    /// - Throws: 校验、落盘或 core 重初始化失败时抛出明确错误。
    func importPairingFile(from url: URL) async throws

    /// 删除已存配对文件（core 已启动时一并停止），成功后刷新快照。
    ///
    /// - Throws: 删除或停止 core 失败时抛出明确错误。
    func deletePairingFile() async throws

    /// 开关回环自动发现并持久化，刷新快照（不触发发现本身；
    /// 开启后由调用方 `discoverLoopback()` 显示发现结果）。
    func setAutoDiscoveryEnabled(_ enabled: Bool) async

    /// 运行一次回环自动发现并刷新快照；结果经返回值与快照
    /// `loopbackDiscoveryState` 呈现，未发现 / 失败不抛错、
    /// 不改生效端点。
    func discoverLoopback() async -> LoopbackDiscoveryState
}

public extension NetworkCenterStore {
    /// 默认实现（无发现能力的替身；真实现覆盖）。
    func setAutoDiscoveryEnabled(_ enabled: Bool) async {}
    func discoverLoopback() async -> LoopbackDiscoveryState {
        snapshot.loopbackDiscoveryState
    }
}

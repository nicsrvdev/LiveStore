// MinimuxerLoopbackProvider.swift — LiveStore Phase 4 网络实现
//
// 通用回环 Provider 的 minimuxer 实现（D-17）：replycore/minimuxer fork
// 原样嵌为本地 Swift Package（`Dependencies/minimuxer`），本文件只在边界
// 写薄适配层——调 minimuxer 现成接口（装包、探活、注描述文件），不改 fork
// 内部一行。端点一律从 `Configuration` 读，代码里不写死回环地址。
//
// 决策：
// - 回环工具不指定死（D-01）：本文件不出现任何具体回环工具的专属逻辑；
//   minimuxer 只是当前接入的实现，可替换。
// - 网络只走回环（D-02）：不建 Native Provider。
// - 探针语义与 fork 一致：`isLoopbackReady` 是回环端点的 TCP 可达探针
//   （NWConnection；RST 也算通——路径通，只是该端口无人监听）；设备上
//   另走 fork 的 `isReady`（UDID 握手）与 `testDeviceConnection` 快捷路径。
//   不可达不是错误，只返回 false；Wi-Fi 不参与结论（去 Wi-Fi 门，fork 行为）。
// - 模拟器上没有设备：`execute` 直接抛 `NetworkError.notConnected`，
//   不伪造成功（D-09）；`isLoopbackReady` 只跑纯 TCP 探针，不碰设备握手。
// - `connect()` 做绑定配置 + 启动网络观察，并（Phase 7 Wave 1a）
//   在有已存配对文件时幂等启动 minimuxer core（`PairingFileStore`
//   注入，mountPath 用 RuntimePaths 的 doc 路径，preferred 读
//   Configuration）；无配对文件时保持原行为不报错，健康检查如实
//   报未配对。启动成功后 `fetchUDID()` 回写
//   `Configuration.lcDeviceUDID`（取不到只记警告，不伪造）。
// - 证书只走统一 Keychain（D-10）；配对文件内容只经
//   `PairingFileStore` 校验落盘，本文件不另存副本。
// 状态：Implemented（未真机验收）。

import Foundation
import Minimuxer
import MinimuxerCommon

/// 通用回环 Provider 的 minimuxer 实现。
public final class MinimuxerLoopbackProvider: LoopbackProvider, LoopbackEnvironmentReporting, @unchecked Sendable {

    public let identifier = "loopback"

    /// minimuxer core 操作接缝：默认真实现（`Minimuxer.shared.core`），
    /// 测试注入计数替身验证 connect 幂等 / 导入分流，不真启动 core。
    public struct CoreOperations: Sendable {
        public var start: @Sendable (String, String, PairingProtocol?) async throws -> Void
        public var stop: @Sendable () async throws -> Void
        public var reinitializePairingData: @Sendable (String) async throws -> Void
        public var fetchUDID: @Sendable () async throws -> String
        public var isPairingFileLoaded: @Sendable () -> Bool

        public init(
            start: @escaping @Sendable (String, String, PairingProtocol?) async throws -> Void,
            stop: @escaping @Sendable () async throws -> Void,
            reinitializePairingData: @escaping @Sendable (String) async throws -> Void,
            fetchUDID: @escaping @Sendable () async throws -> String,
            isPairingFileLoaded: @escaping @Sendable () -> Bool
        ) {
            self.start = start
            self.stop = stop
            self.reinitializePairingData = reinitializePairingData
            self.fetchUDID = fetchUDID
            self.isPairingFileLoaded = isPairingFileLoaded
        }

        /// 真实现：直调 minimuxer core（D-17 原样 vendored）。
        public static let live = CoreOperations(
            start: { pairingFile, mountPath, preferred in
                try await Minimuxer.shared.core.start(
                    pairingFile: pairingFile, mountPath: mountPath, preferred: preferred
                )
            },
            stop: { try await Minimuxer.shared.core.stop() },
            reinitializePairingData: { pairingFile in
                try await Minimuxer.shared.core.reinitializePairingData(pairingFile: pairingFile)
            },
            fetchUDID: { try await Minimuxer.shared.core.fetchUDID() },
            isPairingFileLoaded: { Minimuxer.shared.core.isPairingFileLoaded }
        )
    }

    private let configuration: Configuration
    private let pairingFileStore: PairingFileStore
    private let mountPath: String
    private let core: CoreOperations
    private let logger = UnifiedLogger.shared

    /// 互斥锁：守护 `_endpoint` 与 `_connected`（`Configuration` 自身
    /// 是线程安全的 UserDefaults 读写，不走这把锁）。
    private let lock = NSLock()
    private var _endpoint: LoopbackEndpoint
    private var _connected = false
    /// core 是否已由本 Provider 启动（connect 幂等与导入分流的依据；
    /// reinitialize 要求先 start 过，故以此标记为准，不看
    /// `isPairingFileLoaded`——stop 后配对数据仍可能留在 gateway）。
    private var _coreStarted = false
    /// core 启动进行中（并发 connect 防重复启动）。
    private var _coreStarting = false

    /// fork 绑定回调回写的隧道状态（仅供诊断记录；UI 展示待 Phase 7）。
    private var _tunnelPeerIP: String?
    private var _tunnelPeerReachable = false
    /// fork 回写的 override 对端可达状态（override 直连判定用）。
    private var _overridePeerReachable = false

    /// 创建一个回环 Provider。
    ///
    /// - Parameters:
    ///   - configuration: 端点、覆盖对端、排除列表、后端等一律由此读。
    ///   - pairingFileStore: 配对文件存储；nil 用默认目录新建。
    ///   - mountPath: core 启动的 mountPath；nil 用 RuntimePaths 的
    ///     doc 路径。
    ///   - core: core 操作接缝；默认真实现，测试注入替身。
    public init(
        configuration: Configuration,
        pairingFileStore: PairingFileStore? = nil,
        mountPath: String? = nil,
        core: CoreOperations = .live
    ) {
        self.configuration = configuration
        self.pairingFileStore = pairingFileStore
            ?? PairingFileStore(configuration: configuration)
        self.mountPath = mountPath ?? RuntimePaths.standard.docPath.path
        self.core = core
        let host = Self.effectiveHost(
            override: configuration.tunnelOverridePeerIp,
            remoteServerIp: configuration.remoteServerIp
        )
        self._endpoint = LoopbackEndpoint(host: host, port: LoopbackEndpoint.default.port)
    }

    // MARK: - LoopbackProvider 状态

    /// 当前回环端点（会话内有效；`updateEndpoint` 会持久化 host）。
    public var loopbackEndpoint: LoopbackEndpoint {
        get {
            lock.withLock { _endpoint }
        }
        set {
            guard Self.isValidEndpoint(newValue) else {
                logger.warning(
                    "忽略非法的回环端点设置：\(newValue.host):\(newValue.port)",
                    category: .network
                )
                return
            }
            lock.withLock { _endpoint = newValue }
        }
    }

    /// 覆盖的对端 IP（`Configuration.tunnelOverridePeerIp`；空串表示未设置）。
    public var overridePeerIP: String? {
        get {
            let raw = configuration.tunnelOverridePeerIp
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }
        set {
            configuration.tunnelOverridePeerIp = newValue ?? ""
            // 覆盖对端即生效端点：下次探测直接用它（base 的 override-exclusive
            // 语义——已设定的覆盖不被自动发现的对端悄悄替换）。
            if let newValue, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lock.withLock {
                    _endpoint.host = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }

    /// 排除的对端 IP 列表（`Configuration.excludedPeerIPs`）。
    public var excludedPeerIPs: [String] {
        get { configuration.excludedPeerIPs }
        set { configuration.excludedPeerIPs = newValue }
    }

    /// 是否已加载配对文件（供 Store 推导配对状态用：配对失败但已加载
    /// 配对文件时，状态是“设备不可达”而非“未配对”）。
    public var isPairingFileLoaded: Bool {
        core.isPairingFileLoaded()
    }

    /// 是否已有已存配对文件（导入状态展示用；与 core 是否已加载
    /// 是两回事——导入后未 connect 时此处为 true、上面为 false）。
    public var hasStoredPairingFile: Bool {
        pairingFileStore.hasPairingFile
    }

    // MARK: - LoopbackEnvironmentReporting（Phase 5 模式判定）

    /// Wi-Fi 路径当前可用（fork 网络观察的结论）。
    public var isWiFiSatisfied: Bool {
        Minimuxer.shared.network.isWifiSatisfied
    }

    /// override 对端已设置且可达：信号与连接配置页渲染的是同一份
    /// fork 回写的 reachable 状态，UI 与模式判定不会不一致。
    public var isOverridePeerReachable: Bool {
        guard overridePeerIP != nil else { return false }
        return lock.withLock { _overridePeerReachable }
    }

    /// 生效的回环地址：覆盖对端优先，否则为配置的远端服务器地址。
    private var effectiveHost: String {
        Self.effectiveHost(
            override: configuration.tunnelOverridePeerIp,
            remoteServerIp: configuration.remoteServerIp
        )
    }

    private static func effectiveHost(override: String, remoteServerIp: String) -> String {
        let pinned = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pinned.isEmpty { return pinned }
        return remoteServerIp
    }

    // MARK: - NetworkProvider

    /// 建立与设备的连接：应用 minimuxer 参数、绑定连接配置、启动网络
    /// 观察，并（有已存配对文件时）幂等启动 core。
    ///
    /// 不抛“回环不可达”——可达性由 `healthCheck()` 单独报告；绑定或
    /// core 启动本身失败时抛错（明确报错，不伪造已配对）。无配对
    /// 文件时不启动 core、不报错，健康检查如实报未配对。
    public func connect() async throws {
        let backend = GatewayBackend(rawValue: configuration.minimuxerGatewayBackend) ?? .idevice
        let remotePort = Self.resolveRemotePairingPort(configuration: configuration)
        Minimuxer.shared.set(MinimuxerParams(
            backend: backend,
            remotePairingPort: remotePort
        ))
        await Minimuxer.shared.core.bindConnectionConfig(makeBinding())
        _ = await Minimuxer.shared.network.start()
        lock.withLock { _connected = true }
        logger.info("回环已连接（后端 \(backend.rawValue)，远端配对端口 \(remotePort))", category: .network)
        try await startCoreIfNeeded()
    }

    /// 有已存配对文件且 core 未启动时启动 core；已启动 / 启动中 /
    /// 无配对文件均为无操作（幂等）。启动失败抛错且不留半启动标记，
    /// 下次 connect 可重试。
    private func startCoreIfNeeded() async throws {
        let shouldStart: Bool = lock.withLock {
            guard !_coreStarted, !_coreStarting else { return false }
            _coreStarting = true
            return true
        }
        guard shouldStart else { return }
        defer { lock.withLock { _coreStarting = false } }

        guard let content = pairingFileStore.load() else {
            logger.info("无已存配对文件，core 未启动（健康检查将报未配对）", category: .network)
            return
        }
        do {
            try await core.start(content, mountPath, pairingFileStore.preferredProtocol)
        } catch let error as MinimuxerError {
            throw Self.mapMinimuxerError(error)
        } catch {
            throw NetworkError.connectionFailed(reason: error.localizedDescription)
        }
        lock.withLock { _coreStarted = true }
        logger.info("minimuxer core 已启动（已存配对文件）", category: .network)
        // UDID 回写：取不到（设备暂不可达等）只记警告，core 已启动
        // 是事实，不因 UDID 失败把 connect 说成失败。
        do {
            let udid = try await core.fetchUDID()
            if !udid.isEmpty {
                configuration.lcDeviceUDID = udid
            }
        } catch {
            logger.warning(
                "core 启动后取 UDID 失败，未回写：\(error.localizedDescription)",
                category: .network
            )
        }
    }

    /// 导入配对文件内容：校验落盘；core 已启动时
    /// `reinitializePairingData` 立即生效，否则下次 `connect()` 启动。
    ///
    /// - Throws: 校验/落盘失败抛 `AppError`；reinitialize 失败抛
    ///   `NetworkError` 且清启动标记（磁盘已是新文件、core 仍是旧
    ///   数据，下次 connect 以新文件重启动，不假装已生效）。
    public func importPairingFile(content: String) async throws {
        try pairingFileStore.save(content: content)
        guard lock.withLock({ _coreStarted }) else {
            logger.info("配对文件已导入，core 未启动，下次连接时启动", category: .network)
            return
        }
        do {
            try await core.reinitializePairingData(content)
        } catch {
            lock.withLock { _coreStarted = false }
            if let minimuxerError = error as? MinimuxerError {
                throw Self.mapMinimuxerError(minimuxerError)
            }
            throw NetworkError.connectionFailed(reason: error.localizedDescription)
        }
        logger.info("配对文件已导入并重初始化 core 配对数据", category: .network)
    }

    /// 从文件 URL 导入配对文件（深链 / 文件打开 / fileImporter 同路径）。
    public func importPairingFile(from url: URL) async throws {
        let content = try PairingFileStore.readContent(from: url)
        try await importPairingFile(content: content)
    }

    /// 删除已存配对文件；core 已启动时一并停止（内存中的旧配对
    /// 数据不得在删除后继续冒充已配对）。
    public func deletePairingFile() async throws {
        try pairingFileStore.delete()
        guard lock.withLock({ _coreStarted }) else { return }
        lock.withLock { _coreStarted = false }
        try await core.stop()
        logger.info("配对文件已删除，core 已停止", category: .network)
    }

    /// 断开与设备的连接：停网络观察，core 停止（core 未启动时也安全）。
    public func disconnect() async throws {
        _ = await Minimuxer.shared.network.stop()
        try await core.stop()
        lock.withLock {
            _connected = false
            _coreStarted = false
        }
        logger.info("回环已断开", category: .network)
    }

    /// 当前网络健康状态：探针通为已连接；曾连接但探针不通为不可达；
    /// 从未连接为未连接。
    public func healthCheck() async -> NetworkStatus {
        if await isLoopbackReady(timeout: 1.0) {
            return .connected
        }
        let wasConnected = lock.withLock { _connected }
        return wasConnected ? .unreachable : .disconnected
    }

    /// 执行一次设备请求并返回响应（设备上真实执行；模拟器上无设备，抛错）。
    ///
    /// 支持的命令：`fetchUDID`、`installIpa`、`isAppInstalled`、
    /// `installProvisioningProfile`。未知命令抛校验错。
    public func execute(request: DeviceRequest) async throws -> DeviceResponse {
        #if targetEnvironment(simulator)
        throw NetworkError.notConnected
        #else
        do {
            switch request.command {
            case "fetchUDID":
                let udid = try await Minimuxer.shared.core.fetchUDID()
                return DeviceResponse(isSuccess: true, payload: ["udid": udid])
            case "installIpa":
                return try await executeInstallIpa(request)
            case "isAppInstalled":
                return try await executeIsAppInstalled(request)
            case "installProvisioningProfile":
                return try await executeInstallProvisioningProfile(request)
            default:
                throw AppError.validation(reason: "未知的设备命令：\(request.command)")
            }
        } catch let error as MinimuxerError {
            throw Self.mapMinimuxerError(error)
        } catch let error as NetworkError {
            throw error
        } catch let error as AppError {
            throw error
        } catch {
            throw NetworkError.connectionFailed(reason: error.localizedDescription)
        }
        #endif
    }

    // MARK: - LoopbackProvider

    /// 回环就绪探针：探测回环端点是否可达（不可达不是错误，只返回 false）。
    ///
    /// 设备：先刷新端点，再走 fork 的 `isReady`（UDID 握手）快捷路径，
    /// 握手抖动时退到对端 TCP 探针与端点 NWConnection 探针；直到超时。
    /// 模拟器：只跑端点 NWConnection 探针（无设备、无配对文件）。
    public func isLoopbackReady(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(max(0, timeout))
        #if targetEnvironment(simulator)
        return await probeEndpoint(timeout: timeout)
        #else
        while Date() < deadline {
            await Minimuxer.shared.network.refreshEndpoint()
            if case .success(true) = await Minimuxer.shared.core.isReady(withNetworkCheck: false) {
                return true
            }
            if let peer = effectivePeerIP(),
               await Minimuxer.shared.core.testDeviceConnection(ifaddr: peer) {
                return true
            }
            if await probeEndpoint(timeout: 0.25) {
                return true
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return false
        #endif
    }

    /// 更新回环端点配置：校验通过后更新会话内端点，并把 host 持久化到
    /// `Configuration.remoteServerIp`；非法时抛校验错。
    public func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {
        guard Self.isValidEndpoint(endpoint) else {
            throw AppError.validation(
                reason: "回环地址无效：\(endpoint.host):\(endpoint.port)")
        }
        lock.withLock { _endpoint = endpoint }
        configuration.remoteServerIp = endpoint.host
        logger.info("回环端点已更新为 \(endpoint.host):\(endpoint.port)", category: .network)
    }

    // MARK: - 设备命令

    /// `installIpa`：把已签名 IPA 经 AFC 发到设备并安装。
    private func executeInstallIpa(_ request: DeviceRequest) async throws -> DeviceResponse {
        guard let bundleID = request.parameters["bundleID"], !bundleID.isEmpty else {
            throw AppError.validation(reason: "installIpa 缺少 bundleID")
        }
        guard let ipaPath = request.parameters["ipaPath"], !ipaPath.isEmpty else {
            throw AppError.validation(reason: "installIpa 缺少 ipaPath")
        }
        let ipaBytes: Data
        do {
            ipaBytes = try Data(contentsOf: URL(fileURLWithPath: ipaPath))
        } catch {
            throw AppError.storage(reason: "无法读取已签名 IPA：\(error.localizedDescription)")
        }
        try await Minimuxer.shared.core.sendIpaAfc(bundleId: bundleID, ipaBytes: ipaBytes)
        try await Minimuxer.shared.core.installIpa(bundleId: bundleID)
        return DeviceResponse(isSuccess: true, payload: ["bundleID": bundleID])
    }

    /// `isAppInstalled`：先确认回环可达（不可达时抛错，不把“设备不通”
    /// 说成“应用未安装”），再用 AFC 列应用容器目录判断是否已安装。
    private func executeIsAppInstalled(_ request: DeviceRequest) async throws -> DeviceResponse {
        guard let bundleID = request.parameters["bundleID"], !bundleID.isEmpty else {
            throw AppError.validation(reason: "isAppInstalled 缺少 bundleID")
        }
        guard await isLoopbackReady(timeout: 2.0) else {
            throw NetworkError.notConnected
        }
        let installed = (try? await Minimuxer.shared.core.afcListDirectory(
            bundleId: bundleID, path: "/")) != nil
        return DeviceResponse(
            isSuccess: true,
            payload: ["installed": installed ? "true" : "false", "bundleID": bundleID]
        )
    }

    /// `installProvisioningProfile`：注描述文件（base64 或文件路径二选一）。
    /// 瞬时传输失败（fork 的“device socket io failed”）最多重试 3 次，
    /// 与 base 的 e1 重试一致；配对错误、VPN 掉线等立即抛错。
    private func executeInstallProvisioningProfile(_ request: DeviceRequest) async throws -> DeviceResponse {
        let profileData: Data
        if let path = request.parameters["profilePath"], !path.isEmpty {
            do {
                profileData = try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                throw AppError.storage(reason: "无法读取描述文件：\(error.localizedDescription)")
            }
        } else if let base64 = request.parameters["profileBase64"], !base64.isEmpty {
            guard let decoded = Data(base64Encoded: base64) else {
                throw AppError.validation(reason: "描述文件 base64 解码失败")
            }
            profileData = decoded
        } else {
            throw AppError.validation(reason: "installProvisioningProfile 缺少 profilePath 或 profileBase64")
        }
        var attempt = 1
        while true {
            do {
                try await Minimuxer.shared.core.installProvisioningProfile(profile: profileData)
                return DeviceResponse(isSuccess: true, payload: [:])
            } catch {
                guard Self.isTransientProfileInstallTransportError(error), attempt < 3 else {
                    throw error
                }
                logger.warning(
                    "注描述文件第 \(attempt)/3 次瞬时传输失败，1 秒后重试",
                    category: .network
                )
                attempt += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                try Task.checkCancellation()
            }
        }
    }

    /// fork 的瞬时首连传输失败：`.profileInstall` 且原因为
    /// "device socket io failed"。Rust 侧错误类型丢了底层 errno，
    /// 字符串是唯一信号；其它错误一律不重试。
    private static func isTransientProfileInstallTransportError(_ error: Error) -> Bool {
        guard let minimuxerError = error as? MinimuxerError else { return false }
        guard case .profileInstall(let reason) = minimuxerError else { return false }
        return reason.contains("device socket io failed")
    }

    // MARK: - 探针与绑定

    /// 端点 NWConnection TCP 探针：reachable 或 refused（RST，路径通）
    /// 都算就绪；只有 unreachable 算不通。
    private func probeEndpoint(timeout: TimeInterval) async -> Bool {
        let endpoint = loopbackEndpoint
        let result = await NetworkUtils.probeTCPWithNWConnection(
            ip: endpoint.host,
            port: UInt16(endpoint.port),
            timeoutMs: Int(max(0, timeout) * 1000)
        )
        switch result {
        case .reachable, .refused:
            return true
        case .unreachable:
            return false
        }
    }

    /// 实际连设备用的对端：覆盖对端优先，否则为当前端点 host。
    private func effectivePeerIP() -> String? {
        if let override = overridePeerIP { return override }
        return loopbackEndpoint.host
    }

    /// 远端配对端口：用户覆盖优先，其次上次发现的端口，否则 fork 默认值。
    private static func resolveRemotePairingPort(configuration: Configuration) -> UInt16 {
        if let override = configuration.remotePairingPortOverride,
           override > 0, override <= 65535 {
            return UInt16(override)
        }
        if let discovered = configuration.lastDiscoveredRemotePairingPort,
           discovered > 0, discovered <= 65535 {
            return UInt16(discovered)
        }
        return MinimuxerConstants.remotePairingPort
    }

    /// 传给 minimuxer core 的连接配置绑定：读全部取自 Configuration，
    /// 回写只记隧道状态（诊断用）；服务端口解析只应用已配置的覆盖，
    /// 不做 Bonjour 再发现（待后续配对流程）。
    private func makeBinding() -> ConnectionConfigBinding {
        ConnectionConfigBinding(
            setTunnelIfaceIp: { _ in
                // 隧道接口地址由 fork 内部维护；本层不另存。
            },
            setTunnelPeerIp: { [weak self] value in
                guard let self else { return }
                self.lock.withLock { self._tunnelPeerIP = value }
                if let value {
                    self.logger.debug("隧道对端：\(value)", category: .network)
                }
            },
            setTunnelPeerSubnetMask: { _ in },
            setTunnelPeerReachable: { [weak self] reachable in
                guard let self else { return }
                self.lock.withLock { self._tunnelPeerReachable = reachable }
            },
            setTunnelIfaceSubnetMask: { _ in },
            getRemoteServerIp: { [configuration] in configuration.remoteServerIp },
            setRemoteReachable: { _ in },
            getOverrideTunnelPeerIp: { [configuration] in configuration.tunnelOverridePeerIp },
            setOverrideTunnelPeerReachable: { [weak self] reachable in
                guard let self else { return }
                self.lock.withLock { self._overridePeerReachable = reachable }
            },
            getExcludedPeerIPs: { [configuration] in configuration.excludedPeerIPs },
            getConnectionMode: { [configuration] in
                configuration.useLocalVPN ? .localVPN : .remoteServer
            },
            resolveServicePort: { [configuration] servicePort in
                if servicePort.protocolType == .rppairing,
                   let override = configuration.remotePairingPortOverride,
                   override > 0, override <= 65535 {
                    return ServicePort(protocolType: .rppairing, port: UInt16(override))
                }
                return servicePort
            }
        )
    }

    /// minimuxer 错误 → 传输层错误（协议只抛 NetworkError / AppError）。
    private static func mapMinimuxerError(_ error: MinimuxerError) -> NetworkError {
        switch error {
        case .notStarted, .pairingNotLoaded:
            return .notConnected
        default:
            return .connectionFailed(reason: error.description)
        }
    }

    // MARK: - 端点校验

    /// 端点合法：host 为 IPv4 或主机名、port 在 1...65535。
    private static func isValidEndpoint(_ endpoint: LoopbackEndpoint) -> Bool {
        guard (1...65535).contains(endpoint.port) else { return false }
        return isValidHost(endpoint.host)
    }

    private static func isValidHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return false }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            // 纯数字四段：按 IPv4 校验，每段 0...255、无前导 0（"0" 本身除外）。
            return parts.allSatisfy { part in
                guard part.count <= 3, let value = Int(part),
                      (0...255).contains(value) else { return false }
                return part == "0" || !part.hasPrefix("0")
            }
        }
        // 主机名：字母数字、连字符、点；标签不以连字符开头/结尾，不含连续点。
        guard !trimmed.contains(".."),
              !trimmed.hasPrefix(".") && !trimmed.hasSuffix("."),
              !trimmed.hasPrefix("-") && !trimmed.hasSuffix("-") else { return false }
        return trimmed.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }
}

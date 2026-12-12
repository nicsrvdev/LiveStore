// MinimuxerLoopbackProvider.swift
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
// - 探针语义（2026-12-08 蜂窝冷启动专项修正，不照搬 fork）：三态
//   reachable / refused / unreachable，只有真连上算就绪。fork 内部
//   探针（含 `testDeviceConnection`）把 RST 也算通，冷启动守护进程
//   未监听时注入门假通、真连接连死端口报 ProfileInstall 误导错误
//   （replycore 真机日志定性）；宿主侧探针因此不用
//   `testDeviceConnection` 作就绪证据，只保留 fork `isReady`
//   （含 UDID 真握手）快捷路径 + 宿主三态端点探针。被拒绝时
//   `ensureLoopbackReadyForInstall` 做一次 Bonjour 端口重新发现
//   （`_remotepairing._tcp`，fork 内部无公开强制再发现入口——公开
//   `network.refreshEndpoint()` 只是缓存优先轮询，故宿主侧 NWBrowser
//   实现）+ 等待重试；仍被拒绝抛 `NetworkError.daemonNotListening`
//   诚实报错。Wi-Fi 不参与结论（去 Wi-Fi 门，fork 行为）。
// - 模拟器上没有设备：`execute` 直接抛 `NetworkError.notConnected`，
//   不伪造成功（D-09）；`isLoopbackReady` 只跑纯 TCP 探针，不碰设备握手。
// - `connect()` 做绑定配置 + 启动网络观察，并
//   在有已存配对文件时幂等启动 minimuxer core（`PairingFileStore`
//   注入，mountPath 用 RuntimePaths 的 doc 路径，preferred 读
//   Configuration）；无配对文件时保持原行为不报错，健康检查如实
//   报未配对。启动成功后 `fetchUDID()` 回写
//   `Configuration.lcDeviceUDID`（取不到只记警告，不伪造）。
// - 证书只走统一 Keychain（D-10）；配对文件内容只经
//   `PairingFileStore` 校验落盘，本文件不另存副本。
// 状态：Implemented（未真机验收）。

import Foundation
// @_exported：测试经 LiveStore 模块拿到 MinimuxerError 等类型构造
// 连接类失败替身（仿 SideSign 先例），测试 target 不直链 minimuxer。
@_exported import Minimuxer
import MinimuxerCommon
import Network

/// 通用回环 Provider 的 minimuxer 实现。
public final class MinimuxerLoopbackProvider: LoopbackProvider, @unchecked Sendable {

    public let identifier = "loopback"

    /// minimuxer core 操作接缝：默认真实现（`Minimuxer.shared.core`），
    /// 测试注入计数替身验证 connect 幂等 / 导入分流，不真启动 core。
    public struct CoreOperations: Sendable {
        public var start: @Sendable (String, String, PairingProtocol?) async throws -> Void
        public var stop: @Sendable () async throws -> Void
        public var reinitializePairingData: @Sendable (String) async throws -> Void
        public var fetchUDID: @Sendable () async throws -> String
        public var isPairingFileLoaded: @Sendable () -> Bool
        /// 注描述文件真连接（安装失败纠错测试注入替身，不真连设备）。
        public var installProfile: @Sendable (Data) async throws -> Void
        /// 删除设备上描述文件（misagent_remove，Wave 4a 描述文件管理）。
        public var removeProfile: @Sendable (String) async throws -> Void
        /// 导出设备全部描述文件到目录（misagent_copy_all，raw 模式），
        /// 返回实际落盘目录路径。
        public var dumpProfiles: @Sendable (String) async throws -> String

        public init(
            start: @escaping @Sendable (String, String, PairingProtocol?) async throws -> Void,
            stop: @escaping @Sendable () async throws -> Void,
            reinitializePairingData: @escaping @Sendable (String) async throws -> Void,
            fetchUDID: @escaping @Sendable () async throws -> String,
            isPairingFileLoaded: @escaping @Sendable () -> Bool,
            installProfile: @escaping @Sendable (Data) async throws -> Void = { profile in
                try await Minimuxer.shared.core.installProvisioningProfile(profile: profile)
            },
            removeProfile: @escaping @Sendable (String) async throws -> Void = { id in
                try await Minimuxer.shared.core.removeProvisioningProfile(id: id)
            },
            dumpProfiles: @escaping @Sendable (String) async throws -> String = { docsPath in
                try await Minimuxer.shared.core.dumpProfiles(docsPath: docsPath, mode: .raw)
            }
        ) {
            self.start = start
            self.stop = stop
            self.reinitializePairingData = reinitializePairingData
            self.fetchUDID = fetchUDID
            self.isPairingFileLoaded = isPairingFileLoaded
            self.installProfile = installProfile
            self.removeProfile = removeProfile
            self.dumpProfiles = dumpProfiles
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

    /// 探针/发现接缝：默认真实现（NWConnection 三态探针 + NWBrowser
    /// Bonjour 发现），测试注入脚本化替身验证被拒绝≠就绪、重新发现
    /// 后继续、发现不到诚实报错，不真联网。
    public struct ProbeOperations: Sendable {
        /// 端点三态探针。
        public var probe: @Sendable (LoopbackEndpoint, TimeInterval) async -> LoopbackProbeResult
        /// Bonjour 发现守护进程端口（超时返回 nil）。
        public var discoverDaemonPort: @Sendable (TimeInterval) async -> UInt16?
        /// 刷新 fork 端点（公开入口，缓存优先轮询）。
        public var refreshEndpoint: @Sendable () async -> Void
        /// 把发现的端口应用到 minimuxer gateway（热更新 servicePort）。
        public var applyDaemonPort: @Sendable (UInt16) -> Void
        /// 等待（测试注入即时返回，预算逻辑不真等）。
        public var sleep: @Sendable (TimeInterval) async -> Void
        /// 自动发现前置准备（绑定连接配置 + 启动网络观察）；
        /// nil 走真 `connect()`，测试注入无操作 / 抛错替身，
        /// 不真启动 core。
        public var prepareDiscovery: (@Sendable () async throws -> Void)?
        /// 对端推导结果（接口扫描推导的对端 IP）；nil 读绑定
        /// 回写的推导对端，测试注入脚本化对端。
        public var discoveredPeerIP: (@Sendable () -> String?)?

        public init(
            probe: @escaping @Sendable (LoopbackEndpoint, TimeInterval) async -> LoopbackProbeResult,
            discoverDaemonPort: @escaping @Sendable (TimeInterval) async -> UInt16?,
            refreshEndpoint: @escaping @Sendable () async -> Void,
            applyDaemonPort: @escaping @Sendable (UInt16) -> Void,
            sleep: @escaping @Sendable (TimeInterval) async -> Void,
            prepareDiscovery: (@Sendable () async throws -> Void)? = nil,
            discoveredPeerIP: (@Sendable () -> String?)? = nil
        ) {
            self.probe = probe
            self.discoverDaemonPort = discoverDaemonPort
            self.refreshEndpoint = refreshEndpoint
            self.applyDaemonPort = applyDaemonPort
            self.sleep = sleep
            self.prepareDiscovery = prepareDiscovery
            self.discoveredPeerIP = discoveredPeerIP
        }

        /// 真实现。
        public static let live = ProbeOperations(
            probe: { endpoint, timeout in
                let result = await NetworkUtils.probeTCPWithNWConnection(
                    ip: endpoint.host,
                    port: UInt16(endpoint.port),
                    timeoutMs: Int(max(0, timeout) * 1000)
                )
                switch result {
                case .reachable: return .reachable
                case .refused: return .refused
                case .unreachable: return .unreachable
                }
            },
            discoverDaemonPort: { timeout in
                await MinimuxerLoopbackProvider.discoverRemotePairingPort(timeout: timeout)
            },
            refreshEndpoint: { await Minimuxer.shared.network.refreshEndpoint() },
            applyDaemonPort: { port in
                Minimuxer.shared.set(MinimuxerParams(remotePairingPort: port))
            },
            sleep: { seconds in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            }
        )
    }

    private let configuration: Configuration
    private let pairingFileStore: PairingFileStore
    private let mountPath: String
    private let core: CoreOperations
    private let probeOps: ProbeOperations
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
    /// 就绪门恢复进行中（并发 ensure 合并为一次重新发现）。
    private var _ensureTask: Task<Void, Error>?
    /// 最近一次自动发现状态（回环页展示；默认自动发现开启）。
    private var _discoveryState: LoopbackDiscoveryState = .idle
    /// 自动发现进行中（并发 discover 合并为一次）。
    private var _discoveryTask: Task<LoopbackDiscoveryState, Never>?

    /// fork 绑定回调回写的隧道状态（仅供诊断记录；UI 展示待 Phase 7）。
    private var _tunnelPeerIP: String?
    private var _tunnelPeerReachable = false
    /// 注入诊断行去重：同批逐应用注入内容相同，60 秒内只记一次。
    private var _lastInjectDiagnostic: (line: String, at: Date)?

    /// 创建一个回环 Provider。
    ///
    /// - Parameters:
    ///   - configuration: 端点、覆盖对端、排除列表、后端等一律由此读。
    ///   - pairingFileStore: 配对文件存储；nil 用默认目录新建。
    ///   - mountPath: core 启动的 mountPath；nil 用 RuntimePaths 的
    ///     doc 路径。
    ///   - core: core 操作接缝；默认真实现，测试注入替身。
    ///   - probeOps: 探针/发现接缝；默认真实现，测试注入替身。
    public init(
        configuration: Configuration,
        pairingFileStore: PairingFileStore? = nil,
        mountPath: String? = nil,
        core: CoreOperations = .live,
        probeOps: ProbeOperations = .live
    ) {
        self.configuration = configuration
        self.pairingFileStore = pairingFileStore
            ?? PairingFileStore(configuration: configuration)
        self.mountPath = mountPath ?? RuntimePaths.standard.docPath.path
        self.core = core
        self.probeOps = probeOps
        let host = Self.effectiveHost(
            override: configuration.tunnelOverridePeerIp,
            remoteServerIp: configuration.remoteServerIp
        )
        // 端点端口与 connect 应用的远端配对端口同源（覆盖 > 上次
        // 发现 > 默认），探针探的正是注入真连接要连的端口。
        self._endpoint = LoopbackEndpoint(
            host: host,
            port: Int(Self.resolveRemotePairingPort(configuration: configuration))
        )
        self._discoveryState = configuration.isLoopbackAutoDiscoveryEnabled
            ? .idle : .disabled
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

    // MARK: - 自动发现（srv 2026-12-10：默认开启，自定义为手动覆盖）

    /// 自动发现是否开启（持久化，默认开启）。
    public var isAutoDiscoveryEnabled: Bool {
        configuration.isLoopbackAutoDiscoveryEnabled
    }

    /// 自定义回环端点（手动覆盖值）：host 为已保存的自定义地址，
    /// port 为已保存的自定义端口（未保存过时回落已解析端口）。
    /// 自动发现只更新生效端点，不覆盖此处，关自动后原样恢复。
    public var customLoopbackEndpoint: LoopbackEndpoint {
        LoopbackEndpoint(
            host: configuration.remoteServerIp,
            port: configuration.customLoopbackPort
                ?? Int(Self.resolveRemotePairingPort(configuration: configuration))
        )
    }

    /// 最近一次自动发现状态。
    public var loopbackDiscoveryState: LoopbackDiscoveryState {
        lock.withLock { _discoveryState }
    }

    private func setDiscoveryState(_ state: LoopbackDiscoveryState) {
        lock.withLock { _discoveryState = state }
    }

    /// 开关自动发现并持久化。
    ///
    /// 开启：清除手动覆盖的对端 / 端口固定（自定义值本身保留），
    /// 生效端点待随后发现更新；发现未运行前保持当前端点不跳变。
    /// 关闭：生效端点回落自定义端点并固定为手动覆盖（对端覆盖
    /// 使 fork 对端推导不再替换它，端口覆盖优先于上次发现）。
    public func setAutoDiscoveryEnabled(_ enabled: Bool) {
        configuration.isLoopbackAutoDiscoveryEnabled = enabled
        if enabled {
            configuration.tunnelOverridePeerIp = ""
            configuration.remotePairingPortOverride = nil
            setDiscoveryState(.idle)
            logger.info("回环自动发现已开启，手动覆盖固定已清除", category: .network)
        } else {
            applyManualOverride(customLoopbackEndpoint)
            setDiscoveryState(.disabled)
            logger.info("回环自动发现已关闭，使用自定义端点", category: .network)
        }
    }

    /// 把端点固定为手动覆盖：持久化自定义值 + 对端/端口固定，
    /// 生效端点与 gateway 端口同步更新。
    private func applyManualOverride(_ endpoint: LoopbackEndpoint) {
        configuration.remoteServerIp = endpoint.host
        configuration.customLoopbackPort = endpoint.port
        configuration.tunnelOverridePeerIp = endpoint.host
        configuration.remotePairingPortOverride = endpoint.port
        lock.withLock { _endpoint = endpoint }
        probeOps.applyDaemonPort(UInt16(endpoint.port))
    }

    /// 运行一次自动发现（并发合并）：绑定并启动网络观察后刷新
    /// 对端推导（缓存优先 / 排除列表 / override 独占均在 fork
    /// 内），再 Bonjour 发现守护进程端口，最后对候选端点做三态
    /// 真探活。发现到对端或端口才更新生效端点；未发现 / 失败
    /// 保持原端点。已有手动固定（旧配置遗留）时不覆盖固定值，
    /// 候选端点按固定值展示——显式重新开启自动发现才会清除。
    public func discoverLoopbackEndpoint() async -> LoopbackDiscoveryState {
        guard isAutoDiscoveryEnabled else {
            setDiscoveryState(.disabled)
            return .disabled
        }
        let (task, isOwner): (Task<LoopbackDiscoveryState, Never>, Bool) =
            lock.withLock {
                if let existing = _discoveryTask {
                    return (existing, false)
                }
                let created = Task { await self.performDiscovery() }
                _discoveryTask = created
                return (created, true)
            }
        defer {
            if isOwner {
                lock.withLock { _discoveryTask = nil }
            }
        }
        return await task.value
    }

    private func performDiscovery() async -> LoopbackDiscoveryState {
        setDiscoveryState(.discovering)
        do {
            if let prepareDiscovery = probeOps.prepareDiscovery {
                try await prepareDiscovery()
            } else {
                // 绑定连接配置 + 启动网络观察是推导对端的前提；
                // connect 幂等，已启动 core 时不重复启动。
                try await connect()
            }
        } catch {
            let message = (error as? AppError)?.message
                ?? error.localizedDescription
            logger.warning(
                "回环自动发现准备失败：\(message)", category: .network)
            let state = LoopbackDiscoveryState.failed(message: message)
            setDiscoveryState(state)
            return state
        }
        await probeOps.refreshEndpoint()
        let derivedPeer = (probeOps.discoveredPeerIP?()
            ?? lock.withLock { _tunnelPeerIP })?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = (derivedPeer?.isEmpty ?? true) ? nil : derivedPeer
        let discoveredPort = await probeOps.discoverDaemonPort(3.0)
        let pinnedHost = overridePeerIP
        let pinnedPort = configuration.remotePairingPortOverride
            .flatMap { (1...65535).contains($0) ? $0 : nil }
        guard peer != nil || discoveredPort != nil || pinnedHost != nil else {
            logger.info("回环自动发现未发现对端或守护进程端口", category: .network)
            setDiscoveryState(.notFound)
            return .notFound
        }
        let host = pinnedHost ?? peer ?? effectiveHost
        let port: Int
        if let pinnedPort {
            port = pinnedPort
        } else if let discoveredPort {
            applyDiscoveredDaemonPort(discoveredPort)
            port = Int(discoveredPort)
        } else {
            port = loopbackEndpoint.port
        }
        let candidate = LoopbackEndpoint(host: host, port: port)
        lock.withLock { _endpoint = candidate }
        // 真探活：含 UDID 握手快捷路径的三态探针，被拒绝 /
        // 不可达如实报未就绪，不因发现到端点就报通。
        let probe = await probeLoopback(timeout: 1.0)
        let state = LoopbackDiscoveryState.found(
            endpoint: candidate, probe: probe)
        setDiscoveryState(state)
        logger.info(
            "回环自动发现结果 \(candidate.host):\(candidate.port) 探针 \(probe)",
            category: .network)
        return state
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

    // 刷新模式判定的 Wi-Fi 结论不再经本类同步快照报告，
    // 统一走共享异步探测 `NetworkEnvironmentProbing`。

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
        // 诊断「调试模式」：minimuxer 详细日志随连接应用。
        Minimuxer.shared.core.setLogging(configuration.isDebugModeEnabled)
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
            // 文件存在但读不出（锁屏保护未自愈等）与根本没
            // 配对是两回事（P8-068）：前者诚实抛错，不静默
            // 不启动 core 再让注入报空详情 ProfileInstall。
            if pairingFileStore.hasPairingFile {
                logger.warning(
                    "已存配对文件存在但读取失败，core 未启动",
                    category: .network
                )
                throw NetworkError.connectionFailed(
                    reason: LocalizedText.string(
                        "loopback.error.pairingUnreadable"
                    )
                )
            }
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

    /// 导入配对文件内容：校验落盘后立即应用（P8-011）——core 已
    /// 启动时 `reinitializePairingData`，未启动时走 `connect()`
    /// 启动 core。启动时无配对文件 core 不启动，若导入只落盘，
    /// 没有任何路径会再触发启动，健康检查恒报未加载。
    ///
    /// - Throws: 校验/落盘失败抛 `AppError`；应用失败抛
    ///   `NetworkError` 且不清已落盘文件（状态如实显示已导入
    ///   未应用，不假装已生效）。
    public func importPairingFile(content: String) async throws {
        try pairingFileStore.save(content: content)
        guard lock.withLock({ _coreStarted }) else {
            try await connect()
            logger.info("配对文件已导入并启动 core 应用", category: .network)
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

    /// 确保已存配对文件已应用到 core（P8-011 补充）：有已存文件
    /// 且 core 未启动时自动 connect 加载——启动路径不调 connect，
    /// 重启后已导入文件否则永远不加载。无文件 / 已启动为无操作；
    /// 加载失败抛错，调用方如实显示未应用与原因。
    public func ensurePairingFileApplied() async throws {
        guard hasStoredPairingFile, !lock.withLock({ _coreStarted }) else { return }
        try await connect()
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

    /// 列出设备上已装描述文件（Wave 4a 描述文件管理）：先
    /// connect 幂等启动 core，再 dump 全部描述文件到临时目录
    /// 解析。无配对文件 / 设备不可达时明确抛错，不填假列表。
    public func listProvisioningProfiles() async throws -> [ProvisioningProfileInfo] {
        try await connect()
        let dumpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-profiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dumpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dumpDir) }
        let dumpedPath: String
        do {
            dumpedPath = try await core.dumpProfiles(dumpDir.path)
        } catch let error as MinimuxerError {
            throw Self.mapMinimuxerError(error)
        }
        let searchDir = URL(fileURLWithPath: dumpedPath)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: searchDir, includingPropertiesForKeys: nil
        )) ?? []
        var profiles: [ProvisioningProfileInfo] = []
        for file in files where file.pathExtension.lowercased() == "mobileprovision" {
            guard let data = try? Data(contentsOf: file),
                  let info = ProvisioningProfileInfo.parse(data: data) else {
                continue
            }
            profiles.append(info)
        }
        return profiles.sorted {
            ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture)
        }
    }

    /// 删除设备上一张描述文件（按 UUID，misagent_remove）。
    public func removeProvisioningProfile(id: String) async throws {
        try await connect()
        do {
            try await core.removeProfile(id)
        } catch let error as MinimuxerError {
            throw Self.mapMinimuxerError(error)
        }
        logger.info("描述文件已删除：\(id)", category: .network)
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
    /// 支持的命令：`fetchUDID`、`installIpa`、`sendIpaAfc`、
    /// `installUploadedIpa`、`isAppInstalled`、
    /// `installProvisioningProfile`。未知命令抛校验错。
    /// `sendIpaAfc` + `installUploadedIpa` 是 `installIpa` 的
    /// 两步拆分（P8-036 自装：上传前台完成、武装挂起后再发
    /// 安装请求）；普通安装仍走合并命令，行为不变。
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
            case "sendIpaAfc":
                return try await executeSendIpaAfc(request)
            case "installUploadedIpa":
                return try await executeInstallUploadedIpa(request)
            case "isAppInstalled":
                return try await executeIsAppInstalled(request)
            case "installProvisioningProfile":
                return try await executeInstallProvisioningProfile(request)
            default:
                throw AppError.validation(reason: LocalizedText.string("loopback.error.unknownDeviceCommand", request.command))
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

    /// 回环就绪探针：只有真连上才返回 true（被拒绝/不可达为 false，
    /// 不是错误）。超时内轮询三态探针。
    public func isLoopbackReady(timeout: TimeInterval) async -> Bool {
        #if targetEnvironment(simulator)
        return await probeLoopback(timeout: timeout).isReady
        #else
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return false }
            if await probeLoopback(timeout: min(0.25, remaining)).isReady {
                return true
            }
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        #endif
    }

    /// 回环端点三态探针。
    ///
    /// 设备：先刷新 fork 端点，再走 `isReady`（含 UDID 真握手）快捷
    /// 路径，握手不通退到宿主三态端点探针。不用 fork 的
    /// `testDeviceConnection`——它把被拒绝也算通，正是冷启动假通源头。
    /// 模拟器：只跑宿主三态端点探针（无设备、无配对文件）。
    public func probeLoopback(timeout: TimeInterval) async -> LoopbackProbeResult {
        #if !targetEnvironment(simulator)
        await probeOps.refreshEndpoint()
        if case .success(true) = await Minimuxer.shared.core.isReady(withNetworkCheck: false) {
            return .reachable
        }
        #endif
        return await probeOps.probe(loopbackEndpoint, timeout)
    }

    /// 安装/注入前就绪门（见协议注释）。并发调用合并：后到者等同
    /// 一次恢复的结果，重新发现只触发一次。
    public func ensureLoopbackReadyForInstall() async throws {
        let (task, isOwner): (Task<Void, Error>, Bool) = lock.withLock {
            if let existing = _ensureTask {
                return (existing, false)
            }
            let created = Task { try await self.performEnsureLoopbackReady() }
            _ensureTask = created
            return (created, true)
        }
        defer {
            if isOwner {
                lock.withLock { _ensureTask = nil }
            }
        }
        try await task.value
    }

    /// 就绪门本体：先探一次，真连上放行；被拒绝/不可达则刷新端点、
    /// 等待递增重试，期间做一次 Bonjour 端口重新发现（发现到即更新
    /// 端点与 gateway 端口后继续探）。总预算约 10–15 秒：冷启动守护
    /// 进程可能还没开始监听，不能一拒判死，也不能无限等。仍被拒绝
    /// 抛守护进程未监听，仍不可达抛端点不可达。
    private func performEnsureLoopbackReady() async throws {
        var last = await probeLoopback(timeout: 1.0)
        if last.isReady { return }
        logger.warning(
            "注入前探针未就绪（\(last)），开始一次端口重新发现 + 等待重试",
            category: .network
        )
        await probeOps.refreshEndpoint()
        // 等待间隔递增（秒）；第一段后做唯一一次重新发现——给守护
        // 进程一点启动时间再浏览，之后靠重探等它在（新）端口监听。
        let waits: [TimeInterval] = [0.5, 1.0, 2.0, 3.0]
        for (index, wait) in waits.enumerated() {
            try Task.checkCancellation()
            await probeOps.sleep(wait)
            // 手动覆盖时端口以用户固定值为准，不做 Bonjour
            // 重新发现覆盖它（与 override 对端独占语义一致）；
            // 只等待重探，仍被拒绝如实报守护进程未监听。
            if index == 0, isAutoDiscoveryEnabled {
                if let port = await probeOps.discoverDaemonPort(3.0) {
                    applyDiscoveredDaemonPort(port)
                }
            }
            last = await probeLoopback(timeout: 1.0)
            if last.isReady {
                logger.info("重新发现/等待后回环端点已真连上，继续注入", category: .network)
                return
            }
        }
        if last == .refused {
            throw NetworkError.daemonNotListening
        }
        throw NetworkError.loopbackUnreachable
    }

    /// 应用发现到的守护进程端口：持久化上次发现端口、更新会话端点、
    /// 热更新 minimuxer gateway 端口，三处同源。
    private func applyDiscoveredDaemonPort(_ port: UInt16) {
        configuration.lastDiscoveredRemotePairingPort = Int(port)
        lock.withLock { _endpoint.port = Int(port) }
        probeOps.applyDaemonPort(port)
        logger.info("Bonjour 重新发现守护进程端口 \(port)，端点已更新", category: .network)
    }

    /// 更新回环端点配置（手动覆盖，srv 2026-12-10）：校验通过后
    /// 关闭自动发现并持久化自定义 host / port，固定为生效端点
    /// （此前自定义端口只在会话内有效、重启即丢，现一并持久化）；
    /// 非法时抛校验错且不改任何状态。
    public func updateEndpoint(_ endpoint: LoopbackEndpoint) async throws {
        guard Self.isValidEndpoint(endpoint) else {
            throw AppError.validation(
                reason: LocalizedText.string("loopback.error.invalidEndpoint", endpoint.host, String(endpoint.port)))
        }
        configuration.isLoopbackAutoDiscoveryEnabled = false
        applyManualOverride(endpoint)
        setDiscoveryState(.disabled)
        logger.info("回环端点已手动覆盖为 \(endpoint.host):\(endpoint.port)，自动发现已关闭", category: .network)
    }

    // MARK: - 设备命令

    /// `installIpa`：把已签名 IPA 经 AFC 发到设备并安装
    /// （上传 + 安装合并命令，普通侧载走此路，行为不变）。
    private func executeInstallIpa(_ request: DeviceRequest) async throws -> DeviceResponse {
        _ = try await executeSendIpaAfc(request)
        return try await executeInstallUploadedIpa(request)
    }

    /// `sendIpaAfc`：只把已签名 IPA 经 AFC 发到设备，不安装
    /// （P8-036 自装第一步：前台上传，武装挂起后再安装）。
    private func executeSendIpaAfc(_ request: DeviceRequest) async throws -> DeviceResponse {
        guard let bundleID = request.parameters["bundleID"], !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.installMissingBundleID"))
        }
        guard let ipaPath = request.parameters["ipaPath"], !ipaPath.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.installMissingIPAPath"))
        }
        let ipaBytes: Data
        do {
            ipaBytes = try Data(contentsOf: URL(fileURLWithPath: ipaPath))
        } catch {
            throw AppError.storage(reason: LocalizedText.string("loopback.error.readSignedIPAFailed", error.localizedDescription))
        }
        try await Minimuxer.shared.core.sendIpaAfc(bundleId: bundleID, ipaBytes: ipaBytes)
        return DeviceResponse(isSuccess: true, payload: ["bundleID": bundleID])
    }

    /// `installUploadedIpa`：安装已上传到设备的 IPA，等系统
    /// Complete（P8-036 自装第二步：武装挂起后在后台等待）。
    private func executeInstallUploadedIpa(_ request: DeviceRequest) async throws -> DeviceResponse {
        guard let bundleID = request.parameters["bundleID"], !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.installMissingBundleID"))
        }
        try await Minimuxer.shared.core.installIpa(bundleId: bundleID)
        return DeviceResponse(isSuccess: true, payload: ["bundleID": bundleID])
    }

    /// `isAppInstalled`：先确认回环可达（不可达时抛错，不把“设备不通”
    /// 说成“应用未安装”），再用 AFC 列应用容器目录判断是否已安装。
    private func executeIsAppInstalled(_ request: DeviceRequest) async throws -> DeviceResponse {
        guard let bundleID = request.parameters["bundleID"], !bundleID.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.isAppInstalledMissingBundleID"))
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
    /// 连接类失败走统一纠错（见 `installProvisioningProfileWithRecovery`）；
    /// 配对错误、VPN 掉线等立即抛错。
    private func executeInstallProvisioningProfile(_ request: DeviceRequest) async throws -> DeviceResponse {
        let profileData: Data
        if let path = request.parameters["profilePath"], !path.isEmpty {
            do {
                profileData = try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                throw AppError.storage(reason: LocalizedText.string("loopback.error.readProfileFailed", error.localizedDescription))
            }
        } else if let base64 = request.parameters["profileBase64"], !base64.isEmpty {
            guard let decoded = Data(base64Encoded: base64) else {
                throw AppError.validation(reason: LocalizedText.string("loopback.error.profileBase64DecodeFailed"))
            }
            profileData = decoded
        } else {
            throw AppError.validation(reason: LocalizedText.string("loopback.error.installProfileMissingInput"))
        }
        try await installProvisioningProfileWithRecovery(profileData: profileData)
        return DeviceResponse(isSuccess: true, payload: [:])
    }

    /// 注描述文件真连接 + 连接类失败纠错（与注入前就绪门同一套策略，
    /// 不再同死端口盲重试 3 次）：首次连接类失败后走一次就绪门
    /// （重新发现 + 等待重试）；门仍被拒绝时抛守护进程未监听，不报
    /// 误导性 ProfileInstall 错误；门放行后重试一次，仍失败如实抛
    /// 第二次的错误。非连接类错误（配对、VPN 掉线等）立即抛错。
    /// internal 供测试直调（模拟器 `execute` 无设备短路，不走此路）。
    func installProvisioningProfileWithRecovery(profileData: Data) async throws {
        // 注入前诊断 + 端点钉住（P8-068，2026-12-12 锁屏
        // ProfileInstall 空详情）：gateway 的 deviceEndpointIp
        // 由端点推导异步维护，锁屏/后台推导探针失败时会清成
        // nil，注入随即以空 reason 失败（deviceEndpointIp-
        // NotAvailable 被 catchAll 吞掉错误码），而就绪门靠
        // 配置端点原始探针放行、看不出这一层。用户已配置
        // 覆盖/远程对端时以配置为准钉住端点（override 独占
        // 语义）；未配置时只记诊断，不臆测地址。
        // 钉端点优先级：用户覆盖 > 上次推导持久化对端 >
        // 远程服务器模式的配置地址。本地 VPN 自动发现且从未
        // 推导成功时不臆测（remoteServerIp 默认值不是推导
        // 结果，钉错会覆盖正确推导）。
        let persistedPeer = configuration.lastDerivedTunnelPeerIp
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        let hostSource: String
        if let overridePeerIP {
            host = overridePeerIP
            hostSource = "override"
        } else if !persistedPeer.isEmpty {
            host = persistedPeer
            hostSource = "lastDerived"
        } else if !configuration.useLocalVPN {
            host = configuration.remoteServerIp
                .trimmingCharacters(in: .whitespacesAndNewlines)
            hostSource = "remoteConfig"
        } else {
            host = ""
            hostSource = "none"
        }
        let diagnosticSignature =
            "\(Minimuxer.shared.core.pairingFileType)|\(host)|\(hostSource)|\(configuration.useLocalVPN)"
        let shouldLogDiagnostic = lock.withLock { () -> Bool in
            if let last = _lastInjectDiagnostic, last.line == diagnosticSignature,
               Date().timeIntervalSince(last.at) < 60 {
                return false
            }
            _lastInjectDiagnostic = (diagnosticSignature, Date())
            return true
        }
        if shouldLogDiagnostic {
            logger.info(
                "注入描述文件前：配对类型 \(Minimuxer.shared.core.pairingFileType)，钉端点 \(host.isEmpty ? "不钉" : host)（\(hostSource)），连接模式 \(configuration.useLocalVPN ? "localVPN" : "remoteServer")",
                category: .network
            )
        }
        #if !targetEnvironment(simulator)
        if !host.isEmpty {
            Minimuxer.shared.gateway.setDeviceEndpointIp(host)
        }
        #endif
        do {
            try await core.installProfile(profileData)
        } catch {
            guard Self.isConnectionClassInstallError(error) else {
                throw Self.filledProfileInstallDetail(error)
            }
            logger.warning(
                "注描述文件连接类失败（\(error.localizedDescription)），走一次重新发现 + 等待后重试",
                category: .network
            )
            try Task.checkCancellation()
            try await ensureLoopbackReadyForInstall()
            #if !targetEnvironment(simulator)
            if !host.isEmpty {
                Minimuxer.shared.gateway.setDeviceEndpointIp(host)
            }
            #endif
            do {
                try await core.installProfile(profileData)
            } catch {
                throw Self.filledProfileInstallDetail(error)
            }
        }
    }

    /// 空 reason 的 profileInstall 补诚实详情（P8-068）：
    /// gateway 空 reason 错误（端点 IP 未就绪/未初始化等）
    /// 经 catchAll 映射后错误码丢失，记录里只剩裸
    /// 「ProfileInstall:」无从判读；补上说明并指向日志诊断。
    static func filledProfileInstallDetail(_ error: Error) -> Error {
        guard let minimuxerError = error as? MinimuxerError,
              case .profileInstall(let reason) = minimuxerError,
              reason.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty
        else { return error }
        return MinimuxerError.profileInstall(
            LocalizedText.string("loopback.error.profileInstallEmptyDetail")
        )
    }

    /// 连接类安装失败（核实 `MinimuxerError` 全集后取连接相关子集）：
    /// 无设备/无连接/不可达/守护未监听/连接失败，以及 fork 的瞬时
    /// 首连传输失败 `.profileInstall` + "device socket io failed"
    /// （Rust 侧丢了底层 errno，字符串是唯一信号；冷启动守护未监听
    /// 也以此面目出现，旧代码盲重试 3 次同死端口）。配对错误、
    /// VPN 掉线（invalidVPN/noVPN）、未启动等不在此列，不重试。
    static func isConnectionClassInstallError(_ error: Error) -> Bool {
        guard let minimuxerError = error as? MinimuxerError else { return false }
        switch minimuxerError {
        case .noDevice, .noConnection, .notReachable, .muxerNotListening, .connect:
            return true
        case .profileInstall(let reason):
            // 空 reason（P8-068）：gateway 端点未就绪/未初始化
            // 类错误被 catchAll 吞掉错误码，属连接层未就绪，
            // 走一次端点刷新重试而非直接判死。
            return reason.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty || reason.contains("device socket io failed")
        default:
            return false
        }
    }

    // MARK: - Bonjour 端口重新发现（宿主侧，fork 无公开强制再发现入口）

    /// 浏览 `_remotepairing._tcp`（fork 常量 `remotePairingDaemonServiceType`，
    /// Info.plist NSBonjourServices 已声明）发现守护进程端口：连上
    /// 浏览到的服务、从连接路径读远端端口（连上本身即证明在监听）。
    /// 超时/浏览失败返回 nil，由就绪门诚实报错，不伪造端口。
    /// 只取第一个浏览结果；本机守护进程通常只有一个广告者。
    static func discoverRemotePairingPort(timeout: TimeInterval) async -> UInt16? {
        let box = DaemonDiscoveryBox()
        let queue = DispatchQueue(label: "com.livestore.app.daemon-discovery")
        let browser = NWBrowser(
            for: .bonjour(
                type: MinimuxerConstants.remotePairingDaemonServiceType,
                domain: nil
            ),
            using: .tcp
        )
        box.browser = browser
        // 与权限中心共用同一本地网络触发记录：回环 Bonjour
        // 发现已触发系统本地网络授权；发现结论（端口连上）
        // 在下方成功时补记，未发现不覆盖旧证据。
        PermissionRecordStore.shared.recordLocalNetworkTrigger(
            discoveredCount: nil
        )
        browser.stateUpdateHandler = { state in
            if case .failed = state {
                box.finish(nil)
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            guard box.connection == nil,
                  let endpoint = results.first?.endpoint else { return }
            let connection = NWConnection(to: endpoint, using: .tcp)
            box.connection = connection
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(_, let port) = connection.currentPath?.remoteEndpoint {
                        PermissionRecordStore.shared
                            .recordLocalNetworkTrigger(discoveredCount: 1)
                        box.finish(port.rawValue)
                    } else {
                        box.finish(nil)
                    }
                case .failed, .cancelled:
                    box.finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        browser.start(queue: queue)
        let timeoutTask = Task {
            try? await Task.sleep(
                nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
            box.finish(nil)
        }
        defer { timeoutTask.cancel() }
        return await withCheckedContinuation { continuation in
            box.install(continuation)
        }
    }

    // MARK: - 绑定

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
    /// 回写只记隧道状态（诊断用）；服务端口解析应用已配置的覆盖与
    /// 上次 Bonjour 发现的端口（发现本身在宿主就绪门做，见
    /// `performEnsureLoopbackReady`；fork 内部探针被拒绝时不调本
    /// 解析器，故不能只靠它纠错）。
    private func makeBinding() -> ConnectionConfigBinding {
        ConnectionConfigBinding(
            setTunnelIfaceIp: { _ in
                // 隧道接口地址由 fork 内部维护；本层不另存。
            },
            setTunnelPeerIp: { [weak self] value in
                guard let self else { return }
                self.lock.withLock { self._tunnelPeerIP = value }
                if let value, !value.isEmpty {
                    // 持久化推导对端（P8-068）：冷启动 intent
                    // 进程无内存缓存，注入前靠它钉端点。
                    self.configuration.lastDerivedTunnelPeerIp = value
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
            // srv 2026-12-08 决定后刷新不再据 override 可达性直刷，
            // fork 回写的该信号不再消费（绑定签名属 fork 接口，保留）。
            setOverrideTunnelPeerReachable: { _ in },
            getExcludedPeerIPs: { [configuration] in configuration.excludedPeerIPs },
            getConnectionMode: { [configuration] in
                configuration.useLocalVPN ? .localVPN : .remoteServer
            },
            resolveServicePort: { [configuration] servicePort in
                guard servicePort.protocolType == .rppairing else {
                    return servicePort
                }
                // 覆盖优先，其次上次发现；都没有时不干预 fork 当前端口。
                if let override = configuration.remotePairingPortOverride,
                   override > 0, override <= 65535 {
                    return ServicePort(protocolType: .rppairing, port: UInt16(override))
                }
                if let discovered = configuration.lastDiscoveredRemotePairingPort,
                   discovered > 0, discovered <= 65535 {
                    return ServicePort(protocolType: .rppairing, port: UInt16(discovered))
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

/// Bonjour 发现的一次性结果盒：浏览/连接回调（专用串行队列）与
/// 超时任务竞争，先到者定结果并取消浏览与连接，continuation 只
/// resume 一次。
private final class DaemonDiscoveryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var result: UInt16??
    var browser: NWBrowser?
    var connection: NWConnection?

    func install(_ continuation: CheckedContinuation<UInt16?, Never>) {
        let ready: UInt16?? = lock.withLock {
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let ready {
            continuation.resume(returning: ready)
        }
    }

    func finish(_ port: UInt16?) {
        let pending: CheckedContinuation<UInt16?, Never>? = lock.withLock {
            guard result == nil else { return nil }
            result = .some(port)
            let pending = continuation
            continuation = nil
            return pending
        }
        browser?.cancel()
        connection?.cancel()
        pending?.resume(returning: port)
    }
}

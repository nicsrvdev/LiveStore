// HealthAutoCheck.swift — LiveStore P8-017
//
// 首页健康药丸自动检测的触发协调器。根因：此前只有进健康页
// （HealthView.task）才触发健康检查，药丸读的
// AppState.healthVerdict 在此之前恒为 .unknown（「待检查」）。
//
// 触发源（同一协调器、同一结论源，药丸 / 健康页 / 回环页共用）：
// - 启动：start() 立即检一次，并开始监听网络路径；
// - 回前台：handleForeground() 立即重检（后台期间路径变化
//   可能被挂起错过，回前台补检）；
// - 网络路径变化：NWPathMonitor 回调（Wi-Fi↔蜂窝、VPN/回环
//   接口增删、网关变化等），指纹去重后防抖合并再重检。
//
// 边界（D-01 / 既有探活规则）：本文件只决定「何时重检」，
// 不做任何探活判定——结论仍由既有健康服务真检测产生
// （回环端点真握手、TCP 通≠Ready、拒绝≠就绪），不硬编码
// 回环地址、不绑定任何具体 VPN/回环工具。触发有界：
// 防抖有最长等待上限，检测并发合并为至多一次补跑，
// 无轮询、无无限重试。

import Foundation
import Network

/// 网络路径指纹：只用于「路径是否真的变了」的去重比较，
/// 不作任何就绪判定。接口名包含 utun*/en*/pdp_ip* 等，
/// VPN/回环开关会增删接口；网关变化覆盖同接口换 Wi-Fi。
public struct NetworkPathFingerprint: Equatable, Sendable {
    public var status: String
    public var interfaces: [String]
    public var gateways: [String]
    public var isExpensive: Bool
    public var isConstrained: Bool
    public var supportsIPv4: Bool
    public var supportsIPv6: Bool
    public var supportsDNS: Bool

    public init(
        status: String,
        interfaces: [String],
        gateways: [String] = [],
        isExpensive: Bool = false,
        isConstrained: Bool = false,
        supportsIPv4: Bool = true,
        supportsIPv6: Bool = false,
        supportsDNS: Bool = true
    ) {
        self.status = status
        self.interfaces = interfaces.sorted()
        self.gateways = gateways.sorted()
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
        self.supportsDNS = supportsDNS
    }

    /// 从系统路径快照生成指纹（通用接口信息，不认具体工具）。
    public init(path: NWPath) {
        self.init(
            status: String(describing: path.status),
            interfaces: path.availableInterfaces.map {
                "\(String(describing: $0.type)):\($0.name)"
            },
            gateways: path.gateways.map { String(describing: $0) },
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained,
            supportsIPv4: path.supportsIPv4,
            supportsIPv6: path.supportsIPv6,
            supportsDNS: path.supportsDNS
        )
    }
}

/// 网络路径观察接缝：生产用 NWPathMonitor，测试注入替身，
/// 不真联网也能钉死触发/防抖/合并逻辑。
public protocol NetworkPathObserving: AnyObject {
    func start(_ handler: @escaping @Sendable (NetworkPathFingerprint) -> Void)
    func stop()
}

/// NWPathMonitor 生产实现。回调在专用串行队列上，
/// 只把指纹转交协调器（MainActor），不在此做判定。
public final class NWPathMonitorObserver: NetworkPathObserving, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "LiveStore.HealthAutoCheck.NWPathMonitor")
    private var started = false

    public init() {}

    public func start(_ handler: @escaping @Sendable (NetworkPathFingerprint) -> Void) {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            handler(NetworkPathFingerprint(path: path))
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        guard started else { return }
        started = false
        monitor.pathUpdateHandler = nil
        monitor.cancel()
    }
}

/// 健康自动检测协调器：启动/前台立即检，路径变化防抖重检，
/// 进行中到达的触发合并为一次补跑（与 ReloadGate 同语义）。
@MainActor
public final class HealthAutoCheckCoordinator {

    /// 路径变化后的防抖等待（合并连变，尾随触发）。
    public let debounceSeconds: TimeInterval
    /// 防抖最长等待上限：路径持续抖动也不能无限推迟重检。
    public let maxDebounceWaitSeconds: TimeInterval

    public private(set) var isStarted = false
    /// 是否有一份自动重检正在执行。
    public private(set) var isRechecking = false

    private let observer: any NetworkPathObserving
    private let onRecheck: @MainActor () async -> Void
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let now: @Sendable () -> Date

    /// 最近一次路径指纹（去重基线）。
    private var lastFingerprint: NetworkPathFingerprint?
    /// 是否已收到首个路径快照：首个快照是启动基线，
    /// 已被 start() 的立即检测覆盖，不再单独触发。
    private var sawFirstPath = false
    private var debounceTask: Task<Void, Never>?
    /// 本轮防抖的起始时刻（算最长等待上限）。
    private var debounceStartedAt: Date?
    /// 检测进行中又来触发：合并为一次补跑。
    private var hasPendingRecheck = false

    public init(
        observer: any NetworkPathObserving,
        debounceSeconds: TimeInterval = 1.5,
        maxDebounceWaitSeconds: TimeInterval = 5,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(
                nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)
            )
        },
        now: @escaping @Sendable () -> Date = { Date() },
        onRecheck: @escaping @MainActor () async -> Void
    ) {
        self.observer = observer
        self.debounceSeconds = debounceSeconds
        self.maxDebounceWaitSeconds = maxDebounceWaitSeconds
        self.sleep = sleep
        self.now = now
        self.onRecheck = onRecheck
    }

    /// 启动：开始监听路径并立即检一次（App 启动调用）。
    /// 幂等：重复调用不重复监听、不重复触发。
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        observer.start { [weak self] fingerprint in
            Task { @MainActor [weak self] in
                self?.handlePathChange(fingerprint)
            }
        }
        triggerNow()
    }

    /// 停止监听并取消待触发的防抖重检（测试/拆卸用）。
    public func stop() {
        guard isStarted else { return }
        isStarted = false
        observer.stop()
        cancelDebounce()
        lastFingerprint = nil
        sawFirstPath = false
        hasPendingRecheck = false
    }

    /// 回前台：取消待触发的防抖（前台立即检已覆盖那次
    /// 路径变化），立即重检。未启动时等同启动。
    public func handleForeground() {
        guard isStarted else {
            start()
            return
        }
        cancelDebounce()
        triggerNow()
    }

    /// 网络路径快照到达。首个快照只记基线；与基线相同
    /// 忽略；不同则更新基线并防抖合并后重检。
    public func handlePathChange(_ fingerprint: NetworkPathFingerprint) {
        guard isStarted else { return }
        guard sawFirstPath else {
            sawFirstPath = true
            lastFingerprint = fingerprint
            return
        }
        guard fingerprint != lastFingerprint else { return }
        lastFingerprint = fingerprint
        scheduleDebouncedRecheck()
    }

    // MARK: - 内部

    private func scheduleDebouncedRecheck() {
        let start = debounceStartedAt ?? now()
        debounceStartedAt = start
        let elapsed = now().timeIntervalSince(start)
        let delay = min(
            debounceSeconds,
            max(0, maxDebounceWaitSeconds - elapsed)
        )
        debounceTask?.cancel()
        let sleep = self.sleep
        debounceTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.isStarted else { return }
            self.debounceTask = nil
            self.debounceStartedAt = nil
            self.triggerNow()
        }
    }

    private func cancelDebounce() {
        debounceTask?.cancel()
        debounceTask = nil
        debounceStartedAt = nil
    }

    /// 立即重检；已有重检在跑时只记一次待补跑，
    /// 路径连变/前台连触发都不会并发起多份检测。
    private func triggerNow() {
        if isRechecking {
            hasPendingRecheck = true
            return
        }
        isRechecking = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                self.hasPendingRecheck = false
                await self.onRecheck()
            } while self.hasPendingRecheck
            self.isRechecking = false
        }
    }
}

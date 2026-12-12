// MinimuxerHealthCheckService.swift
//
// 四核健康检查的 minimuxer 实现（D-17）：读 fork 的网络观察器与
// 回环探针，按 base 的四核 verdict 规则评估。
//
// 结论规则（base `HealthCheckViewModel`，P3-3 已修正表达）：
// 核心项 net / vpn / ping / pairing + 适用时的 ipsec；DDI / JIT 只展示。
// 任一计入项明确失败 → 红；全部计入项通过 → 绿；
// 有计入项未知 → 橙；尚未检查 → 灰。
// 每项是否计入由结果级 `HealthCheckItemResult.countsTowardVerdict`
//（核心项且适用）决定，不再只看项本身。
//
// 各单项语义：
// - net：Wi-Fi 或蜂窝可用，或 ping 探针通（base 规则；有线不算——
//   与 base 一致，模拟器上无 Wi-Fi/蜂窝且对端不可达时为失败，是诚实读数）。
// - vpn：存在 utun* 接口（回环通道可用）。
// - ipsec：仅在适用时计入——配对类型非远程配对且 iOS 26.4+；
//   不适用时为 unknown 且不计入结论（模拟器上恒不适用）。
// - ping：回环端点 TCP 三态探针，只有真连上算通；被拒绝（守护进程
//   未监听，蜂窝冷启动典型态）与不可达都判失败，文案区分两者
//   （2026-12-08 专项修正，不照搬 fork 的 RST 算通规则）。
// - pairing：有配对文件时试 UDID 握手（5 秒上限，超时算未配对；
//   无配对文件时不试握手——握手必然失败，且健康检查不应触发信任弹窗），
//   握手失败则退到“配对文件已加载 + 对端 TCP 可达”。
// - ddi / jit：展示项。模拟器上不适用；设备上 ddi 读 fork 的挂载状态，
//   jit 探针尚未接入（诚实 unknown，待 Phase 7 接 Runtime JIT 服务）。
//
// 状态：Implemented（未真机验收）。

import Foundation
import Minimuxer
import MinimuxerCommon

/// 四核健康检查的 minimuxer 实现。
public final class MinimuxerHealthCheckService: HealthCheckService, @unchecked Sendable {

    private let provider: MinimuxerLoopbackProvider
    private let configuration: Configuration
    /// ping 三态探针接缝（测试注入 refused 等脚本结果，不真联网）。
    private let probe: @Sendable (LoopbackEndpoint) async -> LoopbackProbeResult
    /// 网络环境探测接缝（与刷新模式判定共用同一共享探测，
    /// 不再同步读 vendored minimuxer 的 currentPath 快照）。
    private let networkProbe: any NetworkEnvironmentProbing
    private let logger = UnifiedLogger.shared

    /// UDID 握手 / DDI 查询的单次上限：设备不可达时不让健康检查久等。
    /// 超时只停止等待，不中断底层同步调用（它在自己的队列上跑完）。
    private static let deviceCallTimeoutSeconds: TimeInterval = 5

    /// 创建一个健康检查服务。
    ///
    /// - Parameters:
    ///   - provider: 回环 Provider（端点与探针由此读）。
    ///   - configuration: 覆盖对端等配置由此读。
    ///   - probe: ping 三态探针接缝；默认走 Provider 的三态探针。
    public init(
        provider: MinimuxerLoopbackProvider,
        configuration: Configuration,
        probe: (@Sendable (LoopbackEndpoint) async -> LoopbackProbeResult)? = nil,
        networkProbe: any NetworkEnvironmentProbing = NWPathNetworkEnvironmentProbe()
    ) {
        self.provider = provider
        self.configuration = configuration
        self.networkProbe = networkProbe
        self.probe = probe ?? { _ in
            await provider.probeLoopback(timeout: 1.0)
        }
    }

    // MARK: - HealthCheckService

    /// 执行一次完整健康检查（核心项 + 展示项；单项失败不抛错，只记入结果）。
    public func runHealthCheck() async throws -> HealthCheckResult {
        let ping = await checkPing()
        var items: [HealthCheckItemResult] = []
        // net 项与 networkKind 共用同一次环境探测，不重复探测。
        let net = await checkNet(ping: ping)
        items.append(net.result)
        items.append(checkVPN())
        items.append(checkIPSec())
        items.append(ping)
        items.append(await checkPairing(ping: ping))
        items.append(await checkDDI())
        items.append(checkJIT())
        let verdict = evaluateOverallHealth(items: items)
        logger.debug("健康检查完成：\(verdict.rawValue)", category: .network)
        return HealthCheckResult(
            verdict: verdict,
            items: items,
            checkedAt: Date(),
            networkKind: net.kind
        )
    }

    /// 只检查单个检查项。
    public func checkItem(_ item: HealthCheckItem) async throws -> HealthCheckItemResult {
        switch item {
        case .net:
            return await checkNet(ping: checkPing()).result
        case .vpn:
            return checkVPN()
        case .ipsec:
            return checkIPSec()
        case .ping:
            return await checkPing()
        case .pairing:
            return await checkPairing(ping: checkPing())
        case .ddi:
            return await checkDDI()
        case .jit:
            return checkJIT()
        }
    }

    /// 按四核规则评估健康结论（见文件头注释；用结果级计入判定）。
    public func evaluateOverallHealth(items: [HealthCheckItemResult]) -> HealthBannerVerdict {
        let counted = items.filter { $0.countsTowardVerdict }
        guard !counted.isEmpty else { return .grey }
        if counted.contains(where: { !$0.isPassing && !$0.isUnknown }) { return .red }
        if counted.contains(where: { $0.isUnknown }) { return .orange }
        return .green
    }

    // MARK: - 单项检查

    /// net：Wi-Fi 或蜂窝可用，或 ping 探针通。环境结论走共享
    /// 异步探测（等首个 path 更新 + 接口判定）；不可知时只靠
    /// ping 探针定结论，不冒充有网 / 无网。
    private func checkNet(
        ping: HealthCheckItemResult
    ) async -> (result: HealthCheckItemResult, kind: NetworkEnvironmentKind) {
        let environment = await networkProbe.probeNetworkEnvironment()
        let passing = environment.kind != .unknown || ping.isPassing
        let result = HealthCheckItemResult(
            item: .net,
            isPassing: passing,
            detail: passing ? LocalizedText.string("health.detail.networkReachable") : LocalizedText.string("health.detail.networkUnreachable")
        )
        return (result: result, kind: environment.kind)
    }

    /// vpn：存在 utun* 接口。
    private func checkVPN() -> HealthCheckItemResult {
        let available = Minimuxer.shared.network.isUTunAvailable
        return HealthCheckItemResult(
            item: .vpn,
            isPassing: available,
            detail: available ? LocalizedText.string("health.detail.loopbackAvailable") : LocalizedText.string("health.detail.loopbackNotDetected")
        )
    }

    /// ipsec：仅在适用时计入（配对类型非远程配对且 iOS 26.4+）。
    private func checkIPSec() -> HealthCheckItemResult {
        let pairingType = Minimuxer.shared.core.pairingFileType
        let applicable: Bool
        if #available(iOS 26.4, *) {
            applicable = pairingType != .rppairing
        } else {
            applicable = false
        }
        guard applicable else {
            return HealthCheckItemResult(
                item: .ipsec,
                isPassing: false,
                isUnknown: true,
                isApplicable: false,
                detail: LocalizedText.string("health.detail.ipsecNotApplicable")
            )
        }
        let available = Minimuxer.shared.network.isIKEv2IPSecAvailable
        return HealthCheckItemResult(
            item: .ipsec,
            isPassing: available,
            detail: available ? LocalizedText.string("health.detail.ipsecAvailable") : LocalizedText.string("health.detail.ipsecNotDetected")
        )
    }

    /// ping：回环端点 TCP 三态探针，只有真连上算通；被拒绝如实报
    /// 守护进程未监听，与不可达区分。
    private func checkPing() async -> HealthCheckItemResult {
        let endpoint = provider.loopbackEndpoint
        let result = await probe(endpoint)
        let detailKey: String
        switch result {
        case .reachable:
            detailKey = "health.ping.reachable"
        case .refused:
            detailKey = "health.ping.refused"
        case .unreachable:
            detailKey = "health.ping.unreachable"
        }
        return HealthCheckItemResult(
            item: .ping,
            isPassing: result.isReady,
            detail: String(
                format: NSLocalizedString(detailKey, comment: ""),
                endpoint.host, String(endpoint.port)
            )
        )
    }

    /// pairing：有配对文件时试 UDID 握手（5 秒上限），握手失败退到
    /// “配对文件已加载 + 对端 TCP 可达”；无配对文件时直接判失败。
    private func checkPairing(ping: HealthCheckItemResult) async -> HealthCheckItemResult {
        // P8-011 补充：有已存配对文件但 core 未启动（重启后典型态）
        // 时先自动 connect 加载，不要求用户重新导入；失败如实报
        // 未应用与原因，不静默。
        if !provider.isPairingFileLoaded, provider.hasStoredPairingFile {
            do {
                try await provider.ensurePairingFileApplied()
            } catch {
                return HealthCheckItemResult(
                    item: .pairing,
                    isPassing: false,
                    detail: LocalizedText.string(
                        "health.detail.pairingApplyFailed",
                        error.localizedDescription
                    ),
                    isPairingFileLoaded: false
                )
            }
        }
        guard provider.isPairingFileLoaded else {
            return HealthCheckItemResult(
                item: .pairing,
                isPassing: false,
                detail: LocalizedText.string("health.detail.pairingNotLoaded"),
                isPairingFileLoaded: false
            )
        }
        let udid: String? = try? await Self.withTimeout(seconds: Self.deviceCallTimeoutSeconds) {
            try await Minimuxer.shared.core.fetchUDID()
        }
        if udid != nil {
            return HealthCheckItemResult(item: .pairing, isPassing: true, detail: LocalizedText.string("health.detail.pairingValid"), isPairingFileLoaded: true)
        }
        if ping.isPassing {
            return HealthCheckItemResult(
                item: .pairing,
                isPassing: true,
                detail: LocalizedText.string("health.detail.pairingLoadedReachable"),
                isPairingFileLoaded: true
            )
        }
        return HealthCheckItemResult(
            item: .pairing,
            isPassing: false,
            detail: LocalizedText.string("health.detail.pairingLoadedUnreachable"),
            isPairingFileLoaded: true
        )
    }

    /// ddi：展示项。模拟器上不适用；设备上读 fork 的挂载状态。
    private func checkDDI() async -> HealthCheckItemResult {
        #if targetEnvironment(simulator)
        return HealthCheckItemResult(
            item: .ddi,
            isPassing: false,
            isUnknown: true,
            isApplicable: false,
            detail: LocalizedText.string("health.detail.simulatorNoDevice")
        )
        #else
        let mounted: Bool? = try? await Self.withTimeout(seconds: Self.deviceCallTimeoutSeconds) {
            try await Minimuxer.shared.core.isDDIMounted()
        }
        guard let mounted else {
            return HealthCheckItemResult(
                item: .ddi,
                isPassing: false,
                isUnknown: true,
                detail: LocalizedText.string("health.detail.ddiUnknown")
            )
        }
        return HealthCheckItemResult(
            item: .ddi,
            isPassing: mounted,
            detail: mounted ? LocalizedText.string("health.detail.ddiMounted") : LocalizedText.string("health.detail.ddiNotMounted")
        )
        #endif
    }

    /// jit：展示项。模拟器上不适用；设备上探针尚未接入（诚实 unknown）。
    private func checkJIT() -> HealthCheckItemResult {
        #if targetEnvironment(simulator)
        return HealthCheckItemResult(
            item: .jit,
            isPassing: false,
            isUnknown: true,
            isApplicable: false,
            detail: LocalizedText.string("health.detail.simulatorNoDevice")
        )
        #else
        return HealthCheckItemResult(
            item: .jit,
            isPassing: false,
            isUnknown: true,
            detail: LocalizedText.string("health.detail.jitProbeNotIntegrated")
        )
        #endif
    }

    // MARK: - 辅助

    /// 带上限的异步调用：操作先完成取其结果，超时则抛错（调用方用 try? 接）。
    /// 超时只停止等待；操作若卡在同步底层调用上，会在自己的队列上跑完。
    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw AppError.network(reason: LocalizedText.string("health.error.deviceCallTimeout"))
            }
            guard let result = try await group.next() else {
                throw AppError.network(reason: LocalizedText.string("health.error.deviceCallNoResult"))
            }
            group.cancelAll()
            return result
        }
    }
}

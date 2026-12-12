// PermissionCenter.swift — LiveStore 权限方案（srv 2026-12-10）
//
// 宿主四项系统权限（通知 / Face ID / 本地网络 / 定位）的统一服务：
// 首启引导、设置「权限」检测区、续签通知开关、隐藏应用
// Face ID、回环本地网络触发共用同一状态与请求路径，不
// 重复弹窗。纯映射 / 判定在 Core/PermissionRecords.swift。
//
// - 通知：状态与请求都经 RenewalNotificationService（显式
//   点按 force 请求，不受续签开关门控）；已拒绝时系统不
//   再弹窗，UI 引导去系统设置，不假装能再弹。
// - Face ID：无状态 API。状态 = LAContext 可用性探测
//   （canEvaluatePolicy 不弹窗）+ PermissionRecordStore
//   触发记录；请求 = 纯生物识别验证一次（首次触发系统
//   Face ID 授权框，成功即已授权证据）。隐藏 / 锁定应用
//   的设备主人验证共用同一触发记录。
// - 定位：状态直读 LocationKeepAlive.shared 的
//   CLAuthorizationStatus；请求 = requestAlwaysAuthorization
//   （与引导页同路径，始终允许）；使用期间映射为无法确认，
//   点按再次请求升级；已拒绝引导去系统设置。
// - 本地网络：无状态 API。请求 = NWBrowser 浏览
//   _remotepairing._tcp（Info.plist 已声明）触发系统授权
//   框；状态据触发记录 + 发现结果诚实推导，未发现不
//   伪造已授权 / 已拒绝。设置 mDNS 搜索与回环 Bonjour
//   端口发现共用同一触发记录。

import Combine
import Foundation
import LocalAuthentication
import Network
import UserNotifications

@MainActor
public final class PermissionCenter: ObservableObject {

    /// 四项权限当前状态（refresh 后更新；初始为未请求，
    /// 视图出现 / 回前台时刷新为真实状态）。
    @Published public private(set) var statuses:
        [AppPermission: PermissionStatus] = [
            .notifications: .notDetermined,
            .faceID: .notDetermined,
            .localNetwork: .notDetermined,
            .location: .notDetermined,
        ]

    /// 正在触发系统请求 / 浏览的权限（行内进度、防重复点按）。
    @Published public private(set) var working: Set<AppPermission> = []

    private let renewalNotifications: RenewalNotificationService
    private let records: PermissionRecordStore
    private let logger: UnifiedLogger

    public init(
        renewalNotifications: RenewalNotificationService,
        records: PermissionRecordStore = .shared,
        logger: UnifiedLogger = .shared
    ) {
        self.renewalNotifications = renewalNotifications
        self.records = records
        self.logger = logger
    }

    public func status(for permission: AppPermission) -> PermissionStatus {
        statuses[permission] ?? .unknown
    }

    /// 刷新四项状态（只读探测，不触发任何系统弹窗）：
    /// 视图出现与回前台时调用，用户在系统设置改完回来
    /// 即看到新状态。
    public func refresh() async {
        let notificationStatus = await renewalNotifications
            .authorizationStatus()
        statuses = [
            .notifications: Self.status(for: notificationStatus),
            .faceID: PermissionDecision.faceIDStatus(
                availability: Self.faceIDAvailability(),
                hasRequested: records.faceIDHasRequested,
                hasSucceeded: records.faceIDHasSucceeded
            ),
            .localNetwork: PermissionDecision.localNetworkStatus(
                hasTriggered: records.localNetworkHasTriggered,
                lastDiscoveredCount: records
                    .localNetworkLastDiscoveredCount
            ),
            .location: PermissionDecision.locationStatus(
                authorizationRawValue: Int(
                    LocationKeepAlive.shared.authorizationStatus.rawValue
                )
            ),
        ]
    }

    /// 触发一项权限的系统请求（未请求 / 无法确认时由 UI
    /// 点按调用；已拒绝 / 已授权走系统设置，不在此假装
    /// 能再弹窗）。完成后刷新状态。
    public func request(_ permission: AppPermission) async {
        guard !working.contains(permission) else { return }
        working.insert(permission)
        defer { working.remove(permission) }
        switch permission {
        case .notifications:
            await renewalNotifications.requestAuthorizationIfNeeded(
                force: true
            )
        case .faceID:
            await requestFaceID()
        case .localNetwork:
            await triggerLocalNetwork()
        case .location:
            // 与引导页同路径请求始终允许；系统弹窗结果经
            // 回前台 refresh 读新状态（此处立即刷新多半仍是
            // 旧状态，不假装已授权）。
            LocationKeepAlive.shared.requestAlwaysAuthorization()
        }
        await refresh()
    }

    // MARK: - 通知状态映射（纯函数，可单测）

    public nonisolated static func status(
        for authorizationStatus: UNAuthorizationStatus
    ) -> PermissionStatus {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .unknown
        }
    }

    // MARK: - Face ID

    /// LAContext 可用性探测归一化（不弹窗）。
    static func faceIDAvailability()
        -> PermissionDecision.FaceIDAvailability
    {
        let context = LAContext()
        var error: NSError?
        let canEvaluate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )
        if canEvaluate { return .available }
        // biometryType 须在 canEvaluatePolicy 后读取才有效。
        if context.biometryType == .none { return .noBiometry }
        guard let laError = error as? LAError else { return .appDenied }
        switch laError.code {
        case .biometryNotEnrolled:
            return .notEnrolled
        case .passcodeNotSet:
            return .passcodeNotSet
        case .biometryLockout:
            return .lockout
        default:
            // biometryNotAvailable 等：有硬件已录入但本 App
            // 被系统拒绝（Face ID 开关关），引导去系统设置。
            return .appDenied
        }
    }

    /// 纯生物识别验证一次：首次触发系统 Face ID 授权框；
    /// 成功记已授权证据，取消 / 识别失败只记触发（状态
    /// 保持无法确认，不误报已拒绝）。
    private func requestFaceID() async {
        guard Self.faceIDAvailability() == .available else {
            logger.debug(
                "Face ID 当前不可用 / 已拒绝，不触发验证；状态行已说明",
                category: .automation
            )
            return
        }
        let context = LAContext()
        let reason = LocalizedText.string("permission.faceID.reason")
        let succeeded = await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            ) { success, _ in
                continuation.resume(returning: success)
            }
        }
        records.recordFaceIDAttempt(succeeded: succeeded)
        logger.info(
            succeeded ? "Face ID 授权验证成功" : "Face ID 授权验证未成功（取消或识别失败）",
            category: .automation
        )
    }

    // MARK: - 本地网络

    /// 浏览回环配对服务触发系统本地网络授权框（首次），
    /// 汇总发现数落触发记录。已拒绝时系统不再弹窗、浏览
    /// 无结果，状态保持无法确认，UI 文案引导去系统设置。
    private func triggerLocalNetwork() async {
        let discovered = await Self.browseRemotePairing(timeout: 3)
        records.recordLocalNetworkTrigger(discoveredCount: discovered)
        logger.info(
            "本地网络触发浏览完成，发现服务 \(discovered) 个",
            category: .automation
        )
    }

    /// NWBrowser 浏览 `_remotepairing._tcp`（NSBonjourServices
    /// 已声明），超时后返回去重发现数。
    static func browseRemotePairing(timeout: TimeInterval) async -> Int {
        let queue = DispatchQueue(
            label: "com.livestore.app.permission-local-network"
        )
        let collector = LocalNetworkDiscoveryCollector()
        let browser = NWBrowser(
            for: .bonjour(type: "_remotepairing._tcp", domain: nil),
            using: .tcp
        )
        browser.browseResultsChangedHandler = { results, _ in
            collector.replace(with: results.count)
        }
        browser.start(queue: queue)
        try? await Task.sleep(
            nanoseconds: UInt64(max(0, timeout) * 1_000_000_000)
        )
        browser.cancel()
        return collector.count
    }
}

/// Bonjour 发现数收集盒（浏览回调在专用队列，锁保护）。
private final class LocalNetworkDiscoveryCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var discovered = 0

    var count: Int { lock.withLock { discovered } }

    func replace(with count: Int) {
        lock.withLock { discovered = count }
    }
}

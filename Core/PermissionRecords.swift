// PermissionRecords.swift — LiveStore 权限方案（srv 2026-12-10）
//
// 宿主自身真实需要的系统权限有四项（代码 / Info.plist /
// entitlements 审计结论）：
// - 通知：续签完成 / 到期警告（UNUserNotificationCenter）；
// - Face ID：隐藏 / 锁定应用的设备主人验证（LAContext，
//   NSFaceIDUsageDescription 为宿主文案）；
// - 本地网络：回环连接的 Bonjour 发现（NWBrowser 浏览
//   _remotepairing._tcp，NSLocalNetworkUsageDescription +
//   NSBonjourServices 已声明）；
// - 定位：后台保活的「始终允许」定位（LocationKeepAlive，
//   srv 2026-12-13 加入权限区；坐标不读不记不存）。
// Info.plist 里其余 usage description（相机 / 相册 / 麦克风 /
// 通讯录 / 健康等，文案均为「The guest app is
// requesting…」）与 HealthKit entitlement、后台模式是给
// 容器内客应用用的，宿主自身从不调用对应 API，不列入
// 权限清单、首启不请求；客应用运行时按需由系统弹窗。
// 文件选择器（fileImporter / UIDocumentPicker）无需授权；
// Wi-Fi 只读 NWPathMonitor 接口类型、不读 SSID，无需定位；
// 宿主不建 VPN（无 NetworkExtension entitlement），回环
// 工具是外部应用，不在本 App 权限内。
//
// 本文件只放纯模型与本地记录：状态映射、点按动作、首启
// 引导判定均为纯函数可单测；真触发（系统弹窗 / 浏览 /
// 验证）在 PermissionCenter。Face ID 与本地网络没有系统
// 状态查询 API，状态只能由「可用性探测 + 本地触发记录」
// 诚实推导，推导不出时为 .unknown，绝不伪造已授权。

import Foundation

/// 宿主自身需要的系统权限。
public enum AppPermission: String, CaseIterable, Sendable {
    case notifications
    case faceID
    case localNetwork
    case location
}

/// 权限状态。`.unknown` 只用于无状态 API 的权限（Face ID /
/// 本地网络）已触发过但系统不给可读结论时；其余五态与
/// srv 规格一致：已授权 / 未授权 / 未请求 / 受限 / 不可用。
public enum PermissionStatus: String, Equatable, Sendable {
    case authorized
    case denied
    case notDetermined
    case restricted
    case unavailable
    case unknown
}

/// 权限行点按动作（纯映射）：未请求 / 无法确认 → 触发系统
/// 请求；已拒绝 / 受限 → 系统不会再弹窗，只能去系统设置
/// 开启；已授权 → 去系统设置管理；不可用 → 无动作（行内
/// 说明原因，不假装可点）。
public enum PermissionTapAction: Equatable, Sendable {
    case request
    case openSettings
    case none
}

public enum PermissionDecision {

    public static func tapAction(for status: PermissionStatus) -> PermissionTapAction {
        switch status {
        case .notDetermined, .unknown:
            return .request
        case .denied, .restricted, .authorized:
            return .openSettings
        case .unavailable:
            return .none
        }
    }

    /// 首启引导是否呈现（纯判定）：只在引导未完成、且通知
    /// 仍未决定（真·首次启动的标志）时呈现。存量用户升级
    /// 时通知多半已决定，不再补弹引导（设置「权限」区仍可
    /// 检测 / 补授权）；调用方在判定为不呈现时把完成标记
    /// 落盘，避免每次启动重复判定。跳过 / 拒绝同样落标记，
    /// 不阻塞使用、不每次弹。
    public static func shouldShowOnboarding(
        completed: Bool,
        notificationStatus: PermissionStatus
    ) -> Bool {
        !completed && notificationStatus == .notDetermined
    }

    /// Face ID 可用性探测结论（PermissionCenter 由 LAContext
    /// 归一化后传入，纯映射不依赖 LocalAuthentication 类型）。
    public enum FaceIDAvailability: Equatable, Sendable {
        /// 无生物识别硬件。
        case noBiometry
        /// 有硬件但未录入面容 / 指纹。
        case notEnrolled
        /// 设备未设密码。
        case passcodeNotSet
        /// 生物识别被锁定（多次失败，需密码解锁）。
        case lockout
        /// 有硬件且已录入，但本 App 的 Face ID 开关被关 /
        /// 系统判定不可用（canEvaluatePolicy 拒绝）。
        case appDenied
        /// 可用：能否已授权取决于触发记录（无状态 API）。
        case available
    }

    /// Face ID 状态映射：不可用 / 受限 / 已拒绝由探测直接
    /// 得出；可用时从未触发 = 未请求，有过生物识别验证
    /// 成功记录 = 已授权（开关被关后探测转 appDenied，
    /// 旧成功记录不会掩盖），触发过但无成功记录（取消 /
    /// 识别失败 / 密码回退成功都不证明 Face ID 已授权）
    /// = 无法确认。
    public static func faceIDStatus(
        availability: FaceIDAvailability,
        hasRequested: Bool,
        hasSucceeded: Bool
    ) -> PermissionStatus {
        switch availability {
        case .noBiometry, .notEnrolled, .passcodeNotSet:
            return .unavailable
        case .lockout:
            return .restricted
        case .appDenied:
            return .denied
        case .available:
            if hasSucceeded { return .authorized }
            return hasRequested ? .unknown : .notDetermined
        }
    }

    /// 定位状态映射（CLAuthorizationStatus rawValue 纯映射，
    /// 与引导页 OnboardingLocationDecision 同口径）：
    /// 3 始终允许 = 已授权；4 使用期间 = 无法确认（保活需
    /// 始终，行下说明 + 点按请求升级）；2 已拒绝；1 受限；
    /// 0 未决定；其余未知值按未决定（可点按请求，不假装）。
    public static func locationStatus(
        authorizationRawValue: Int
    ) -> PermissionStatus {
        switch authorizationRawValue {
        case 3: return .authorized
        case 2: return .denied
        case 1: return .restricted
        case 4: return .unknown
        default: return .notDetermined
        }
    }

    /// 本地网络状态映射：系统无状态 API。从未触发浏览 =
    /// 未请求；触发后发现到本地服务 = 已授权（发现成功
    /// 本身即证据）；触发后未发现 = 无法确认（可能被拒绝，
    /// 也可能当前网络无人广播，不伪造结论）。
    public static func localNetworkStatus(
        hasTriggered: Bool,
        lastDiscoveredCount: Int?
    ) -> PermissionStatus {
        guard hasTriggered else { return .notDetermined }
        if let lastDiscoveredCount, lastDiscoveredCount > 0 {
            return .authorized
        }
        return .unknown
    }
}

/// 权限本地记录：首启引导完成标记 + 无状态 API 权限的
/// 触发证据。标准 suite 落盘（与 Configuration 同 suite，
/// 键独立命名不进备份导出）；可注入 suite 供单测隔离。
/// 线程安全：UserDefaults 本身线程安全，本类无可变状态。
public final class PermissionRecordStore: @unchecked Sendable {

    public static let shared = PermissionRecordStore()

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Keys {
        static let onboardingCompleted = "permission.onboarding.completed"
        static let faceIDRequested = "permission.faceID.requested"
        static let faceIDSucceeded = "permission.faceID.succeeded"
        static let localNetworkTriggered = "permission.localNetwork.triggered"
        static let localNetworkDiscoveredCount =
            "permission.localNetwork.lastDiscoveredCount"
    }

    /// 首启权限引导是否已完成（完成 / 跳过 / 存量用户静默
    /// 标记都算完成，不再呈现）。
    public var onboardingCompleted: Bool {
        get { defaults.bool(forKey: Keys.onboardingCompleted) }
        set { defaults.set(newValue, forKey: Keys.onboardingCompleted) }
    }

    public var faceIDHasRequested: Bool {
        defaults.bool(forKey: Keys.faceIDRequested)
    }

    public var faceIDHasSucceeded: Bool {
        defaults.bool(forKey: Keys.faceIDSucceeded)
    }

    /// 记录一次 Face ID 触发（权限中心生物识别验证、隐藏 /
    /// 锁定应用设备主人验证共用同一记录，不重复弹窗判定）。
    /// `succeeded` 只在生物识别本身验证成功时为 true；
    /// 密码回退成功不算（不证明 Face ID 已授权）。
    public func recordFaceIDAttempt(succeeded: Bool) {
        defaults.set(true, forKey: Keys.faceIDRequested)
        if succeeded {
            defaults.set(true, forKey: Keys.faceIDSucceeded)
        }
    }

    public var localNetworkHasTriggered: Bool {
        defaults.bool(forKey: Keys.localNetworkTriggered)
    }

    /// 上次浏览发现的本地服务数；从未完整浏览过为 nil。
    public var localNetworkLastDiscoveredCount: Int? {
        defaults.object(forKey: Keys.localNetworkDiscoveredCount) as? Int
    }

    /// 记录一次本地网络触发（权限中心浏览、设置 mDNS 搜索、
    /// 回环 Bonjour 端口发现共用）。`discoveredCount` 为 nil
    /// 表示本次未得出发现结论（如端口发现超时），只记触发
    /// 不覆盖上次发现证据。
    public func recordLocalNetworkTrigger(discoveredCount: Int?) {
        defaults.set(true, forKey: Keys.localNetworkTriggered)
        if let discoveredCount {
            defaults.set(
                discoveredCount,
                forKey: Keys.localNetworkDiscoveredCount
            )
        }
    }
}

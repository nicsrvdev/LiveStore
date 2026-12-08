// SigningCenterStore.swift — LiveStore Phase 1 接口层
//
// 签名中心（SigningCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现为同目录 AccountSessionService
//（Phase 7 Wave 1b 登录接线，UI 经 AccountViewModel 访问本协议）。
// 双重验证请求 / 响应为本层镜像类型，不引用 SideSign，实现层负责互译。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：登录 / 会话 / 团队 / 登出已实现（未真机验证）；门户其余行
//（Profile / App ID / 设备 / App Group 等）仍由消费侧服务承载。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §1 Signing · Apple ID 登录（密码 + 双重验证，含受信任设备/电话验证码）
// - FEATURE_INVENTORY §1 Signing · 会话获取 / 刷新 / 异常恢复
// - FEATURE_INVENTORY §1 Signing · 团队选择 / 切换 / 当前团队解析
// - FEATURE_INVENTORY §1 Signing · 登出 / 停用当前账号与团队
// - FEATURE_INVENTORY §1 Signing · 账号状态行（名称/团队/邮箱/类型）与账号验证提示
// - FEATURE_INVENTORY §1 Signing · Provisioning Profile 获取 / 创建 / 更新 / 下载 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · Profile 本地管理 / 按 Bundle ID 分配 / stale 分配清理
// - FEATURE_INVENTORY §1 Signing · App ID 查询 / 创建 / 更新 / 删除（门户，含 10 个/7 天上限的复用逻辑）
// - FEATURE_INVENTORY §1 Signing · 设备注册 / 更新 / 禁用 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · App Group 查询 / 创建 / 更新 / 分配 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · 认证设备（受信任设备）查询 / 移除
// - FEATURE_INVENTORY §1 Signing · 账号导入 / 导出（含 ADI 重置）
// - FEATURE_INVENTORY §1 Signing · Anisette 数据获取（远程服务器 / 本地设备）
// - FEATURE_INVENTORY §1 Signing · Anisette 服务器列表管理 / 远程同步 / 每日同步 / 失败重试同步
// - FEATURE_INVENTORY §1 Signing · Anisette 配置导入 / 导出 / 重置（文件）
// - FEATURE_INVENTORY §1 Signing · SideSign 自定义配置（签名参数）

import Combine
import Foundation

/// 团队信息（只读快照元素，供团队切换 UI 使用）。
public struct SigningTeamInfo: Sendable, Equatable, Identifiable {
    public var id: String { identifier }
    /// 团队 ID。
    public var identifier: String
    /// 团队名称。
    public var name: String
    /// 是否为免费团队（个人免费账号）。
    public var isFree: Bool

    public init(identifier: String, name: String, isFree: Bool) {
        self.identifier = identifier
        self.name = name
        self.isFree = isFree
    }
}

/// 账号状态快照（只读）。
public struct SigningCenterSnapshot: Sendable, Equatable {
    /// 是否已登录（有未过期的门户会话）。
    public var isSignedIn: Bool
    /// 账号名称（nil 表示无已存账号）。
    public var accountName: String?
    /// 账号邮箱 / Apple ID（nil 表示无已存账号）。
    public var accountEmail: String?
    /// 当前团队 ID（nil 表示未选择）。
    public var teamIdentifier: String?
    /// 当前团队名称（nil 表示未选择）。
    public var teamName: String?
    /// 账号全部团队（未登录时为空）。
    public var teams: [SigningTeamInfo]
    /// 账号是否需要验证（已存会话过期、需重新登录时为 true）。
    public var needsVerification: Bool

    /// 创建一个账号状态快照。
    public init(
        isSignedIn: Bool = false,
        accountName: String? = nil,
        accountEmail: String? = nil,
        teamIdentifier: String? = nil,
        teamName: String? = nil,
        teams: [SigningTeamInfo] = [],
        needsVerification: Bool = false
    ) {
        self.isSignedIn = isSignedIn
        self.accountName = accountName
        self.accountEmail = accountEmail
        self.teamIdentifier = teamIdentifier
        self.teamName = teamName
        self.teams = teams
        self.needsVerification = needsVerification
    }
}

/// 门户 App ID 只读行（开发者门户页，Wave 4a）。
public struct PortalAppIDInfo: Sendable, Equatable, Identifiable {
    public var id: String { identifier }
    public var identifier: String
    public var name: String
    public var bundleIdentifier: String
    public var expirationDate: Date?
    public init(identifier: String, name: String, bundleIdentifier: String, expirationDate: Date? = nil) {
        self.identifier = identifier
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.expirationDate = expirationDate
    }
}

/// 门户设备只读行（开发者门户页，Wave 4a）。
public struct PortalDeviceInfo: Sendable, Equatable, Identifiable {
    public var id: String { identifier }
    public var identifier: String
    public var name: String
    public var status: String?
    public init(identifier: String, name: String, status: String? = nil) {
        self.identifier = identifier
        self.name = name
        self.status = status
    }
}

/// 门户总览（当前团队的 App ID + 设备，只读）。
public struct PortalOverview: Sendable, Equatable {
    public var appIDs: [PortalAppIDInfo]
    public var devices: [PortalDeviceInfo]
    public init(appIDs: [PortalAppIDInfo] = [], devices: [PortalDeviceInfo] = []) {
        self.appIDs = appIDs
        self.devices = devices
    }
}

/// 双重验证投递方式（Features 层镜像类型，不引用 SideSign；
/// 实现层负责与 SideSign 的 `TwoFactorDeliveryMode` 互译）。
public enum AccountVerificationDeliveryMode: String, Sendable, CaseIterable {
    case trustedDevice
    case sms
    case voice
}

/// 受信任电话号码（脱敏展示用）。
public struct AccountTrustedPhoneNumber: Sendable, Equatable, Identifiable {
    public let id: String
    public let number: String

    public init(id: String, number: String) {
        self.id = id
        self.number = number
    }
}

/// 双重验证请求：登录流程向 UI 索取验证码或投递方式选择。
public enum AccountVerificationRequest: Sendable, Equatable {
    /// 选择投递方式（尚未发送验证码）。
    case selectDeliveryMethod(
        preferredMode: AccountVerificationDeliveryMode,
        phoneNumbers: [AccountTrustedPhoneNumber]
    )
    /// 验证码已发送到受信任设备，等待输入（error 为上次校验失败原因）。
    case trustedDevice(error: String? = nil)
    /// 验证码已通过短信发送，等待输入。
    case sms(phoneNumbers: [AccountTrustedPhoneNumber], activeID: String, error: String? = nil)
    /// 验证码已通过语音发送，等待输入。
    case voice(phoneNumbers: [AccountTrustedPhoneNumber], activeID: String, error: String? = nil)

    /// 上次校验失败原因（无则 nil）。
    public var error: String? {
        switch self {
        case .selectDeliveryMethod:
            return nil
        case .trustedDevice(let error):
            return error
        case .sms(_, _, let error):
            return error
        case .voice(_, _, let error):
            return error
        }
    }
}

/// 双重验证响应：UI 回给登录流程的决定。
public enum AccountVerificationResponse: Sendable, Equatable {
    case verificationCode(String)
    case requestTrustedDevice
    case requestSMS(phoneID: String)
    case requestVoice(phoneID: String)
    /// 取消登录；实现层须以明确错误结束登录，不得挂死。
    case cancel
}

/// 双重验证回调：登录中途被调用，挂起等待 UI 响应。
public typealias AccountVerificationHandler =
    @Sendable (AccountVerificationRequest) async throws -> AccountVerificationResponse

/// 签名中心 Store 协议。
@MainActor
public protocol SigningCenterStore: AnyObject, ObservableObject {
    /// 当前签名中心状态快照（只读）。
    var snapshot: SigningCenterSnapshot { get }

    /// 用 Apple ID + 密码登录开发者门户。
    ///
    /// 密码只用于本次登录，绝不落盘。需要双重验证时经
    /// `verificationHandler` 向 UI 索取验证码；handler 返回
    /// `.cancel` 时登录以明确错误结束。
    ///
    /// - Throws: 登录失败时抛出 Core 的 `AppError`。
    func signIn(
        appleID: String,
        password: String,
        verificationHandler: @escaping AccountVerificationHandler
    ) async throws

    /// 刷新账号状态（会话 / 团队 / 验证提示）。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshAccountStatus() async throws

    /// 登出当前账号。
    ///
    /// - Throws: 登出失败时抛出 Core 的 `AppError`。
    func signOut() async throws

    /// 切换当前团队。
    ///
    /// - Parameter teamIdentifier: 目标团队 ID。
    /// - Throws: 切换失败时抛出 Core 的 `AppError`。
    func switchTeam(teamIdentifier: String) async throws

    /// 拉取当前团队门户总览（App ID + 设备，只读；Wave 4a
    /// 开发者门户页）。未登录 / 会话过期明确抛错，不填假数据。
    func fetchPortalOverview() async throws -> PortalOverview
}

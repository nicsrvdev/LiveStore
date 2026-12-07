// SigningService.swift — LiveStore Phase 1 接口层
//
// 签名引擎对外接口。对应 FEATURE_INVENTORY §1 Signing。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 签名选项。
///
/// 调用方在每次签名时传入；不含任何密钥材料本身，只含引用与开关。
public struct SigningOptions: Sendable, Equatable {
    /// 用于签名的证书标识（序列号或 Keychain 键名，由调用方传入）。
    public var certificateIdentifier: String?
    /// 是否在签名时改写 Info.plist。
    public var customizeInfoPlist: Bool
    /// 改写 Info.plist 时的新 Bundle ID（仅 `customizeInfoPlist` 为 true 时使用；
    /// 为 nil 时表示不改 Bundle ID）。
    public var newBundleIdentifier: String?
    /// 改写 Info.plist 时的新显示名称（仅 `customizeInfoPlist` 为 true 时使用；
    /// 为 nil 或空串时表示不改显示名称）。
    public var displayName: String?
    /// 是否在签名时改写 Entitlements。
    public var customizeEntitlements: Bool
    /// 是否移除应用扩展（扩展处理见 FEATURE_INVENTORY §5 扩展处理）。
    public var removeAppExtensions: Bool
    /// 是否更换应用图标。
    public var replaceAppIcon: Bool
    /// 是否跳过安装前验证（默认 false；仅调试场景由调用方显式置 true）。
    public var skipPreflightChecks: Bool

    /// 创建一个签名选项。
    public init(
        certificateIdentifier: String? = nil,
        customizeInfoPlist: Bool = false,
        newBundleIdentifier: String? = nil,
        displayName: String? = nil,
        customizeEntitlements: Bool = false,
        removeAppExtensions: Bool = false,
        replaceAppIcon: Bool = false,
        skipPreflightChecks: Bool = false
    ) {
        self.certificateIdentifier = certificateIdentifier
        self.customizeInfoPlist = customizeInfoPlist
        self.newBundleIdentifier = newBundleIdentifier
        self.displayName = displayName
        self.customizeEntitlements = customizeEntitlements
        self.removeAppExtensions = removeAppExtensions
        self.replaceAppIcon = replaceAppIcon
        self.skipPreflightChecks = skipPreflightChecks
    }
}

/// 证书状态。
///
/// 由 `validateCertificate()` 与证书导入返回；只描述状态，不携带证书字节。
public struct CertificateStatus: Sendable, Equatable {
    /// 证书是否当前可用（未过期、未吊销、可签名）。
    public var isValid: Bool
    /// 证书序列号（若有）。
    public var serialNumber: String?
    /// 所属团队 ID（若有）。
    public var teamIdentifier: String?
    /// 过期日期（若有）。
    public var expiryDate: Date?
    /// 剩余天数（若能算出）。
    public var daysRemaining: Int?
    /// 人类可读的状态说明；无效时说明原因。
    public var reason: String?

    /// 创建一个证书状态。
    public init(
        isValid: Bool,
        serialNumber: String? = nil,
        teamIdentifier: String? = nil,
        expiryDate: Date? = nil,
        daysRemaining: Int? = nil,
        reason: String? = nil
    ) {
        self.isValid = isValid
        self.serialNumber = serialNumber
        self.teamIdentifier = teamIdentifier
        self.expiryDate = expiryDate
        self.daysRemaining = daysRemaining
        self.reason = reason
    }
}

/// 签名引擎协议。
///
/// 对应 FEATURE_INVENTORY §1 Signing · 证书生成 / 证书导入 / 代码签名验证，
/// 以及 §5 Runtime · IPA 安装 pipeline 中的重签步骤。
/// 底层实现（SideSign / ZSign 能力）由 `Signing/SideSignAdapter.swift` 的 SPI 承载，
/// 本协议是其上层门面；Phase 2 负责接线。
public protocol SigningEngine: AnyObject, Sendable {
    /// 对一个 IPA 或 .app 包签名，返回签名后产物的本地 URL。
    ///
    /// - Parameters:
    ///   - input: 待签名的 IPA 或 .app 包 URL。
    ///   - options: 签名选项。
    /// - Returns: 签名后 IPA 的本地 URL。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func signIPA(input: URL, options: SigningOptions) async throws -> URL

    /// 校验当前活动证书是否可用于签名。
    ///
    /// - Returns: 当前活动证书的状态。
    /// - Throws: 无可用证书或校验过程失败时抛出 Core 的 `AppError`。
    func validateCertificate() async throws -> CertificateStatus

    /// 从一个 .p12 文件导入证书，并设为活动证书。
    ///
    /// - Parameters:
    ///   - fileURL: .p12 文件的本地 URL。
    ///   - password: .p12 文件密码；为 nil 时只尝试空密码（与旧行为一致）。
    /// - Returns: 导入后证书的状态。
    /// - Throws: 解析或保存失败时抛出 Core 的 `AppError`。
    /// - Note: 证书字节只写入 Keychain（见 `Signing/CertificateStore.swift` 的 S2 规则），
    ///   绝不写入 UserDefaults。
    func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateStatus

    /// 刷新（重签）一个已安装应用。
    ///
    /// - Parameter bundleID: 待刷新应用的 Bundle ID。
    /// - Returns: 本次刷新的结果。
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    /// - Note: `RefreshResult` 的正式定义在 `Services/RefreshService.swift`，此处只引用，不重定义。
    func refreshApplication(bundleID: String) async throws -> RefreshResult
}

// MARK: - 无密码重载（协议方法不允许默认参数，默认值由扩展提供）

public extension SigningEngine {
    func importCertificate(from fileURL: URL) async throws -> CertificateStatus {
        try await importCertificate(from: fileURL, password: nil)
    }
}

// SideSignAdapter.swift — LiveStore Phase 1 接口层
//
// 签名引擎适配层（SPI）。对应 FEATURE_INVENTORY §1 Signing · SideSign 自定义配置，
// 以及 §5 Runtime · IPA 安装 pipeline 中的重签步骤。
// 本文件把底层签名能力（SideSign / ZSign）包成 `SigningEngine` 背后的 SPI，
// Phase 2 负责实现；只定义协议，不引任何第三方包。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 从门户取回的一份描述文件（刷新注入用）。
///
/// 只带注入与落盘需要的字段；描述文件字节不落盘、不进日志。
public struct FetchedProvisioningProfile: Sendable, Equatable {
    /// 描述文件对应的 Bundle ID。
    public var bundleIdentifier: String
    /// 描述文件原始字节（注入设备用）。
    public var data: Data
    /// 过期日（刷新成功后写回应用记录）。
    public var expirationDate: Date

    public init(bundleIdentifier: String, data: Data, expirationDate: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.data = data
        self.expirationDate = expirationDate
    }
}

/// 应用扩展的描述文件模式（侧载时选定的语义）。
///
/// - `sharedMainProfile`：Keep App Extensions (Use Main
///   Profile)。扩展与主 App 共用主描述文件，门户上从未为
///   扩展单独注册 App ID；刷新只取主描述文件，绝不为扩展
///   新建 App ID 烧免费团队 7 天 10 个额度。
/// - `separate`：单独注册。每个扩展有自己的 App ID 与
///   描述文件，刷新逐个注册 / 复用并下载。
/// - `unknown`：无可靠依据（包文件不在本地、内嵌描述文件
///   缺失或对不上）。刷新走不占额度的保守路径：扩展 App
///   ID 已在门户注册才复用下载，未注册绝不新建（按共用
///   主描述文件处理），不猜模式。
public enum ExtensionProfileMode: String, Sendable, Equatable {
    case sharedMainProfile
    case separate
    case unknown

    /// 由内嵌描述文件证据判定一个扩展的模式。
    ///
    /// 依据是已安装 / 待签包内扩展 `embedded.mobileprovision`
    /// 的 application-identifier（去掉团队前缀后的 Bundle
    /// ID）：与主描述文件 / 主 Bundle ID 相同 = 共用主
    /// profile；与扩展自身 Bundle ID 相同 = 单独注册；
    /// 缺失、通配或对不上任何一方 = 无依据（unknown）。
    /// 比较大小写不敏感（Bundle ID 语义）。
    public static func resolve(
        mainBundleIdentifier: String,
        mainProfileBundleIdentifier: String?,
        extensionBundleIdentifier: String,
        extensionProfileBundleIdentifier: String?
    ) -> ExtensionProfileMode {
        guard let extensionProfile = extensionProfileBundleIdentifier,
              !extensionProfile.isEmpty,
              extensionProfile != "*"
        else {
            return .unknown
        }
        let profile = extensionProfile.lowercased()
        if profile == mainBundleIdentifier.lowercased()
            || profile == mainProfileBundleIdentifier?.lowercased() {
            return .sharedMainProfile
        }
        if profile == extensionBundleIdentifier.lowercased() {
            return .separate
        }
        return .unknown
    }
}

/// 刷新时要取描述文件的一个目标（主应用或一个扩展）。
///
/// 首项为主应用（`extensionMode == nil`），其余为扩展并
/// 携带其模式判定；管线层（适配器）按模式决定注册 /
/// 复用 / 跳过，应用内刷新与快捷指令共用同一决策。
public struct ProvisioningProfileFetchTarget: Sendable, Equatable {
    public var bundleIdentifier: String
    /// 扩展模式；主应用为 nil。
    public var extensionMode: ExtensionProfileMode?

    public init(
        bundleIdentifier: String,
        extensionMode: ExtensionProfileMode? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.extensionMode = extensionMode
    }

    public static func mainApp(
        _ bundleIdentifier: String
    ) -> ProvisioningProfileFetchTarget {
        ProvisioningProfileFetchTarget(bundleIdentifier: bundleIdentifier)
    }

    public static func appExtension(
        _ bundleIdentifier: String,
        mode: ExtensionProfileMode
    ) -> ProvisioningProfileFetchTarget {
        ProvisioningProfileFetchTarget(
            bundleIdentifier: bundleIdentifier, extensionMode: mode
        )
    }
}

/// 底层签名 SPI。
///
/// 由 Phase 2 的适配器实现：把 `SigningEngine` 的调用翻译为底层签名库的操作。
/// SPI 的调用方只有 `SigningEngine` 的实现，不得被业务层直接调用。
public protocol SideSignServiceProvider: AnyObject, Sendable {
    /// 底层签名：对一个侧载 .app 包签名（安装到设备的那种）。
    ///
    /// 描述文件取自包内内置的，缺失时从门户下载团队描述文件——
    /// 未登录且包内无描述文件时明确失败。容器内客人不要走这里，
    /// 走 `signGuestAppBundle`（不依赖登录与门户）。
    ///
    /// - Parameters:
    ///   - appURL: 待签名的 .app 目录 URL。
    ///   - certificateIdentifier: 证书标识。
    ///   - entitlements: 待注入的 Entitlements 数据（nil 表示不改写）。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws

    /// 底层签名：对容器内客人 `.app` 包就地签名（启动 / 客人刷新）。
    ///
    /// 与侧载签名（`signAppBundle`）的区别：客人运行在宿主进程内，
    /// 不需要自己的描述文件，也不要求登录 Apple 开发者账号——用
    /// 活动证书 + 宿主 App 自身 `embedded.mobileprovision` 的
    /// Entitlements / 团队签名（D-10：同一份证书签容器内与侧载，
    /// 容器内不依赖登录；base `LCUtils.signAppBundleWithZSign:` 只
    /// 传证书与宿主 Bundle ID，从不下载描述文件）。客人包内原有的
    /// 描述文件不参与（多为原作者的，与活动证书团队不匹配）。
    /// 宿主包内没有可用的内置描述文件（模拟器 / 未签名包）时明确
    /// 失败，绝不回落到门户下载或静默成功。
    ///
    /// - Parameters:
    ///   - appURL: 客人 .app 目录 URL（就地签名）。
    ///   - certificateIdentifier: 证书标识。
    /// - Throws: 无证书 / 宿主描述文件缺失或不可用 / 签名失败时
    ///   抛出 Core 的 `AppError`。
    func signGuestAppBundle(appURL: URL, certificateIdentifier: String) async throws

    /// 底层签名：对单个 Mach-O 文件签名（tweak `.dylib` / `.framework`
    /// 可执行文件，Phase 3 Wave L block (b)）。
    ///
    /// 不依赖描述文件；Entitlements 为空。
    /// - Parameters:
    ///   - fileURLs: 待签名的文件 URL 列表。
    ///   - certificateIdentifier: 证书标识。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws

    /// 校验一个证书是否可用于签名。
    ///
    /// - Parameter certificateIdentifier: 证书标识。
    /// - Returns: 校验结果（true 为可用）。
    /// - Throws: 校验过程失败时抛出 Core 的 `AppError`。
    func validateCertificate(certificateIdentifier: String) async throws -> Bool

    /// 从 .p12 数据解析证书信息（不保存，只解析）。
    ///
    /// - Parameters:
    ///   - p12Data: .p12 文件数据。
    ///   - password: .p12 文件密码；为 nil 时只尝试空密码（与旧行为一致）。
    /// - Returns: 解析出的证书状态。
    /// - Throws: 解析失败时抛出 Core 的 `AppError`。
    func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus

    /// 从门户取回指定目标的新描述文件（Phase 5 刷新管线）。
    ///
    /// 主应用与单独注册的扩展：门户上没有对应 App ID 时
    /// 新建（占 7 天 10 个额度，额度不足如实失败）。共用
    /// 主 profile 的扩展不取、不注册；模式未知的扩展只
    /// 复用门户上已注册的 App ID，未注册跳过（保守共用，
    /// 不占额度）。未登录 Apple 开发者账号时明确失败，
    /// 绝不用应用内置的旧描述文件冒充刷新（旧文件不延长
    /// 过期日）。
    ///
    /// - Parameter targets: 首项主应用，其余扩展（带模式）。
    /// - Returns: 实际取回的描述文件（跳过的扩展不在其中）。
    /// - Throws: 未登录 / 门户失败时抛出 Core 的 `AppError`。
    func fetchProvisioningProfiles(
        targets: [ProvisioningProfileFetchTarget]
    ) async throws -> [FetchedProvisioningProfile]
}

// MARK: - 无密码重载（协议方法不允许默认参数，默认值由扩展提供）

public extension SideSignServiceProvider {
    func parseCertificate(p12Data: Data) async throws -> CertificateStatus {
        try await parseCertificate(p12Data: p12Data, password: nil)
    }
}
